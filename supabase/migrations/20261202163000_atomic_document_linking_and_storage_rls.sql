-- Atomic server-side application_document linking and write-only anon Storage RLS

-- 1. Ensure 'OTHER' exists in document_master for miscellaneous Supporting Documents
INSERT INTO "public"."document_master" ("document_code", "document_name", "description", "is_active")
VALUES (
  'OTHER',
  'Other Supporting Document',
  'Additional supporting document attached by applicant',
  true
)
ON CONFLICT ("document_code") DO NOTHING;

-- 2. Upgrade submit_legal_aid_application to atomically link application_document rows
DROP FUNCTION IF EXISTS "public"."submit_legal_aid_application"("p_application" "jsonb");

CREATE OR REPLACE FUNCTION "public"."submit_legal_aid_application"(
    "p_application" "jsonb",
    "p_documents" "jsonb" DEFAULT '[]'::"jsonb"
) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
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
$$;

ALTER FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") OWNER TO "postgres";

REVOKE ALL ON FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") TO "authenticated";
GRANT ALL ON FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") TO "service_role";

-- 3. Storage RLS: write-only anon INSERT to unpredictable UUID draft paths (no SELECT, UPDATE, DELETE, or listing)
DROP POLICY IF EXISTS "anon_update_draft_documents" ON "storage"."objects";
DROP POLICY IF EXISTS "anon_upload_draft_documents" ON "storage"."objects";

CREATE POLICY "anon_upload_draft_documents"
  ON "storage"."objects"
  AS PERMISSIVE
  FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    bucket_id = 'legal-documents'::text
    AND name ~ '^draft-uploads/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.(jpg|jpeg|png|pdf)$'
  );
