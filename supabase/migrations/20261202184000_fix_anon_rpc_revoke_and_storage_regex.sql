-- Revoke anon execute on submit_legal_aid_application and ensure clean storage RLS regex

REVOKE ALL ON FUNCTION "public"."submit_legal_aid_application"("p_application" "jsonb", "p_documents" "jsonb") FROM "anon";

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
