// supabase/functions/get-document-signed-url/index.ts

import { corsHeaders, handleCors } from "../_shared/cors.ts";
import { getServiceRoleClient } from "../_shared/supabase_client.ts";

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SIGNED_URL_EXPIRY_SECONDS = 120;

interface SignedUrlRequestBody {
  application_id?: unknown;
  document_id?: unknown;
}

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function errorResponse(code: string, message: string, status = 400) {
  return jsonResponse({ error: code, message }, status);
}

async function isAuthorizedSlsaStaff(
  supabase: ReturnType<typeof getServiceRoleClient>,
  userId: string,
  applicationDistrictId: string | null,
): Promise<boolean> {
  const { data: profile, error: profileErr } = await supabase
    .from("profiles")
    .select("user_type, status")
    .eq("id", userId)
    .maybeSingle();

  if (profileErr || !profile || profile.status !== "ACTIVE") {
    return false;
  }

  const userType = String(profile.user_type ?? "").toUpperCase();
  if (
    userType === "ADMIN" ||
    userType === "SUPER_ADMIN" ||
    userType === "STATE_ADMIN"
  ) {
    return true;
  }

  const { data: scopes, error: scopeErr } = await supabase
    .from("admin_scope")
    .select("is_global_super_admin, scope_level, district_id")
    .eq("user_id", userId);

  if (scopeErr || !Array.isArray(scopes)) {
    return false;
  }

  return scopes.some((scope) => {
    if (scope.is_global_super_admin === true) return true;
    const level = String(scope.scope_level ?? "").toUpperCase();
    if (level === "GLOBAL" || level === "STATE") return true;
    if (
      applicationDistrictId &&
      scope.district_id &&
      String(scope.district_id) === applicationDistrictId
    ) {
      return true;
    }
    return false;
  });
}

Deno.serve(async (req: Request) => {
  const corsRes = handleCors(req);
  if (corsRes) return corsRes;

  if (req.method !== "POST") {
    return errorResponse("INVALID_INPUT", "Method not allowed", 405);
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.startsWith("Bearer ")
    ? authHeader.slice(7).trim()
    : "";

  if (!token) {
    return errorResponse(
      "UNAUTHORIZED",
      "Authentication required to access supporting documents.",
      401,
    );
  }

  const supabase = getServiceRoleClient();

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser(token);

  if (authError || !user) {
    return errorResponse(
      "UNAUTHORIZED",
      "Invalid or expired authentication session.",
      401,
    );
  }

  let body: SignedUrlRequestBody;
  try {
    body = await req.json();
  } catch (_) {
    return errorResponse("INVALID_INPUT", "Invalid JSON body", 400);
  }

  const applicationId =
    typeof body.application_id === "string" ? body.application_id.trim() : "";
  if (!UUID_REGEX.test(applicationId)) {
    return errorResponse("INVALID_INPUT", "Valid application_id is required", 400);
  }

  const documentId =
    typeof body.document_id === "string" && body.document_id.trim().length > 0
      ? body.document_id.trim()
      : null;
  if (documentId !== null && !UUID_REGEX.test(documentId)) {
    return errorResponse("INVALID_INPUT", "Invalid document_id", 400);
  }

  const { data: app, error: appError } = await supabase
    .from("legal_aid_application")
    .select("id, applicant_id, current_district_id")
    .eq("id", applicationId)
    .maybeSingle();

  if (appError) {
    console.error("Failed to load application:", appError);
    return errorResponse("TRY_AGAIN", "Failed to verify application access", 500);
  }

  if (!app) {
    return errorResponse("NOT_FOUND", "Application not found", 404);
  }

  const isOwner = app.applicant_id !== null && String(app.applicant_id) === user.id;
  const hasAccess =
    isOwner ||
    (await isAuthorizedSlsaStaff(
      supabase,
      user.id,
      app.current_district_id ? String(app.current_district_id) : null,
    ));

  if (!hasAccess) {
    return errorResponse(
      "FORBIDDEN",
      "You are not authorized to access documents for this application.",
      403,
    );
  }

  let docQuery = supabase
    .from("application_document")
    .select(
      "id, document_id, file_url, file_name, file_size_in_bytes, is_verified, uploaded_at, document_master(document_code, document_name)",
    )
    .eq("application_id", applicationId)
    .order("uploaded_at", { ascending: true });

  if (documentId) {
    docQuery = docQuery.eq("id", documentId);
  }

  const { data: docs, error: docsError } = await docQuery;
  if (docsError) {
    console.error("Failed to fetch application_document rows:", docsError);
    return errorResponse("TRY_AGAIN", "Failed to load supporting documents", 500);
  }

  const signedDocuments = [];
  for (const row of docs ?? []) {
    const fileUrl = typeof row.file_url === "string" ? row.file_url.trim() : "";
    if (!fileUrl) continue;

    const { data: signedData, error: signError } = await supabase.storage
      .from("legal-documents")
      .createSignedUrl(fileUrl, SIGNED_URL_EXPIRY_SECONDS);

    if (signError || !signedData?.signedUrl) {
      console.error("Failed to create signed URL:", signError);
      return errorResponse(
        "TRY_AGAIN",
        "Failed to generate signed document URL",
        500,
      );
    }

    const master =
      row.document_master && typeof row.document_master === "object"
        ? (row.document_master as Record<string, unknown>)
        : null;

    signedDocuments.push({
      id: row.id,
      document_code: master?.document_code ?? "OTHER",
      document_name: master?.document_name ?? "Supporting Document",
      file_name: row.file_name,
      file_size_in_bytes: row.file_size_in_bytes ?? 0,
      is_verified: row.is_verified === true,
      uploaded_at: row.uploaded_at,
      signed_url: signedData.signedUrl,
      expires_in: SIGNED_URL_EXPIRY_SECONDS,
      is_masked: false,
    });
  }

  return jsonResponse({
    application_id: applicationId,
    documents: signedDocuments,
    expires_in: SIGNED_URL_EXPIRY_SECONDS,
  });
});
