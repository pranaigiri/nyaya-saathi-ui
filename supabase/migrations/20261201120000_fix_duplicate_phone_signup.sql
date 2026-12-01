-- Migration: 20261201120000_fix_duplicate_phone_signup.sql
-- Description:
-- 1. Adds deterministic Indian phone number normalization helper `public.normalize_phone_number(text)`
--    matching Flutter `PhoneUtils.normalize` and Edge Function `validatePhone`.
-- 2. Safely normalizes existing `public.profiles.phone_number` values where no collision exists.
-- 3. Adds a BEFORE INSERT OR UPDATE trigger on `public.profiles` so stored phone numbers
--    are always normalized (and blank strings become NULL).
-- 4. Hardens `public.handle_new_user_signup()` to normalize incoming phone numbers,
--    serialize concurrent signups for the same phone via `pg_advisory_xact_lock`,
--    and fail atomically with SQLSTATE 23505 before inserting if the normalized phone
--    is already associated with another profile (preventing orphaned auth.users records).
-- 5. Preserves `profiles_phone_number_key` UNIQUE index and all existing RLS policies.

-- ============================================================================
-- 1. Phone normalization helper
-- ============================================================================
CREATE OR REPLACE FUNCTION public.normalize_phone_number(p_phone text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  v_clean text;
BEGIN
  IF p_phone IS NULL THEN
    RETURN NULL;
  END IF;

  v_clean := REGEXP_REPLACE(p_phone, '\D', '', 'g');
  IF v_clean = '' THEN
    RETURN NULL;
  END IF;

  IF LENGTH(v_clean) > 10 AND LEFT(v_clean, 2) = '91' THEN
    v_clean := SUBSTRING(v_clean FROM 3);
  ELSIF LENGTH(v_clean) > 10 THEN
    v_clean := RIGHT(v_clean, 10);
  END IF;

  RETURN v_clean;
END;
$$;

-- ============================================================================
-- 2. Safely normalize existing profiles.phone_number where non-conflicting
-- ============================================================================
UPDATE public.profiles p
SET phone_number = public.normalize_phone_number(p.phone_number)
WHERE p.phone_number IS NOT NULL
  AND public.normalize_phone_number(p.phone_number) IS DISTINCT FROM p.phone_number
  AND NOT EXISTS (
    SELECT 1
    FROM public.profiles other
    WHERE other.id <> p.id
      AND public.normalize_phone_number(other.phone_number) = public.normalize_phone_number(p.phone_number)
  );

-- ============================================================================
-- 3. Normalize profiles.phone_number on write
-- ============================================================================
CREATE OR REPLACE FUNCTION public.normalize_profile_phone_before_write()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  NEW.phone_number := public.normalize_phone_number(NEW.phone_number);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_normalize_profile_phone ON public.profiles;
CREATE TRIGGER trg_normalize_profile_phone
  BEFORE INSERT OR UPDATE OF phone_number ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.normalize_profile_phone_before_write();

-- ============================================================================
-- 4. Harden handle_new_user_signup() trigger function
-- ============================================================================
CREATE OR REPLACE FUNCTION public.handle_new_user_signup()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_raw_phone text;
  v_norm_phone text;
BEGIN
  v_raw_phone := COALESCE(
    NEW.phone,
    NEW.raw_user_meta_data ->> 'phone_number',
    NEW.raw_user_meta_data ->> 'phone'
  );
  v_norm_phone := public.normalize_phone_number(v_raw_phone);

  IF v_norm_phone IS NOT NULL THEN
    -- Serialize concurrent signup attempts targeting the same normalized phone number.
    PERFORM pg_advisory_xact_lock(hashtext('signup_phone_' || v_norm_phone));

    IF EXISTS (
      SELECT 1
      FROM public.profiles p
      WHERE p.id <> NEW.id
        AND public.normalize_phone_number(p.phone_number) = v_norm_phone
    ) THEN
      RAISE EXCEPTION 'Phone number is already associated with an existing account'
        USING ERRCODE = '23505',
              CONSTRAINT = 'profiles_phone_number_key';
    END IF;
  END IF;

  INSERT INTO public.profiles (
    id,
    full_name,
    phone_number,
    email,
    user_type,
    status
  )
  VALUES (
    NEW.id,
    COALESCE(
      NULLIF(TRIM(NEW.raw_user_meta_data ->> 'full_name'), ''),
      NULLIF(TRIM(NEW.raw_user_meta_data ->> 'name'), ''),
      'Citizen'
    ),
    v_norm_phone,
    NEW.email,
    'CITIZEN',
    'ACTIVE'
  )
  ON CONFLICT (id) DO UPDATE
  SET
    email = COALESCE(EXCLUDED.email, public.profiles.email),
    phone_number = COALESCE(EXCLUDED.phone_number, public.profiles.phone_number);

  RETURN NEW;
END;
$$;
