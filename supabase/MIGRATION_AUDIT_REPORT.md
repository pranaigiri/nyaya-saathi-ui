# Supabase Migration Audit Report — Nyaya Saathi

**Project:** `nyaya-saathi-db-v3` (ref: `rzcubveosldxzcbvzidu`, Postgres 17.11.0.003)  
**Audit Date:** 2026-12-01  
**Status:** Diagnosed (No production changes applied yet; awaiting approval)

---

## 1. Executive Summary & Root Cause

Running `supabase db push` reported `"Remote database is up to date."` while expected database functions were missing from production because of a **nested `supabase/` working directory**:

1. At `2026-12-01 11:55:11` UTC, `supabase db pull` was executed from inside `supabase/migrations/` instead of the repository root (`c:\ASEProjects\nyaya-saathi-ui`).
2. That created a nested project directory at `supabase/migrations/supabase/`, containing:
   - `supabase/migrations/supabase/.temp/project-ref` (`rzcubveosldxzcbvzidu`)
   - `supabase/migrations/supabase/migrations/20261201115511_remote_schema.sql`
3. On the remote database, `supabase_migrations.schema_migrations` contains **only one row**:
   - `version = '20261201115511'`, `name = 'remote_schema'`
4. When `supabase db push` is executed from `supabase/migrations/` (verified via `supabase db push --dry-run --dns-resolver https --workdir supabase/migrations`), the CLI reads `supabase/migrations/supabase/migrations/`, sees only `20261201115511_remote_schema.sql`, matches it against remote `20261201115511`, and outputs:
   ```json
   {"upToDate":true,"dryRun":true,"migrations":[],"seeds":[],"roles":[],"message":"Remote database is up to date."}
   ```
   completely ignoring all 10 migration files in `supabase/migrations/` (including `20261201120000_fix_duplicate_phone_signup.sql`).
5. Conversely, running `supabase db push --dry-run --dns-resolver https` from the repository root fails with `DbPushMissingLocalError`:
   > `Remote migration versions not found in local migrations directory.` (referencing `20261201115511`).
6. Additionally, `supabase migration list` without `--dns-resolver https` fails in this environment with `DbConfigLoginRoleNetworkError: failed to initialise login role: TransportError`.

---

## 2. Local vs. Remote Migration History Comparison

Query executed on remote:
```sql
SELECT version, name FROM supabase_migrations.schema_migrations ORDER BY version;
```

| Version | Local (`supabase/migrations/`) | Nested (`supabase/migrations/supabase/migrations/`) | Remote (`schema_migrations`) | Status |
|---|---|---|---|---|
| `20260913103637` | `20260913103637_remote_schema.sql` | — | Absent | Schema already present on remote; history entry missing |
| `20260913132411` | `20260913132411_remote_schema.sql` | — | Absent | Schema already present on remote; history entry missing |
| `20261010163000` | `20261010163000_quick_callback_mode.sql` | — | Absent | Schema already present on remote; history entry missing |
| `20261012143000` | `20261012143000_update_track_application_details.sql` | — | Absent | Schema already present on remote; history entry missing |
| `20261025203000` | `20261025203000_allow_optional_case_and_details_in_full_mode.sql` | — | Absent | Schema already present on remote; history entry missing |
| `20261025210000` | `20261025210000_allow_direct_id_tracking_without_phone.sql` | — | Absent | Schema already present on remote; history entry missing |
| `20261112200000` | `20261112200000_duplicate_callback_prevention_and_queue_estimation.sql` | — | Absent | Schema already present on remote; history entry missing |
| `20261201070441` | `20261201070441_remote_schema.sql` | — | Absent | Auto-pulled diff; contains `DROP FUNCTION normalize_phone_number` & `normalize_profile_phone_before_write` |
| `20261201114650` | `20261201114650_remote_schema.sql` | — | Absent | Auto-pulled diff; contains `DROP FUNCTION normalize_phone_number` & `normalize_profile_phone_before_write` |
| `20261201115511` | **Absent** | `20261201115511_remote_schema.sql` | **Applied** | Pulled from wrong CWD; exact snapshot of current remote DB |
| `20261201120000` | `20261201120000_fix_duplicate_phone_signup.sql` | — | Absent | **Never deployed** to remote |
| `20261201180000` | `20261201180000_restore_phone_normalization_and_signup_guard.sql` | — | Absent | Prepared forward-only repair migration |

