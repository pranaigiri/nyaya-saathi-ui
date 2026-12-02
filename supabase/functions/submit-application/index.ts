// supabase/functions/submit-application/index.ts

import { corsHeaders, handleCors } from "../_shared/cors.ts";
import { hashWithPepper } from "../_shared/hash.ts";
import { validatePhone, sanitizeText } from "../_shared/validation.ts";
import { getServiceRoleClient } from "../_shared/supabase_client.ts";
import { checkRateLimit, logAttempt, extractClientIp } from "../_shared/rate_limit.ts";
import { verifyAppCheckToken } from "../_shared/app_check.ts";
import { generateCaptchaChallenge, verifyCaptchaSolution } from "../_shared/captcha.ts";

interface DocumentLinkInput {
  document_code: string;
  file_url: string;
  file_name: string;
  file_size_in_bytes: number | null;
}

interface SubmitRequestBody {
  mode?: "QUICK_CALLBACK" | "FULL";
  phone?: unknown;
  name?: unknown;
  district_id?: string | null;
  note?: unknown;
  full_payload?: Record<string, unknown>;
  documents?: unknown;
  device_id?: unknown;
  honeypot?: unknown;
  client_elapsed_ms?: unknown;
  app_check_token?: unknown;
  captcha_token?: unknown;
  captcha_solution?: unknown;
}

const DRAFT_STORAGE_PATH_REGEX =
  /^draft-uploads\/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.(jpg|jpeg|png|pdf)$/;
const MAX_DOCUMENTS_PER_APPLICATION = 5;
const MAX_DOCUMENT_SIZE_BYTES = 5 * 1024 * 1024;

function validateDocumentLinks(
  rawDocs: unknown
): { valid: true; documents: DocumentLinkInput[] } | { valid: false; reason: string } {
  if (rawDocs === undefined || rawDocs === null) {
    return { valid: true, documents: [] };
  }
  if (!Array.isArray(rawDocs)) {
    return { valid: false, reason: "documents must be an array" };
  }
  if (rawDocs.length > MAX_DOCUMENTS_PER_APPLICATION) {
    return { valid: false, reason: "Too many supporting documents" };
  }

  const normalized: DocumentLinkInput[] = [];
  for (const item of rawDocs) {
    if (!item || typeof item !== "object") {
      return { valid: false, reason: "Invalid document entry" };
    }
    const record = item as Record<string, unknown>;
    const docCode =
      typeof record.document_code === "string" && record.document_code.trim().length > 0
        ? record.document_code.trim()
        : "OTHER";
    const fileUrl = typeof record.file_url === "string" ? record.file_url.trim() : "";
    const fileName = typeof record.file_name === "string" ? record.file_name.trim() : "";
    const rawSize = record.file_size_in_bytes;

    if (!DRAFT_STORAGE_PATH_REGEX.test(fileUrl)) {
      return { valid: false, reason: "Invalid document storage path" };
    }
    if (fileName.length === 0 || fileName.length > 255) {
      return { valid: false, reason: "Invalid document file name" };
    }

    let fileSize: number | null = null;
    if (rawSize !== undefined && rawSize !== null) {
      if (
        typeof rawSize !== "number" ||
        !Number.isFinite(rawSize) ||
        rawSize <= 0 ||
        rawSize > MAX_DOCUMENT_SIZE_BYTES
      ) {
        return { valid: false, reason: "Invalid document file size" };
      }
      fileSize = Math.trunc(rawSize);
    }

    normalized.push({
      document_code: docCode,
      file_url: fileUrl,
      file_name: fileName,
      file_size_in_bytes: fileSize,
    });
  }

  return { valid: true, documents: normalized };
}

