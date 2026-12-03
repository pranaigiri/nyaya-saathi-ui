-- ============================================================================
-- TEST SUITE: Storage Bucket Provisioning, Submit-Time Existence Check & Orphan Helper
-- Run inside Supabase SQL Editor or via psql transaction
-- ============================================================================

BEGIN;

SAVEPOINT test_start;

DO $$
DECLARE
  v_bucket_public boolean;
  v_bucket_limit bigint;
  v_bucket_mimes text[];
  v_test_dist_id uuid;
  v_test_taluka_id uuid;
  v_test_cat_id uuid;
  v_test_case_id uuid;
  v_app_payload jsonb;
  v_missing_path text := 'draft-uploads/11111111-1111-4111-8111-111111111111/22222222-2222-4222-8222-222222222222.jpg';
  v_present_path text := 'draft-uploads/11111111-1111-4111-8111-111111111111/33333333-3333-4333-8333-333333333333.pdf';
  v_orphan_old_path text := 'draft-uploads/44444444-4444-4444-8444-444444444444/55555555-5555-4555-8555-555555555555.jpg';
  v_recent_path text := 'draft-uploads/44444444-4444-4444-8444-444444444444/66666666-6666-4666-8666-666666666666.png';
  v_fk_failed boolean := false;
  v_submit_result jsonb;
  v_created_app_id uuid;
  v_orphan_paths text[];
BEGIN
  RAISE NOTICE '>>> STARTING STORAGE BUCKET & HARDENING TEST SUITE <<<';

  -- 1. Verify legal-documents bucket configuration
  SELECT public, file_size_limit, allowed_mime_types
    INTO v_bucket_public, v_bucket_limit, v_bucket_mimes
    FROM storage.buckets
   WHERE id = 'legal-documents';

  ASSERT v_bucket_public IS NOT NULL, 'FAIL: legal-documents bucket does not exist';
  ASSERT v_bucket_public = false, 'FAIL: legal-documents bucket must be private';
  ASSERT v_bucket_limit = 5242880, 'FAIL: legal-documents file_size_limit must be 5242880 (5 MB)';
  ASSERT v_bucket_mimes @> ARRAY['image/jpeg', 'image/png', 'application/pdf']
     AND array_length(v_bucket_mimes, 1) = 3,
    'FAIL: legal-documents allowed_mime_types mismatch';

  -- Resolve reference master IDs
  SELECT id INTO v_test_dist_id FROM public.district_master LIMIT 1;
  SELECT id INTO v_test_taluka_id FROM public.taluka_master WHERE district_id = v_test_dist_id LIMIT 1;
  SELECT id INTO v_test_cat_id FROM public.legal_aid_category LIMIT 1;
  SELECT id INTO v_test_case_id FROM public.case_type_master LIMIT 1;

  v_app_payload := jsonb_build_object(
    'category_id', v_test_cat_id,
    'applicant_full_name', 'Storage Hardening Test',
    'applicant_phone_number', '9800011122',
    'applicant_dob', '1990-01-01',
    'applicant_gender', 'FEMALE',
    'applicant_district_id', v_test_dist_id,
    'case_type_id', v_test_case_id,
    'current_district_id', v_test_dist_id,
    'current_taluka_id', v_test_taluka_id,
    'case_details', 'Testing submit-time storage existence verification'
  );

  -- 2. Verify submit_legal_aid_application rejects missing storage object with foreign_key_violation
  BEGIN
    PERFORM public.submit_legal_aid_application(
      v_app_payload,
      jsonb_build_array(
        jsonb_build_object(
          'document_code', 'OTHER',
          'file_url', v_missing_path,
          'file_name', 'missing.jpg',
          'file_size_in_bytes', 1024
        )
      )
    );
  EXCEPTION WHEN foreign_key_violation THEN
    v_fk_failed := true;
  END;

  ASSERT v_fk_failed, 'FAIL: submit_legal_aid_application did not raise foreign_key_violation for missing storage object';

  -- 3. Insert valid object and verify submit_legal_aid_application succeeds
  INSERT INTO storage.objects (bucket_id, name, created_at)
  VALUES
    ('legal-documents', v_present_path, now() - interval '72 hours'),
    ('legal-documents', v_orphan_old_path, now() - interval '72 hours'),
    ('legal-documents', v_recent_path, now() - interval '2 hours');

  v_submit_result := public.submit_legal_aid_application(
    v_app_payload,
    jsonb_build_array(
      jsonb_build_object(
        'document_code', 'OTHER',
        'file_url', v_present_path,
        'file_name', 'present.pdf',
        'file_size_in_bytes', 2048
      )
    )
  );

  v_created_app_id := (v_submit_result->>'id')::uuid;
  ASSERT v_created_app_id IS NOT NULL, 'FAIL: Expected created application id';

  ASSERT EXISTS (
    SELECT 1
      FROM public.application_document
     WHERE application_id = v_created_app_id
       AND file_url = v_present_path
  ), 'FAIL: application_document row was not linked';

  -- 4. Verify get_orphan_draft_document_paths returns only unlinked drafts older than 48h
  SELECT array_agg(name)
    INTO v_orphan_paths
    FROM public.get_orphan_draft_document_paths(48, 100);

  ASSERT v_orphan_old_path = ANY(v_orphan_paths),
    'FAIL: Expected old unlinked draft path in orphan list';
  ASSERT NOT (v_present_path = ANY(v_orphan_paths)),
    'FAIL: Linked application_document path must NOT appear in orphan list';
  ASSERT NOT (v_recent_path = ANY(v_orphan_paths)),
    'FAIL: Recent (<48h) draft path must NOT appear in orphan list';

  -- 5. Verify anon execute privileges remain revoked on both RPCs
  ASSERT NOT has_function_privilege(
    'anon',
    'public.submit_legal_aid_application(jsonb, jsonb)',
    'EXECUTE'
  ), 'FAIL: anon must not have EXECUTE on submit_legal_aid_application';

  ASSERT NOT has_function_privilege(
    'anon',
    'public.get_orphan_draft_document_paths(integer, integer)',
    'EXECUTE'
  ), 'FAIL: anon must not have EXECUTE on get_orphan_draft_document_paths';

  RAISE NOTICE '>>> ALL STORAGE BUCKET & HARDENING TESTS PASSED <<<';
END $$;

ROLLBACK TO SAVEPOINT test_start;
ROLLBACK;
