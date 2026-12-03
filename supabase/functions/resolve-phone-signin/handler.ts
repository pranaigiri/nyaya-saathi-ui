import { corsHeaders, handleCors } from "../_shared/cors.ts";
import { validatePhone } from "../_shared/validation.ts";

export interface ResolvePhoneDeps {
  findProfileByPhone: (normalized10: string) => Promise<{ id: string } | null>;
  getAuthUserPhone: (userId: string) => Promise<string | null>;
  setAuthUserPhone: (userId: string, e164Phone: string) => Promise<void>;
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

export function createResolvePhoneHandler(deps: ResolvePhoneDeps) {
  return async (req: Request): Promise<Response> => {
    const corsRes = handleCors(req);
    if (corsRes) return corsRes;

    if (req.method !== "POST") {
      return jsonResponse({ error: "INVALID_INPUT", message: "Method not allowed" }, 405);
    }

    let body: { phone?: unknown };
    try {
      body = await req.json();
    } catch (_) {
      return jsonResponse({ error: "INVALID_INPUT", message: "Invalid JSON body" }, 400);
    }

    const phoneCheck = validatePhone(body.phone);
    if (!phoneCheck.valid || !phoneCheck.normalized) {
      return jsonResponse(
        {
          error: "INVALID_INPUT",
          message: phoneCheck.reason ?? "Valid 10-digit Indian mobile number is required",
        },
        400,
      );
    }

    const normalized10 = phoneCheck.normalized;
    const e164Phone = `+91${normalized10}`;
    const e164WithoutPlus = `91${normalized10}`;

    try {
      const profile = await deps.findProfileByPhone(normalized10);
      if (profile?.id) {
        const existingPhone = (await deps.getAuthUserPhone(profile.id))?.trim() ?? "";
        const existingDigits = existingPhone.replace(/\D/g, "");
        if (existingDigits !== e164WithoutPlus) {
          await deps.setAuthUserPhone(profile.id, e164Phone);
        }
      }
      // Always return 200 { ok: true } to prevent account enumeration.
      return jsonResponse({ ok: true }, 200);
    } catch (err) {
      console.error("resolve-phone-signin error:", err);
      return jsonResponse({ error: "TRY_AGAIN" }, 500);
    }
  };
}
