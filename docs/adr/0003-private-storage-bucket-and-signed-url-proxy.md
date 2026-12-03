# Private Storage Bucket and Signed-URL Proxy

Status: accepted

Both authenticated citizens and unauthenticated guests can upload **Supporting Documents** when submitting a **Legal Aid Application**. All files are stored in a private `legal-documents` Supabase Storage bucket under unpredictable `draft-uploads/<draftUuid>/<documentId>.<ext>` paths with write-only `anon`/`authenticated` `INSERT` RLS, zero citizen `SELECT` RLS on `storage.objects`, and short-lived signed download URLs issued exclusively by the `get-document-signed-url` Edge Function (`service_role`) after verifying ownership or SLSA staff authorization.

## Considered Options

- **User-scoped storage paths (`<applicantId>/...`) with direct Storage `SELECT` RLS**: Simpler for authenticated reads, but breaks unauthenticated guest submissions (no `auth.uid()` at upload time) and couples storage paths to user identity before an application exists.
- **Public bucket with unguessable UUID paths**: Eliminates signed-URL round trips, but leaves sensitive legal aid documents permanently accessible to anyone who obtains or leaks a URL and prevents revoking access on masked tracking views.

## Consequences

- `ApplicationRepository` and `submit-application` / `submit_legal_aid_application` must validate `draft-uploads/<uuid>/<uuid>.(jpg|jpeg|png|pdf)` paths and verify object existence in `storage.objects` at submit time.
- Citizens cannot read or list `storage.objects` directly; all post-submit document previews and **Application PDF** attachment downloads go through `get-document-signed-url` (120-second TTL) and are omitted on unauthenticated masked tracking views.
- Unlinked `draft-uploads/` objects older than 48 hours must be pruned via the Supabase Storage API (`cleanup-orphan-drafts` Edge Function) rather than raw SQL `DELETE` on `storage.objects`.