Note: `supabase/config.toml` does not exist at the repository root.

---

## 3. Missing & Outdated Objects Inventory

Comparing local migrations (specifically `20261201120000_fix_duplicate_phone_signup.sql`) against remote `pg_proc` and `pg_trigger`:

| Object | Type | Schema | Remote State | Expected State | Classification |
|---|---|---|---|---|---|
| `normalize_phone_number(p_phone text)` | Function (`text`) | `public` | **Missing** | `IMMUTABLE`, `SET search_path = public, pg_temp` | Missing remotely (never deployed) |
| `normalize_profile_phone_before_write()` | Trigger Function (`trigger`) | `public` | **Missing** | `SET search_path = public, pg_temp` | Missing remotely (never deployed) |
| `trg_normalize_profile_phone` | Trigger on `public.profiles` | `public` | **Missing** | `BEFORE INSERT OR UPDATE OF phone_number` | Missing remotely (never deployed) |
| `handle_new_user_signup()` | Trigger Function (`trigger`) | `public` | **Outdated** (`SET search_path TO ''`) | Hardened with `normalize_phone_number`, `pg_advisory_xact_lock`, and `23505` duplicate guard | Present remotely with old definition |

All 26 existing functions in `public` (including all RPCs called by Flutter and Edge Functions: `get_my_profile`, `get_callback_queue_estimate`, `create_quick_application`, `submit_legal_aid_application`, `track_application`, `track_applications_by_phone`) are present on remote and match `20261201115511_remote_schema.sql`.

Remote `public.profiles` currently has 12 rows, 2 with `phone_number`, 0 non-10-digit phone numbers, and `profiles_phone_number_key` unique index intact.

---

## 4. Safe Remediation Plan

### Step 1: Backup Production Database
Create schema and data backups before any changes:
```powershell
supabase db dump --linked --dns-resolver https -f supabase/backup_20261201_schema.sql
supabase db dump --linked --dns-resolver https --data-only -f supabase/backup_20261201_data.sql
```

### Step 2: Fix Nested Directory Structure
Move the orphaned snapshot up to `supabase/migrations/` and remove the accidental nested `supabase/migrations/supabase/` folder:
```powershell
Move-Item supabase/migrations/supabase/migrations/20261201115511_remote_schema.sql supabase/migrations/20261201115511_remote_schema.sql
Remove-Item -Recurse -Force supabase/migrations/supabase
```

### Step 3: Reconcile Remote Migration History (Non-Destructive)
Mark the 9 historical migrations already captured by `20261201115511_remote_schema.sql` as `applied` (do NOT mark `20261201120000` or `20261201180000` as applied):
```powershell
supabase migration repair --status applied 20260913103637 20260913132411 20261010163000 20261012143000 20261025203000 20261025210000 20261112200000 20261201070441 20261201114650 --dns-resolver https
```

### Step 4: Dry-Run & Deploy from Repository Root
From `c:\ASEProjects\nyaya-saathi-ui`:
```powershell
supabase migration list --dns-resolver https
supabase db push --dry-run --dns-resolver https
supabase db push --dns-resolver https
```
If `20261201120000_fix_duplicate_phone_signup.sql` and `20261201180000_restore_phone_normalization_and_signup_guard.sql` are both pending, both are idempotent (`CREATE OR REPLACE FUNCTION`, `DROP TRIGGER IF EXISTS ... CREATE TRIGGER`), or `20261201120000` can be marked applied after `20261201180000` (or vice versa) — running both in order is completely safe.

### Step 5: Post-Deployment Verification Queries
```sql
SELECT proname, pg_get_function_identity_arguments(oid), prosecdef, proconfig
FROM pg_proc
WHERE pronamespace = 'public'::regnamespace
  AND proname IN ('normalize_phone_number', 'normalize_profile_phone_before_write', 'handle_new_user_signup');

SELECT tgname, tgenabled
FROM pg_trigger
WHERE tgrelid = 'public.profiles'::regclass AND NOT tgisinternal;
```
