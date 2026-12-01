// supabase/functions/validate-signup/index.ts

import { handleCors, corsHeaders } from "../_shared/cors.ts";
import { getServiceRoleClient } from "../_shared/supabase_client.ts";
import { validatePhone } from "../_shared/validation.ts";
import { hashWithPepper } from "../_shared/hash.ts";
import { extractClientIp, logAttempt } from "../_shared/rate_limit.ts";

function jsonResponse(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
}

Deno.serve(async (req: Request) => {
  const corsResponse = handleCors(req);
  if (corsResponse) return corsResponse;

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  try {
    const body = await req.json().catch(() => ({}));
    const rawPhone = typeof body.phone_number === "string" ? body.phone_number.trim() : "";
    const rawEmail = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";

    if (!rawPhone) {
      return jsonResponse({ eligible: true });
    }

    const phoneResult = validatePhone(rawPhone);
    if (!phoneResult.valid || !phoneResult.normalized) {
      return jsonResponse(
        {
          eligible: false,
          code: "INVALID_PHONE",
          message: phoneResult.reason ?? "Invalid phone number",
        },
        400
      );
    }

    const normalizedPhone = phoneResult.normalized;
    const supabase = getServiceRoleClient();

    const clientIp = extractClientIp(req);
    const deviceId = req.headers.get("x-device-id") ?? "unknown-device";
    const [ipHash, deviceHash, phoneHash] = await Promise.all([
      hashWithPepper(clientIp),
      hashWithPepper(deviceId),
      hashWithPepper(normalizedPhone),
    ]);

    // Anti-enumeration rate limiting (15-minute sliding window)
    const fifteenMinutesAgo = new Date(Date.now() - 15 * 60 * 1000).toISOString();
    const limitIp = parseInt(Deno.env.get("RATE_LIMIT_SIGNUP_CHECK_IP_15M") ?? "15", 10);
    const limitDevice = parseInt(Deno.env.get("RATE_LIMIT_SIGNUP_CHECK_DEVICE_15M") ?? "10", 10);

    const [{ count: ipCount }, { count: deviceCount }] = await Promise.all([
      supabase
        .from("submission_attempt_log")
        .select("*", { count: "exact", head: true })
        .eq("action", "SIGNUP_CHECK")
        .eq("ip_hash", ipHash)
        .gte("created_at", fifteenMinutesAgo),
      supabase
        .from("submission_attempt_log")
        .select("*", { count: "exact", head: true })
        .eq("action", "SIGNUP_CHECK")
        .eq("device_hash", deviceHash)
        .gte("created_at", fifteenMinutesAgo),
    ]);

    if ((ipCount ?? 0) >= limitIp || (deviceCount ?? 0) >= limitDevice) {
      await logAttempt(supabase, {
        action: "SIGNUP_CHECK",
        phoneHash,
        deviceHash,
        ipHash,
        outcome: "REJECTED",
        reason: "Signup validation rate limit exceeded",
      });

      return jsonResponse(
        {
          eligible: false,
          code: "RATE_LIMITED",
          message: "Too many attempts. Please wait a moment and try again.",
        },
        429
      );
    }

    // Check normalized phone (and email if provided) using service_role without exposing profile rows.
    const { data: phoneMatch, error: phoneError } = await supabase
      .from("profiles")
      .select("id")
      .eq("phone_number", normalizedPhone)
      .limit(1)
      .maybeSingle();

    if (phoneError) {
      return jsonResponse(
        { eligible: false, code: "VALIDATION_UNAVAILABLE" },
        500
      );
    }

    let hasConflict = phoneMatch !== null;

    if (!hasConflict && rawEmail.length > 0) {
      const { data: emailMatch, error: emailError } = await supabase
        .from("profiles")
        .select("id")
        .ilike("email", rawEmail)
        .limit(1)
        .maybeSingle();

      if (emailError) {
        return jsonResponse(
          { eligible: false, code: "VALIDATION_UNAVAILABLE" },
          500
        );
      }

      hasConflict = emailMatch !== null;
    }

    await logAttempt(supabase, {
      action: "SIGNUP_CHECK",
      phoneHash,
      deviceHash,
      ipHash,
      outcome: hasConflict ? "DUPLICATE_SUPPRESSED" : "SUCCESS",
      reason: hasConflict ? "Registration conflict detected" : undefined,
    });

    if (hasConflict) {
      // Generic response prevents enumerating which field or user exists.
      return jsonResponse({
        eligible: false,
        code: "REGISTRATION_CONFLICT",
      });
    }

    return jsonResponse({ eligible: true });
  } catch (_err) {
    return jsonResponse(
      { eligible: false, code: "VALIDATION_UNAVAILABLE" },
      500
    );
  }
});
