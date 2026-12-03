-- 1. Verify referenced storage objects exist in legal-documents before linking
-- 2. Add service_role-only helper to list orphaned draft-uploads/ paths for Storage API cleanup

CREATE OR REPLACE FUNCTION "public"."submit_legal_aid_application"(
    "p_application" "jsonb",
    "p_documents" "jsonb" DEFAULT '[]'::"jsonb"
) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $_$
DECLARE
    v_applicant_id uuid := auth.uid();
    v_new_id       uuid;
    v_result       jsonb;
    v_doc          jsonb;
    v_doc_code     text;
    v_doc_id       uuid;
    v_file_url     text;
    v_file_name    text;
    v_file_size    bigint;
    v_doc_count    integer := 0;
BEGIN
    INSERT INTO "public"."legal_aid_application" (
        "applicant_id",
        "category_id",
        "applicant_full_name",
        "applicant_phone_number",
        "applicant_dob",
        "applicant_gender",
        "village_or_town",
        "applicant_district_id",
        "case_type_id",
        "current_district_id",
        "current_taluka_id",
        "case_details",
        "preferred_advocate_id",
        "tracking_number"
    ) VALUES (
        v_applicant_id,
        ("p_application"->>'category_id')::uuid,
        "p_application"->>'applicant_full_name',
        "p_application"->>'applicant_phone_number',
        ("p_application"->>'applicant_dob')::date,
        UPPER("p_application"->>'applicant_gender'),
        NULLIF("p_application"->>'village_or_town', ''),
        ("p_application"->>'applicant_district_id')::uuid,
        ("p_application"->>'case_type_id')::uuid,
        ("p_application"->>'current_district_id')::uuid,
        ("p_application"->>'current_taluka_id')::uuid,
        "p_application"->>'case_details',
        NULLIF("p_application"->>'preferred_advocate_id', '')::uuid,
        NULLIF("p_application"->>'tracking_number', '')
    )
    RETURNING "id" INTO v_new_id;

    IF p_documents IS NOT NULL AND jsonb_typeof(p_documents) = 'array' THEN
        FOR v_doc IN SELECT value FROM jsonb_array_elements(p_documents)
        LOOP
            v_doc_count := v_doc_count + 1;
            IF v_doc_count > 5 THEN
                RAISE EXCEPTION 'Maximum of 5 supporting documents allowed per application';
            END IF;

            v_doc_code := COALESCE(NULLIF(BTRIM(v_doc->>'document_code'), ''), 'OTHER');
            v_file_url := NULLIF(BTRIM(v_doc->>'file_url'), '');
            v_file_name := NULLIF(BTRIM(v_doc->>'file_name'), '');
            v_file_size := NULLIF(v_doc->>'file_size_in_bytes', '')::bigint;

            IF v_file_url IS NULL OR v_file_name IS NULL THEN
                RAISE EXCEPTION 'Document file_url and file_name are required';
            END IF;

            IF v_file_url !~ '^draft-uploads/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.(jpg|jpeg|png|pdf)$' THEN
                RAISE EXCEPTION 'Invalid document storage path';
            END IF;

            IF NOT EXISTS (
                SELECT 1
                FROM "storage"."objects" o
                WHERE o."bucket_id" = 'legal-documents'
                  AND o."name" = v_file_url
            ) THEN
                RAISE EXCEPTION 'Referenced storage object does not exist: %', v_file_url
                    USING ERRCODE = 'foreign_key_violation';
            END IF;

            SELECT d."id"
              INTO v_doc_id
              FROM "public"."document_master" d
             WHERE d."document_code" = v_doc_code
             LIMIT 1;

            IF v_doc_id IS NULL THEN
                SELECT d."id"
                  INTO v_doc_id
                  FROM "public"."document_master" d
                 WHERE d."document_code" = 'OTHER'
                 LIMIT 1;
            END IF;

            IF v_doc_id IS NULL THEN
                RAISE EXCEPTION 'Unknown document_code: %', v_doc_code;
            END IF;

            INSERT INTO "public"."application_document" (
                "application_id",
                "document_id",
                "file_url",
                "file_name",
                "file_size_in_bytes"
            ) VALUES (
                v_new_id,
                v_doc_id,
                v_file_url,
                v_file_name,
                v_file_size
            );
        END LOOP;
    END IF;

    SELECT to_jsonb(a)
      INTO v_result
      FROM "public"."legal_aid_application" a
     WHERE a."id" = v_new_id;

    RETURN v_result;
END;
$_$;

REVOKE ALL ON FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") FROM PUBLIC;
REVOKE ALL ON FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") FROM "anon";
GRANT EXECUTE ON FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") TO "authenticated", "service_role";

CREATE OR REPLACE FUNCTION "public"."get_orphan_draft_document_paths"(
    "p_older_than_hours" integer DEFAULT 48,
    "p_limit" integer DEFAULT 100
) RETURNS TABLE("name" text)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
    SELECT o."name"
    FROM "storage"."objects" o
    WHERE o."bucket_id" = 'legal-documents'
      AND o."name" LIKE 'draft-uploads/%'
      AND o."created_at" < (now() - make_interval(hours => GREATEST(1, p_older_than_hours)))
      AND NOT EXISTS (
          SELECT 1
          FROM "public"."application_document" ad
          WHERE ad."file_url" = o."name"
      )
    ORDER BY o."created_at" ASC
    LIMIT GREATEST(1, LEAST(p_limit, 500));
$$;

REVOKE ALL ON FUNCTION "public"."get_orphan_draft_document_paths"(integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION "public"."get_orphan_draft_document_paths"(integer, integer) FROM "anon", "authenticated";
GRANT EXECUTE ON FUNCTION "public"."get_orphan_draft_document_paths"(integer, integer) TO "service_role";
