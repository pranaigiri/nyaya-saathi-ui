-- Migration: 20261201180000_restore_phone_normalization_and_signup_guard.sql
-- Purpose:
--   Forward-only, idempotent repair migration to ensure the missing phone
--   normalization functions, profile trigger, and hardened handle_new_user_signup()
--   trigger function are deployed to production with explicit permissions.
--
-- Note:
--   Do NOT deploy without reviewing supabase/MIGRATION_AUDIT_REPORT.md and
--   reconciling the nested supabase/migrations/supabase/ directory first.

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

REVOKE ALL ON FUNCTION public.normalize_phone_number(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.normalize_phone_number(text) TO anon, authenticated, service_role;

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

REVOKE ALL ON FUNCTION public.normalize_profile_phone_before_write() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.normalize_profile_phone_before_write() TO service_role;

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
