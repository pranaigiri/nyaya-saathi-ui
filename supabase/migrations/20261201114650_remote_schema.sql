drop trigger if exists "trg_normalize_profile_phone" on "public"."profiles";

drop function if exists "public"."normalize_phone_number"(p_phone text);

drop function if exists "public"."normalize_profile_phone_before_write"();

set check_function_bodies = off;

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


