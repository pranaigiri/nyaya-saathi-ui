drop trigger if exists "trg_normalize_profile_phone" on "public"."profiles";

drop policy "district_admin_view_district_applications" on "public"."legal_aid_application";

revoke delete on table "public"."application_callback_log" from "anon";

revoke insert on table "public"."application_callback_log" from "anon";

revoke references on table "public"."application_callback_log" from "anon";

revoke select on table "public"."application_callback_log" from "anon";

revoke trigger on table "public"."application_callback_log" from "anon";

revoke truncate on table "public"."application_callback_log" from "anon";

revoke update on table "public"."application_callback_log" from "anon";

revoke delete on table "public"."application_callback_log" from "authenticated";

revoke truncate on table "public"."application_callback_log" from "authenticated";

revoke update on table "public"."application_callback_log" from "authenticated";

drop function if exists "public"."normalize_phone_number"(p_phone text);

drop function if exists "public"."normalize_profile_phone_before_write"();

set check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.log_application_callback(p_application_id uuid, p_outcome text, p_notes text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_application public.legal_aid_application%ROWTYPE;
    v_called_at timestamptz;
    v_failed_attempts integer;
    v_callback_status text;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_geo_admin() THEN
        RAISE EXCEPTION 'Permission denied: only authorized administrators can log a callback';
    END IF;

    IF p_outcome NOT IN (
        'NO_ANSWER',
        'SWITCHED_OFF',
        'WRONG_NUMBER',
        'CALL_BACK_LATER',
        'DETAILS_COLLECTED',
        'REFUSED'
    ) THEN
        RAISE EXCEPTION 'Invalid callback outcome';
    END IF;

    SELECT *
    INTO v_application
    FROM public.legal_aid_application
    WHERE id = p_application_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Application not found or permission denied';
    END IF;

    IF v_application.application_mode <> 'QUICK_CALLBACK' THEN
        RAISE EXCEPTION 'Callbacks can only be logged for quick applications';
    END IF;

    INSERT INTO public.application_callback_log (
        application_id,
        called_by_id,
        outcome,
        notes
    )
    VALUES (
        p_application_id,
        auth.uid(),
        p_outcome,
        NULLIF(BTRIM(p_notes), '')
    )
    RETURNING called_at INTO v_called_at;

    SELECT COUNT(*)::integer
    INTO v_failed_attempts
    FROM public.application_callback_log
    WHERE application_id = p_application_id
      AND outcome IN ('NO_ANSWER', 'SWITCHED_OFF', 'WRONG_NUMBER');

    v_callback_status := CASE
        WHEN p_outcome = 'CALL_BACK_LATER' THEN 'PENDING_CALL'
        WHEN p_outcome = 'DETAILS_COLLECTED' THEN 'DETAILS_COLLECTED'
        WHEN v_failed_attempts >= 3 THEN 'UNREACHABLE'
        ELSE 'CALL_ATTEMPTED'
    END;

    UPDATE public.legal_aid_application
    SET callback_attempts = callback_attempts + 1,
        last_callback_at = v_called_at,
        callback_status = v_callback_status
    WHERE id = p_application_id;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.create_quick_application(p_phone text, p_name text, p_district_id uuid, p_note text, p_applicant_id uuid)
 RETURNS TABLE(tracking_number text, application_id uuid, is_duplicate boolean, queue_position integer, total_pending integer, estimated_wait_text text, is_reliable_estimate boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_clean_phone text;
  v_app_id uuid;
  v_tracking text;
  v_existing_id uuid;
  v_existing_tracking text;
  v_estimate jsonb;
BEGIN
  v_clean_phone := RIGHT(REGEXP_REPLACE(COALESCE(p_phone, ''), '\D', '', 'g'), 10);
  IF LENGTH(v_clean_phone) <> 10 THEN
    RAISE EXCEPTION 'Invalid phone number: exactly 10 digits required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  -- 1. Pre-check for existing active callback
  SELECT id, legal_aid_application.tracking_number
  INTO v_existing_id, v_existing_tracking
  FROM public.legal_aid_application
  WHERE application_mode = 'QUICK_CALLBACK'
    AND callback_status IN ('PENDING_CALL', 'CALL_ATTEMPTED')
    AND status NOT IN ('REJECTED', 'WITHDRAWN', 'RESOLVED')
    AND RIGHT(REGEXP_REPLACE(applicant_phone_number, '\D', '', 'g'), 10) = v_clean_phone
  ORDER BY created_at ASC
  LIMIT 1;

  IF v_existing_id IS NOT NULL THEN
    v_estimate := public.get_callback_queue_estimate(v_clean_phone);
    RETURN QUERY SELECT
      v_existing_tracking,
      v_existing_id,
      true, -- is_duplicate = true
      COALESCE((v_estimate->>'queue_position')::int, 1),
      COALESCE((v_estimate->>'total_pending')::int, 1),
      v_estimate->>'estimated_wait_text',
      COALESCE((v_estimate->>'is_reliable_estimate')::boolean, false);
    RETURN;
  END IF;

  -- 2. Insert new callback request atomically protected by unique index
  BEGIN
    INSERT INTO public.legal_aid_application (
      application_mode,
      status,
      callback_status,
      callback_attempts,
      applicant_phone_number,
      applicant_full_name,
      applicant_district_id,
      current_district_id,
      case_details,
      applicant_id
    ) VALUES (
      'QUICK_CALLBACK',
      'SUBMITTED',
      'PENDING_CALL',
      0,
      v_clean_phone,
      NULLIF(TRIM(p_name), ''),
      p_district_id,
      p_district_id,
      COALESCE(NULLIF(TRIM(p_note), ''), 'Quick callback request'),
      p_applicant_id
    )
    RETURNING id, legal_aid_application.tracking_number INTO v_app_id, v_tracking;
  EXCEPTION WHEN unique_violation THEN
    -- Race condition handled atomically
    SELECT id, legal_aid_application.tracking_number
    INTO v_existing_id, v_existing_tracking
    FROM public.legal_aid_application
    WHERE application_mode = 'QUICK_CALLBACK'
      AND callback_status IN ('PENDING_CALL', 'CALL_ATTEMPTED')
      AND status NOT IN ('REJECTED', 'WITHDRAWN', 'RESOLVED')
      AND RIGHT(REGEXP_REPLACE(applicant_phone_number, '\D', '', 'g'), 10) = v_clean_phone
    ORDER BY created_at ASC
    LIMIT 1;

    v_estimate := public.get_callback_queue_estimate(v_clean_phone);
    RETURN QUERY SELECT
      v_existing_tracking,
      v_existing_id,
      true,
      COALESCE((v_estimate->>'queue_position')::int, 1),
      COALESCE((v_estimate->>'total_pending')::int, 1),
      v_estimate->>'estimated_wait_text',
      COALESCE((v_estimate->>'is_reliable_estimate')::boolean, false);
    RETURN;
  END;

  v_estimate := public.get_callback_queue_estimate(v_clean_phone);
  RETURN QUERY SELECT
    v_tracking,
    v_app_id,
    false, -- is_duplicate = false
    COALESCE((v_estimate->>'queue_position')::int, 1),
    COALESCE((v_estimate->>'total_pending')::int, 1),
    v_estimate->>'estimated_wait_text',
    COALESCE((v_estimate->>'is_reliable_estimate')::boolean, false);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_callback_queue_estimate(p_phone text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_clean_phone text;
  v_active_app record;
  v_queue_position int;
  v_total_pending int;
  v_completed_count int;
  v_active_days_count int;
  v_log_completed_count int;
  v_effective_completed int;
  v_daily_throughput numeric;
  v_hourly_throughput numeric;
  v_wait_hours numeric;
  v_wait_text text;
  v_is_reliable boolean := false;
  v_target_created_at timestamptz;
BEGIN
  -- Normalize phone if provided
  IF p_phone IS NOT NULL AND TRIM(p_phone) <> '' THEN
    v_clean_phone := RIGHT(REGEXP_REPLACE(p_phone, '\D', '', 'g'), 10);
  END IF;

  -- 1. Check if the citizen has an active callback request
  IF v_clean_phone IS NOT NULL AND LENGTH(v_clean_phone) = 10 THEN
    SELECT id, tracking_number, created_at, status, callback_status
    INTO v_active_app
    FROM public.legal_aid_application
    WHERE application_mode = 'QUICK_CALLBACK'
      AND callback_status IN ('PENDING_CALL', 'CALL_ATTEMPTED')
      AND status NOT IN ('REJECTED', 'WITHDRAWN', 'RESOLVED')
      AND RIGHT(REGEXP_REPLACE(applicant_phone_number, '\D', '', 'g'), 10) = v_clean_phone
    ORDER BY created_at ASC
    LIMIT 1;
  END IF;

  -- 2. Count total pending callbacks currently in queue
  SELECT COUNT(*)
  INTO v_total_pending
  FROM public.legal_aid_application
  WHERE application_mode = 'QUICK_CALLBACK'
    AND callback_status IN ('PENDING_CALL', 'CALL_ATTEMPTED')
    AND status NOT IN ('REJECTED', 'WITHDRAWN', 'RESOLVED');

  -- 3. Determine queue position
  IF v_active_app.id IS NOT NULL THEN
    v_target_created_at := v_active_app.created_at;
    SELECT COUNT(*)
    INTO v_queue_position
    FROM public.legal_aid_application
    WHERE application_mode = 'QUICK_CALLBACK'
      AND callback_status IN ('PENDING_CALL', 'CALL_ATTEMPTED')
      AND status NOT IN ('REJECTED', 'WITHDRAWN', 'RESOLVED')
      AND created_at <= v_target_created_at;
  ELSE
    -- If asking about next position for a new submission
    v_queue_position := v_total_pending + 1;
  END IF;

  IF v_queue_position < 1 THEN
    v_queue_position := 1;
  END IF;

  -- 4. Calculate historical performance in the last 30 days
  -- From legal_aid_application:
  SELECT
    COUNT(*),
    COUNT(DISTINCT DATE(COALESCE(details_completed_at, updated_at)))
  INTO v_completed_count, v_active_days_count
  FROM public.legal_aid_application
  WHERE application_mode = 'QUICK_CALLBACK'
    AND (callback_status = 'DETAILS_COLLECTED' OR details_completed_at IS NOT NULL)
    AND COALESCE(details_completed_at, updated_at) >= (now() - interval '30 days');

  -- From application_callback_log:
  SELECT COUNT(*)
  INTO v_log_completed_count
  FROM public.application_callback_log
  WHERE outcome = 'DETAILS_COLLECTED'
    AND called_at >= (now() - interval '30 days');

  v_effective_completed := GREATEST(COALESCE(v_completed_count, 0), COALESCE(v_log_completed_count, 0));

  -- If insufficient historical data (< 5 completed callbacks), do not invent arbitrary numbers
  IF v_effective_completed >= 5 THEN
    v_is_reliable := true;
    -- Sikkim SLSA operating hours: 7 hours/day (10:00 AM - 5:00 PM, Mon-Sat)
    v_daily_throughput := (v_effective_completed::numeric / GREATEST(v_active_days_count, 1)::numeric);
    v_hourly_throughput := GREATEST(v_daily_throughput / 7.0, 0.2); -- at least 0.2 callbacks/hr floor

    v_wait_hours := v_queue_position::numeric / v_hourly_throughput;

    IF v_wait_hours <= 1.0 THEN
      v_wait_text := 'Within approximately 1 working hour';
    ELSIF v_wait_hours <= 2.5 THEN
      v_wait_text := 'Within approximately 1–3 working hours';
    ELSIF v_wait_hours <= 5.0 THEN
      v_wait_text := 'Within approximately 3–5 working hours';
    ELSIF v_wait_hours <= 8.0 THEN
      v_wait_text := 'Within 1 working day';
    ELSIF v_wait_hours <= 16.0 THEN
      v_wait_text := 'Within 1–2 working days';
    ELSE
      v_wait_text := 'Within 2–3 working days';
    END IF;
  ELSE
    v_is_reliable := false;
    v_wait_text := NULL;
  END IF;

  RETURN jsonb_build_object(
    'has_active_request', (v_active_app.id IS NOT NULL),
    'tracking_number', v_active_app.tracking_number,
    'queue_position', v_queue_position,
    'total_pending', v_total_pending,
    'is_reliable_estimate', v_is_reliable,
    'estimated_wait_text', v_wait_text,
    'fallback_message', 'Your request is queued. Our team will contact you as soon as possible.',
    'created_at', v_active_app.created_at
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_my_permission_codes()
 RETURNS TABLE(permission_code text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
WITH me AS (SELECT p.user_type, p.status FROM public.profiles p WHERE p.id = auth.uid() LIMIT 1),
my_scopes AS (SELECT s.scope_level, s.is_global_super_admin FROM public.admin_scope s WHERE s.user_id = auth.uid()),
base_codes AS (SELECT v.code FROM (VALUES ('dashboard.view'),('applications.view')) v(code) WHERE EXISTS (SELECT 1 FROM me WHERE status = 'ACTIVE')),
type_codes AS (
  SELECT v.code FROM (VALUES ('users.view'),('users.create'),('users.update'),('users.delete'),('roles.view'),('roles.update'),('admin_scopes.view'),('admin_scopes.manage'),('advocates.view'),('advocates.create'),('advocates.update'),('advocates.delete'),('applications.create'),('applications.update'),('applications.delete'),('master_data.view'),('master_data.create'),('master_data.update'),('master_data.delete')) v(code)
  WHERE EXISTS (SELECT 1 FROM me WHERE status = 'ACTIVE' AND (user_type IN ('ADMIN','SUPER_ADMIN') OR EXISTS (SELECT 1 FROM my_scopes WHERE is_global_super_admin)))
  UNION ALL
  SELECT v.code FROM (VALUES ('users.view'),('users.update'),('advocates.view'),('advocates.create'),('advocates.update'),('applications.create'),('applications.update')) v(code)
  WHERE EXISTS (SELECT 1 FROM me WHERE status = 'ACTIVE' AND (user_type = 'STATE_ADMIN' OR EXISTS (SELECT 1 FROM my_scopes WHERE scope_level = 'STATE')))
  UNION ALL
  SELECT v.code FROM (VALUES ('advocates.view'),('advocates.create'),('advocates.update'),('applications.create'),('applications.update')) v(code)
  WHERE EXISTS (SELECT 1 FROM me WHERE status = 'ACTIVE' AND (user_type = 'DISTRICT_ADMIN' OR EXISTS (SELECT 1 FROM my_scopes WHERE scope_level = 'DISTRICT')))
  UNION ALL
  SELECT v.code FROM (VALUES ('advocates.view'),('applications.update')) v(code)
  WHERE EXISTS (SELECT 1 FROM me WHERE status = 'ACTIVE' AND user_type = 'ADVOCATE')
  UNION ALL
  SELECT v.code FROM (VALUES ('applications.create'),('applications.update'),('advocates.view')) v(code)
  WHERE EXISTS (SELECT 1 FROM me WHERE status = 'ACTIVE' AND user_type = 'STAFF')
),
role_codes AS (SELECT rp.permission_code FROM public.user_roles ur JOIN public.roles r ON r.id = ur.role_id AND r.is_active JOIN public.role_permissions rp ON rp.role_id = r.id WHERE ur.user_id = auth.uid())
SELECT DISTINCT permission_code FROM (SELECT code AS permission_code FROM base_codes UNION SELECT code FROM type_codes UNION SELECT permission_code FROM role_codes) all_codes;
$function$
;

CREATE OR REPLACE FUNCTION public.handle_new_user_signup()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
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
            NEW.raw_user_meta_data ->> 'full_name',
            NEW.raw_user_meta_data ->> 'name',
            'Citizen'
        ),
        NULLIF(
            COALESCE(
                NEW.phone,
                NEW.raw_user_meta_data ->> 'phone_number',
                NEW.raw_user_meta_data ->> 'phone',
                ''
            ),
            ''
        ),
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
$function$
;

CREATE OR REPLACE FUNCTION public.log_application_district_transfer()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
    IF OLD.current_district_id IS NOT NULL
       AND NEW.current_district_id IS NOT NULL
       AND auth.uid() IS NOT NULL THEN
        INSERT INTO public.application_forward_log (
            application_id,
            from_district_id,
            to_district_id,
            forwarded_by_id,
            reason
        )
        VALUES (
            NEW.id,
            OLD.current_district_id,
            NEW.current_district_id,
            auth.uid(),
            'District transfer'
        );
    END IF;

    RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.sync_user_type_from_admin_scope()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_new_type user_type_enum;
BEGIN
  IF NEW.is_global_super_admin THEN v_new_type := 'SUPER_ADMIN';
  ELSIF NEW.scope_level = 'STATE' OR NEW.state_id IS NOT NULL THEN v_new_type := 'STATE_ADMIN';
  ELSIF NEW.scope_level = 'DISTRICT' OR NEW.district_id IS NOT NULL THEN v_new_type := 'DISTRICT_ADMIN';
  ELSE v_new_type := 'ADMIN'; END IF;
  UPDATE public.profiles SET user_type = v_new_type WHERE id = NEW.user_id AND user_type IN ('ADMIN','SUPER_ADMIN','STATE_ADMIN','DISTRICT_ADMIN') AND user_type <> v_new_type;
  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.track_application(p_tracking_number text, p_phone_number text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_clean_phone text;
  v_app record;
  v_timeline jsonb;
  v_is_owner boolean := false;
  v_advocate jsonb := NULL;
BEGIN
  v_clean_phone := RIGHT(REGEXP_REPLACE(COALESCE(p_phone_number, ''), '\D', '', 'g'), 10);

  SELECT
    a.*,
    c.category_name,
    ct.case_type_name,
    d.district_name,
    adv.id AS adv_id,
    adv.full_name AS adv_full_name,
    adv.enrollment_number AS adv_enrollment_number,
    adv.primary_phone_number AS adv_phone,
    adv.secondary_phone_number AS adv_sec_phone,
    adv.primary_email AS adv_email,
    adv.office_address AS adv_address,
    adv.experience_years AS adv_experience
  INTO v_app
  FROM public.legal_aid_application a
  LEFT JOIN public.legal_aid_category c ON c.id = a.category_id
  LEFT JOIN public.case_type_master ct ON ct.id = a.case_type_id
  LEFT JOIN public.district_master d ON d.id = a.current_district_id
  LEFT JOIN public.advocate_master adv ON adv.id = a.assigned_advocate_id
  WHERE a.tracking_number = TRIM(p_tracking_number)
    AND (
      v_clean_phone = ''
      OR RIGHT(REGEXP_REPLACE(a.applicant_phone_number, '\D', '', 'g'), 10) = v_clean_phone
    )
  LIMIT 1;

  IF v_app.id IS NULL THEN
    RETURN NULL;
  END IF;

  IF auth.uid() IS NOT NULL AND v_app.applicant_id IS NOT NULL AND auth.uid() = v_app.applicant_id THEN
    v_is_owner := true;
  END IF;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', h.id,
        'previous_status', h.previous_status,
        'new_status', h.new_status,
        'created_at', h.created_at
      ) ORDER BY h.created_at ASC
    ),
    '[]'::jsonb
  )
  INTO v_timeline
  FROM public.application_status_history h
  WHERE h.application_id = v_app.id;

  IF v_app.adv_id IS NOT NULL THEN
    v_advocate := jsonb_build_object(
      'id', v_app.adv_id,
      'full_name', v_app.adv_full_name,
      'enrollment_number', COALESCE(v_app.adv_enrollment_number, ''),
      'primary_phone_number', v_app.adv_phone,
      'secondary_phone_number', v_app.adv_sec_phone,
      'primary_email', v_app.adv_email,
      'office_address', v_app.adv_address,
      'experience_years', COALESCE(v_app.adv_experience, 0)
    );
  END IF;

  IF v_is_owner THEN
    RETURN jsonb_build_object(
      'id', v_app.id,
      'tracking_number', v_app.tracking_number,
      'application_mode', v_app.application_mode,
      'applicant_id', v_app.applicant_id,
      'category_id', v_app.category_id,
      'applicant_full_name', v_app.applicant_full_name,
      'applicant_phone_number', v_app.applicant_phone_number,
      'applicant_dob', v_app.applicant_dob,
      'applicant_gender', v_app.applicant_gender,
      'village_or_town', v_app.village_or_town,
      'applicant_district_id', v_app.applicant_district_id,
      'case_type_id', v_app.case_type_id,
      'current_district_id', v_app.current_district_id,
      'current_taluka_id', v_app.current_taluka_id,
      'case_details', COALESCE(v_app.case_details, ''),
      'preferred_advocate_id', v_app.preferred_advocate_id,
      'assigned_advocate_id', v_app.assigned_advocate_id,
      'assigned_advocate_name', v_app.adv_full_name,
      'advocate_master', v_advocate,
      'assigned_advocate', v_advocate,
      'advocate_acceptance_status', COALESCE(v_app.advocate_acceptance_status, 'NONE'),
      'assigned_at', v_app.assigned_at,
      'status', v_app.status,
      'callback_status', v_app.callback_status,
      'details_completed_at', v_app.details_completed_at,
      'is_withdrawn_by_citizen', v_app.is_withdrawn_by_citizen,
      'withdrawal_reason', v_app.withdrawal_reason,
      'withdrawn_at', v_app.withdrawn_at,
      'created_at', v_app.created_at,
      'updated_at', v_app.updated_at,
      'category_name', v_app.category_name,
      'case_type_name', v_app.case_type_name,
      'district_name', v_app.district_name,
      'status_timeline', v_timeline
    );
  ELSE
    RETURN jsonb_build_object(
      'id', v_app.id,
      'tracking_number', v_app.tracking_number,
      'application_mode', v_app.application_mode,
      'status', v_app.status,
      'callback_status', CASE v_app.callback_status
        WHEN 'PENDING_CALL' THEN 'CALLBACK_PENDING'
        WHEN 'CALL_ATTEMPTED' THEN 'CALLBACK_ATTEMPTED'
        WHEN 'UNREACHABLE' THEN 'CALLBACK_UNREACHABLE'
        WHEN 'DETAILS_COLLECTED' THEN 'CALLBACK_COMPLETED'
        ELSE 'NOT_REQUIRED'
      END,
      'category_id', v_app.category_id,
      'case_type_id', v_app.case_type_id,
      'current_district_id', v_app.current_district_id,
      'applicant_district_id', v_app.applicant_district_id,
      'category_name', v_app.category_name,
      'case_type_name', v_app.case_type_name,
      'district_name', v_app.district_name,
      'applicant_full_name', CASE
        WHEN v_app.applicant_full_name IS NULL OR TRIM(v_app.applicant_full_name) = '' THEN NULL
        WHEN LENGTH(TRIM(v_app.applicant_full_name)) = 1 THEN LEFT(TRIM(v_app.applicant_full_name), 1) || '***'
        ELSE LEFT(TRIM(v_app.applicant_full_name), 1) || REPEAT('*', GREATEST(LENGTH(TRIM(v_app.applicant_full_name)) - 1, 3))
      END,
      'applicant_phone_number', CASE
        WHEN v_clean_phone != '' THEN v_clean_phone
        WHEN v_app.applicant_phone_number IS NOT NULL AND LENGTH(REGEXP_REPLACE(v_app.applicant_phone_number, '\D', '', 'g')) >= 10 THEN
          LEFT(REGEXP_REPLACE(v_app.applicant_phone_number, '\D', '', 'g'), 2) || '******' || RIGHT(REGEXP_REPLACE(v_app.applicant_phone_number, '\D', '', 'g'), 2)
        ELSE NULL
      END,
      'applicant_dob', NULL,
      'applicant_gender', v_app.applicant_gender,
      'village_or_town', v_app.village_or_town,
      'case_details', COALESCE(v_app.case_details, ''),
      'details_completed_at', v_app.details_completed_at,
      'preferred_advocate_id', v_app.preferred_advocate_id,
      'assigned_advocate_id', v_app.assigned_advocate_id,
      'assigned_advocate_name', v_app.adv_full_name,
      'advocate_master', v_advocate,
      'assigned_advocate', v_advocate,
      'advocate_acceptance_status', COALESCE(v_app.advocate_acceptance_status, 'NONE'),
      'assigned_at', v_app.assigned_at,
      'is_withdrawn_by_citizen', v_app.is_withdrawn_by_citizen,
      'withdrawal_reason', NULL,
      'withdrawn_at', v_app.withdrawn_at,
      'created_at', v_app.created_at,
      'updated_at', v_app.updated_at,
      'status_timeline', v_timeline
    );
  END IF;
END;
$function$
;


  create policy "district_admin_view_district_applications"
  on "public"."legal_aid_application"
  as permissive
  for select
  to public
using ((public.is_district_admin(current_district_id) OR public.is_district_forward_party(id)));



  create policy "admin_read_legal_documents"
  on "storage"."objects"
  as permissive
  for select
  to authenticated
using (((bucket_id = 'legal-documents'::text) AND (split_part(name, '/'::text, 1) = 'admin-uploads'::text) AND (EXISTS ( SELECT 1
   FROM public.legal_aid_application application
  WHERE (((application.id)::text = split_part(objects.name, '/'::text, 2)) AND (public.is_admin() OR (public.current_profile_user_type() = ANY (ARRAY['STATE_ADMIN'::public.user_type_enum, 'SUPER_ADMIN'::public.user_type_enum])) OR ((application.current_district_id IS NOT NULL) AND public.is_district_admin(application.current_district_id))))))));



  create policy "admin_upload_legal_documents"
  on "storage"."objects"
  as permissive
  for insert
  to authenticated
with check (((bucket_id = 'legal-documents'::text) AND (split_part(name, '/'::text, 1) = 'admin-uploads'::text) AND (EXISTS ( SELECT 1
   FROM public.legal_aid_application application
  WHERE (((application.id)::text = split_part(objects.name, '/'::text, 2)) AND (public.is_admin() OR (public.current_profile_user_type() = ANY (ARRAY['STATE_ADMIN'::public.user_type_enum, 'SUPER_ADMIN'::public.user_type_enum])) OR ((application.current_district_id IS NOT NULL) AND public.is_district_admin(application.current_district_id))))))));



