-- Migration: Existing-account phone resolution and Guest Applicant linking on Phone + OTP sign-in
-- 1. Keep auth.users.phone in sync with profiles.phone_number so Phone + OTP resolves existing Email + Password citizens.
-- 2. Backfill auth.users.phone for existing profiles missing or having stale auth.users.phone.
-- 3. Provide link_my_guest_applications() RPC so signing in links any matching unowned Guest Applicant applications.

CREATE OR REPLACE FUNCTION "public"."_sync_auth_user_phone"(
  "p_user_id" "uuid",
  "p_phone_number" "text"
) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_norm_phone text;
  v_e164_no_plus text;
BEGIN
  v_norm_phone := public.normalize_phone_number(p_phone_number);
  IF v_norm_phone IS NULL OR v_norm_phone !~ '^[6-9]\d{9}$' THEN
    RETURN;
  END IF;

  v_e164_no_plus := '91' || v_norm_phone;

  UPDATE auth.users u
  SET
    phone = v_e164_no_plus,
    updated_at = now()
  WHERE u.id = p_user_id
    AND u.phone IS DISTINCT FROM v_e164_no_plus
    AND NOT EXISTS (
      SELECT 1
      FROM auth.users u2
      WHERE u2.id <> p_user_id
        AND u2.phone = v_e164_no_plus
    );
END;
$$;

ALTER FUNCTION "public"."_sync_auth_user_phone"("p_user_id" "uuid", "p_phone_number" "text") OWNER TO "postgres";
REVOKE ALL ON FUNCTION "public"."_sync_auth_user_phone"("p_user_id" "uuid", "p_phone_number" "text") FROM PUBLIC, "anon", "authenticated";

CREATE OR REPLACE FUNCTION "public"."sync_auth_user_phone_from_profile"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'pg_temp'
    AS $$
BEGIN
  PERFORM public._sync_auth_user_phone(NEW.id, NEW.phone_number);
  RETURN NEW;
END;
$$;

ALTER FUNCTION "public"."sync_auth_user_phone_from_profile"() OWNER TO "postgres";

DROP TRIGGER IF EXISTS "trg_sync_auth_user_phone_from_profile" ON "public"."profiles";
CREATE TRIGGER "trg_sync_auth_user_phone_from_profile"
  AFTER INSERT OR UPDATE OF "phone_number" ON "public"."profiles"
  FOR EACH ROW
  EXECUTE FUNCTION "public"."sync_auth_user_phone_from_profile"();

-- Backfill auth.users.phone for existing profiles with a valid phone_number.
SELECT public._sync_auth_user_phone(p.id, p.phone_number)
FROM public.profiles p
WHERE p.phone_number IS NOT NULL;

-- Link any matching Guest Applicant applications (applicant_id IS NULL) to the currently
-- authenticated active citizen based on their verified profile phone_number.
CREATE OR REPLACE FUNCTION "public"."link_my_guest_applications"() RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_norm_phone text;
  v_linked_count integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RETURN 0;
  END IF;

  SELECT public.normalize_phone_number(p.phone_number)
  INTO v_norm_phone
  FROM public.profiles p
  WHERE p.id = v_uid
    AND p.user_type = 'CITIZEN'
    AND p.status = 'ACTIVE'
  LIMIT 1;

  IF v_norm_phone IS NULL OR v_norm_phone !~ '^[6-9]\d{9}$' THEN
    RETURN 0;
  END IF;

  UPDATE public.legal_aid_application
  SET applicant_id = v_uid
  WHERE public.normalize_phone_number(applicant_phone_number) = v_norm_phone
    AND applicant_id IS NULL;

  GET DIAGNOSTICS v_linked_count = ROW_COUNT;
  RETURN v_linked_count;
END;
$$;

ALTER FUNCTION "public"."link_my_guest_applications"() OWNER TO "postgres";

REVOKE ALL ON FUNCTION "public"."link_my_guest_applications"() FROM PUBLIC, "anon";
GRANT EXECUTE ON FUNCTION "public"."link_my_guest_applications"() TO "authenticated", "service_role";
