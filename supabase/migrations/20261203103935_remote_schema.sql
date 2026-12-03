set check_function_bodies = off;

CREATE OR REPLACE FUNCTION public.application_exists_for_link(app_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM "public"."legal_aid_application"
        WHERE "id" = app_id
    );
$function$
;

CREATE OR REPLACE FUNCTION public.current_profile_status()
 RETURNS public.user_status_enum
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT p.status
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION public.current_profile_user_type()
 RETURNS public.user_type_enum
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT p.user_type
    FROM public.profiles p
    WHERE p.id = auth.uid()
    LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION public.enforce_master_code_immutable()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF COALESCE(to_jsonb(NEW) ->> TG_ARGV[0], '') IS DISTINCT FROM COALESCE(to_jsonb(OLD) ->> TG_ARGV[0], '') THEN
        RAISE EXCEPTION '% of %.% is immutable (locked value: %)',
            TG_ARGV[0], TG_TABLE_SCHEMA, TG_TABLE_NAME, to_jsonb(OLD) ->> TG_ARGV[0];
    END IF;
    RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.forward_application(p_application_id uuid, p_target_district_id uuid)
 RETURNS public.legal_aid_application
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_app      public.legal_aid_application;
  v_updated  public.legal_aid_application;
BEGIN
  -- 1) The caller must be a geo/global admin at all.
  IF NOT public.is_geo_admin() THEN
    RAISE EXCEPTION 'Permission denied: only (geo) admins can forward applications';
  END IF;

  -- 2) The application must exist (load current state for authz + audit).
  SELECT * INTO v_app
  FROM public.legal_aid_application
  WHERE id = p_application_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Application not found';
  END IF;

  -- 3) The caller must be authorized to move it:
  --      * geo-admin holding the application in their district, or
  --      * state/super admin (global access).
  IF NOT (public.is_admin() OR public.current_profile_user_type() IN ('STATE_ADMIN', 'SUPER_ADMIN')) THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.admin_scope s
      WHERE s.user_id = auth.uid()
        AND s.scope_level = 'DISTRICT'
        AND s.district_id = v_app.current_district_id
    ) THEN
      RAISE EXCEPTION 'Permission denied: application is not currently in your district';
    END IF;
  END IF;

  -- 4) Move it (target district must exist - FK will enforce). The
  --    BEFORE UPDATE trigger writes the application_forward_log audit
  --    row (single source of truth - no duplicate logging).
  UPDATE public.legal_aid_application
     SET current_district_id = p_target_district_id
   WHERE id = p_application_id
  RETURNING * INTO v_updated;

  RETURN v_updated;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.get_my_profile()
 RETURNS public.profiles
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT *
    FROM public.profiles
    WHERE id = auth.uid()
    LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION public.handle_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        LEFT JOIN public.admin_scope s ON s.user_id = p.id
        WHERE p.id = auth.uid()
          AND p.status = 'ACTIVE'
          AND (
                p.user_type IN ('ADMIN', 'SUPER_ADMIN')
                OR s.is_global_super_admin = TRUE
          )
    );
$function$
;

CREATE OR REPLACE FUNCTION public.is_district_admin(dist_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        LEFT JOIN public.admin_scope s ON s.user_id = p.id
        WHERE p.id = auth.uid()
          AND p.status = 'ACTIVE'
          AND (
                p.user_type IN ('ADMIN', 'SUPER_ADMIN')
                OR s.is_global_super_admin = TRUE
                OR s.district_id = dist_id
          )
    );
$function$
;

CREATE OR REPLACE FUNCTION public.is_district_forward_party(p_application_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.application_forward_log f
        JOIN public.profiles p
          ON p.id = auth.uid()
         AND p.status = 'ACTIVE'
        JOIN public.admin_scope s
          ON s.user_id = p.id
        WHERE f.application_id = p_application_id
          AND s.district_id IS NOT NULL
          AND s.district_id IN (f.from_district_id, f.to_district_id)
    );
$function$
;

CREATE OR REPLACE FUNCTION public.is_geo_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        LEFT JOIN public.admin_scope s ON s.user_id = p.id
        WHERE p.id = auth.uid()
          AND p.status = 'ACTIVE'
          AND (
                p.user_type IN ('ADMIN', 'SUPER_ADMIN', 'STATE_ADMIN', 'DISTRICT_ADMIN')
                OR s.is_global_super_admin = TRUE
                OR s.scope_level IN ('DISTRICT', 'STATE')
                OR s.district_id IS NOT NULL
                OR s.state_id IS NOT NULL
          )
    );
$function$
;

CREATE OR REPLACE FUNCTION public.is_state_admin(p_state_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles p
        LEFT JOIN public.admin_scope s ON s.user_id = p.id
        WHERE p.id = auth.uid()
          AND p.status = 'ACTIVE'
          AND (
                p.user_type IN ('ADMIN', 'SUPER_ADMIN', 'STATE_ADMIN')
                OR s.is_global_super_admin = TRUE
                OR s.state_id = p_state_id
          )
    );
$function$
;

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