function errorResponse(code: "INVALID_INPUT" | "RATE_LIMITED" | "TRY_AGAIN" | "CAPTCHA_REQUIRED", status = 400) {
  return new Response(JSON.stringify({ error: code }), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function captchaResponse(challenge: { question: string; token: string }) {
  return new Response(
    JSON.stringify({
      error: "CAPTCHA_REQUIRED",
      message: "Human verification required to proceed",
      captcha: challenge,
    }),
    {
      status: 403,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    }
  );
}

function successResponse(payload: Record<string, unknown> | string) {
  const body = typeof payload === "string" ? { tracking_number: payload } : payload;
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  const corsRes = handleCors(req);
  if (corsRes) return corsRes;

  if (req.method !== "POST") {
    return errorResponse("INVALID_INPUT", 405);
  }

  const supabase = getServiceRoleClient();
  const rawIp = extractClientIp(req);
  const ipHash = await hashWithPepper(rawIp);

  let body: SubmitRequestBody;
  try {
    body = await req.json();
  } catch (_) {
    return errorResponse("INVALID_INPUT", 400);
  }

  const rawDevice = typeof body.device_id === "string" ? body.device_id : "unknown-device";
  const deviceHash = await hashWithPepper(rawDevice);

  // Fallback phone hash before validation
  const rawPhoneStr = typeof body.phone === "string" ? body.phone : "";
  let phoneHash = await hashWithPepper(rawPhoneStr || "unknown-phone");

  const mode = body.mode === "FULL" ? "FULL" : "QUICK_CALLBACK";
  const actionName = mode === "FULL" ? "SUBMIT_FULL" : "SUBMIT_QUICK";

  // --------------------------------------------------------------------------
  // Check a: Honeypot field must be empty
  // --------------------------------------------------------------------------
  if (body.honeypot !== undefined && body.honeypot !== null && body.honeypot !== "") {
    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "REJECTED",
      reason: "Honeypot field was filled",
    });
    return errorResponse("INVALID_INPUT");
  }

  // --------------------------------------------------------------------------
  // Check b: client_elapsed_ms minimum threshold
  // --------------------------------------------------------------------------
  const elapsedMs = typeof body.client_elapsed_ms === "number" ? body.client_elapsed_ms : 0;
  const minElapsedQuick = parseInt(Deno.env.get("MIN_ELAPSED_MS_QUICK") ?? "3000", 10);
  const minElapsedFull = parseInt(Deno.env.get("MIN_ELAPSED_MS_FULL") ?? "15000", 10);
  const requiredElapsed = mode === "FULL" ? minElapsedFull : minElapsedQuick;

  if (elapsedMs < requiredElapsed) {
    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "REJECTED",
      reason: `Client elapsed time too fast (${elapsedMs}ms < ${requiredElapsed}ms)`,
    });
    return errorResponse("INVALID_INPUT");
  }

  // --------------------------------------------------------------------------
  // Check c: Phone validation & anti-fake pattern check
  // --------------------------------------------------------------------------
  const phoneValidation = validatePhone(body.phone);
  if (!phoneValidation.valid || !phoneValidation.normalized) {
    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "REJECTED",
      reason: phoneValidation.reason ?? "Invalid phone number",
    });
    return errorResponse("INVALID_INPUT");
  }

  const cleanPhone = phoneValidation.normalized;
  phoneHash = await hashWithPepper(cleanPhone);

  // --------------------------------------------------------------------------
  // Check d: Length & format limits on name and note
  // --------------------------------------------------------------------------
  const nameCheck = sanitizeText(body.name, 100);
  if (!nameCheck.valid) {
    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "REJECTED",
      reason: nameCheck.reason,
    });
    return errorResponse("INVALID_INPUT");
  }

  const noteCheck = sanitizeText(body.note, 1000);
  if (!noteCheck.valid) {
    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "REJECTED",
      reason: noteCheck.reason,
    });
    return errorResponse("INVALID_INPUT");
  }

  // --------------------------------------------------------------------------
  // Check e: Duplicate prevention for active callbacks (Run before rate limit!)
  // Exactly 1 active callback request allowed per phone number.
  // Returning the existing request status avoids false rate limit rejections.
  // --------------------------------------------------------------------------
  if (mode === "QUICK_CALLBACK") {
    const { data: openApp } = await supabase
      .from("legal_aid_application")
      .select("tracking_number")
      .eq("application_mode", "QUICK_CALLBACK")
      .eq("applicant_phone_number", cleanPhone)
      .in("callback_status", ["PENDING_CALL", "CALL_ATTEMPTED"])
      .not("status", "in", '("REJECTED","WITHDRAWN","RESOLVED")')
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();

    if (openApp?.tracking_number) {
      const { data: estimate } = await supabase.rpc("get_callback_queue_estimate", {
        p_phone: cleanPhone,
      });

      await logAttempt(supabase, {
        action: actionName,
        phoneHash,
        deviceHash,
        ipHash,
        outcome: "DUPLICATE_ACTIVE_CALLBACK",
        reason: "Active callback request already exists in queue",
      });

      return successResponse({
        tracking_number: openApp.tracking_number,
        is_duplicate: true,
        queue_position: estimate?.queue_position ?? 1,
        total_pending: estimate?.total_pending ?? 1,
        estimated_wait_text: estimate?.estimated_wait_text ?? null,
        is_reliable_estimate: estimate?.is_reliable_estimate ?? false,
      });
    }
  }

  // --------------------------------------------------------------------------
  // Check f: Rate limits & abuse prevention
  // - QUICK_CALLBACK: Max 3 unique numbers from a device identity per 24h before Captcha
  // - FULL: Device-level limit to prevent bot endpoint flooding (no phone limit)
  // --------------------------------------------------------------------------
  const rateLimitResult = await checkRateLimit({
    supabase,
    phoneHash,
    deviceHash,
    ipHash,
    actionPrefix: "SUBMIT",
    mode,
  });

  if (!rateLimitResult.allowed) {
    if (rateLimitResult.requireCaptcha) {
      // Check if captcha solution was provided in the request
      if (body.captcha_token && body.captcha_solution) {
        const captchaCheck = await verifyCaptchaSolution(
          body.captcha_token,
          body.captcha_solution
        );

        if (!captchaCheck.valid) {
          await logAttempt(supabase, {
            action: actionName,
            phoneHash,
            deviceHash,
            ipHash,
            outcome: "REJECTED",
            reason: captchaCheck.reason ?? "Invalid captcha solution",
          });
          const newChallenge = await generateCaptchaChallenge();
          return captchaResponse(newChallenge);
        }
        // Captcha was valid: allowed to proceed past the unique-number gate
      } else {
        await logAttempt(supabase, {
          action: actionName,
          phoneHash,
          deviceHash,
          ipHash,
          outcome: "REJECTED",
          reason: "Captcha required: device exceeded 3 unique numbers",
        });
        const challenge = await generateCaptchaChallenge();
        return captchaResponse(challenge);
      }
    } else {
      await logAttempt(supabase, {
        action: actionName,
        phoneHash,
        deviceHash,
        ipHash,
        outcome: "REJECTED",
        reason: rateLimitResult.reason,
      });
      return errorResponse("RATE_LIMITED", 429);
    }
  }

  // --------------------------------------------------------------------------
  // Check g: Firebase App Check token verification
  // --------------------------------------------------------------------------
  const appCheckResult = await verifyAppCheckToken(body.app_check_token);
  if (!appCheckResult.valid) {
    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "REJECTED",
      reason: appCheckResult.reason ?? "App Check verification failed",
    });
    return errorResponse("INVALID_INPUT");
  }

  // --------------------------------------------------------------------------
  // Caller Identity: resolve user ID if valid JWT is attached
  // --------------------------------------------------------------------------
  let applicantId: string | null = null;
  const authHeader = req.headers.get("Authorization");
  if (authHeader?.startsWith("Bearer ")) {
    const token = authHeader.replace("Bearer ", "").trim();
    try {
      const { data: userData } = await supabase.auth.getUser(token);
      if (userData?.user?.id) {
        applicantId = userData.user.id;
      }
    } catch (_) {
      // Unauthenticated / expired token falls back to anonymous guest
    }
  }

  // --------------------------------------------------------------------------
  // Execution: Call database RPC via service-role client
  // --------------------------------------------------------------------------
  let trackingNumber = "";

  try {
    if (mode === "QUICK_CALLBACK") {
      const { data, error } = await supabase.rpc("create_quick_application", {
        p_phone: cleanPhone,
        p_name: nameCheck.sanitized ?? null,
        p_district_id: body.district_id ?? null,
        p_note: noteCheck.sanitized ?? null,
        p_applicant_id: applicantId,
      });

      if (error || !data || data.length === 0) {
        console.error("create_quick_application RPC error:", error);
        await logAttempt(supabase, {
          action: actionName,
          phoneHash,
          deviceHash,
          ipHash,
          outcome: "REJECTED",
          reason: error?.message ?? "Database insertion failed",
        });
        return errorResponse("TRY_AGAIN", 500);
      }

      const row = data[0];
      trackingNumber = row.tracking_number;
      const isDuplicate = !!row.is_duplicate;

      await logAttempt(supabase, {
        action: actionName,
        phoneHash,
        deviceHash,
        ipHash,
        outcome: isDuplicate ? "DUPLICATE_ACTIVE_CALLBACK" : "SUCCESS",
      });

      return successResponse({
        tracking_number: trackingNumber,
        is_duplicate: isDuplicate,
        queue_position: row.queue_position,
        total_pending: row.total_pending,
        estimated_wait_text: row.estimated_wait_text,
        is_reliable_estimate: row.is_reliable_estimate,
      });
    } else {
      // FULL mode
      const docsCheck = validateDocumentLinks(body.documents);
      if (!docsCheck.valid) {
        await logAttempt(supabase, {
          action: actionName,
          phoneHash,
          deviceHash,
          ipHash,
          outcome: "REJECTED",
          reason: docsCheck.reason,
        });
        return errorResponse("INVALID_INPUT");
      }

      const fullPayload = body.full_payload ?? {};
      fullPayload.applicant_phone_number = cleanPhone;
      if (applicantId) {
        fullPayload.applicant_id = applicantId;
      }

      const { data, error } = await supabase.rpc("submit_legal_aid_application", {
        p_application: fullPayload,
        p_documents: docsCheck.documents,
      });

      if (error || !data) {
        console.error("submit_legal_aid_application RPC error:", error);
        await logAttempt(supabase, {
          action: actionName,
          phoneHash,
          deviceHash,
          ipHash,
          outcome: "REJECTED",
          reason: error?.message ?? "Database insertion failed",
        });
        return errorResponse("TRY_AGAIN", 500);
      }

      trackingNumber = (data as Record<string, unknown>).tracking_number as string;
    }

    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "SUCCESS",
    });

    return successResponse(trackingNumber);
  } catch (err) {
    console.error("Unhandled submit error:", err);
    await logAttempt(supabase, {
      action: actionName,
      phoneHash,
      deviceHash,
      ipHash,
      outcome: "REJECTED",
      reason: "Internal server error",
    });
    return errorResponse("TRY_AGAIN", 500);
  }
});
