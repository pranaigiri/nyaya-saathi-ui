-- Verification Test: Duplicate Phone Number Signup Prevention
-- Run inside a transaction so no test data persists.

BEGIN;

-- 1. Verify normalize_phone_number() consistency
DO $$
BEGIN
  ASSERT public.normalize_phone_number('9876543210') = '9876543210', 'Standard 10-digit failed';
  ASSERT public.normalize_phone_number('+91 98765 43210') = '9876543210', '+91 formatted failed';
  ASSERT public.normalize_phone_number('919876543210') = '9876543210', '91 prefix failed';
  ASSERT public.normalize_phone_number('98765-43210') = '9876543210', 'Hyphenated failed';
  ASSERT public.normalize_phone_number('   ') IS NULL, 'Blank phone should normalize to NULL';
  ASSERT public.normalize_phone_number(NULL) IS NULL, 'NULL phone should remain NULL';
END $$;

-- 2. Verify first signup creates normalized profile and second signup with formatted duplicate fails atomically
DO $$
DECLARE
  v_user1_id uuid := gen_random_uuid();
  v_user2_id uuid := gen_random_uuid();
  v_user3_id uuid := gen_random_uuid();
  v_profile_phone text;
  v_auth_count int;
  v_profile_count int;
  v_caught_23505 boolean := false;
BEGIN
  -- User 1: new phone with +91 formatting
  INSERT INTO auth.users (id, email, raw_user_meta_data, aud, role)
  VALUES (
    v_user1_id,
    'test_dup_1@example.com',
    jsonb_build_object('full_name', 'Test User 1', 'phone_number', '+91 98765 00001'),
    'authenticated',
    'authenticated'
  );

  SELECT phone_number INTO v_profile_phone
  FROM public.profiles
  WHERE id = v_user1_id;

  ASSERT v_profile_phone = '9876500001', 'Profile phone_number was not normalized on signup';

  -- User 2: same phone in different formatting (must fail with 23505 and leave no orphan)
  BEGIN
    INSERT INTO auth.users (id, email, raw_user_meta_data, aud, role)
    VALUES (
      v_user2_id,
      'test_dup_2@example.com',
      jsonb_build_object('full_name', 'Test User 2', 'phone_number', '919876500001'),
      'authenticated',
      'authenticated'
    );
  EXCEPTION
    WHEN unique_violation THEN
      v_caught_23505 := true;
  END;

  ASSERT v_caught_23505, 'Duplicate formatted phone signup should have raised unique_violation (23505)';

  SELECT COUNT(*) INTO v_auth_count FROM auth.users WHERE id = v_user2_id;
  SELECT COUNT(*) INTO v_profile_count FROM public.profiles WHERE id = v_user2_id;
  ASSERT v_auth_count = 0, 'Orphaned auth.users record found after failed duplicate signup';
  ASSERT v_profile_count = 0, 'Orphaned public.profiles record found after failed duplicate signup';

  -- User 3: different phone succeeds
  INSERT INTO auth.users (id, email, raw_user_meta_data, aud, role)
  VALUES (
    v_user3_id,
    'test_dup_3@example.com',
    jsonb_build_object('full_name', 'Test User 3', 'phone_number', '9876500002'),
    'authenticated',
    'authenticated'
  );

  SELECT COUNT(*) INTO v_profile_count FROM public.profiles WHERE id = v_user3_id;
  ASSERT v_profile_count = 1, 'Third user with different phone should have profile created';
END $$;

ROLLBACK;
