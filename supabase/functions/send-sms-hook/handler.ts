import { corsHeaders, handleCors } from "../_shared/cors.ts";
import { validatePhone } from "../_shared/validation.ts";

export interface SendSmsHookPayload {
  user?: {
    id?: string;
    phone?: string;
  };
  sms?: {
    otp?: string;
  };
}

export interface SmsSendResult {
  ok: boolean;
  provider: string;
}

export interface SmsProvider {
  readonly name: string;
  sendOtp(params: { e164Phone: string; maskedPhone: string; otp: string }): Promise<SmsSendResult>;
}

export interface SendSmsDeps {
  getEnv: (key: string) => string | undefined;
  fetchFn?: typeof fetch;
  nowSeconds?: () => number;
  log?: (message: string) => void;
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function maskIndianPhone(normalized10: string): string {
  if (normalized10.length < 4) return "******";
  return `******${normalized10.slice(-4)}`;
}

function decodeBase64(b64: string): Uint8Array {
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function encodeBase64(bytes: ArrayBuffer): string {
  const view = new Uint8Array(bytes);
  let binary = "";
  for (let i = 0; i < view.length; i++) {
    binary += String.fromCharCode(view[i]);
  }
  return btoa(binary);
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

async function verifyStandardWebhook(
  req: Request,
  rawBody: string,
  secret: string,
  nowSeconds: number,
): Promise<boolean> {
  const msgId = req.headers.get("webhook-id")?.trim();
  const timestampHeader = req.headers.get("webhook-timestamp")?.trim();
  const signatureHeader = req.headers.get("webhook-signature")?.trim();

  if (!msgId || !timestampHeader || !signatureHeader) {
    return false;
  }

  const ts = Number(timestampHeader);
  if (!Number.isFinite(ts) || Math.abs(nowSeconds - ts) > 300) {
    return false;
  }

  const cleanedSecret = secret.replace(/^v1,/, "").replace(/^whsec_/, "").trim();
  if (!cleanedSecret) return false;

  const secretBytes = decodeBase64(cleanedSecret);
  const key = await crypto.subtle.importKey(
    "raw",
    secretBytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const payload = new TextEncoder().encode(`${msgId}.${timestampHeader}.${rawBody}`);
  const expectedSig = encodeBase64(await crypto.subtle.sign("HMAC", key, payload));

  const signatures = signatureHeader.split(/\s+/);
  for (const entry of signatures) {
    const [version, sig] = entry.split(",", 2);
    if (version === "v1" && sig && timingSafeEqual(sig, expectedSig)) {
      return true;
    }
  }
  return false;
}

class SimulatedSmsProvider implements SmsProvider {
  readonly name = "simulated";
  private readonly log: (message: string) => void;

  constructor(log: (message: string) => void) {
    this.log = log;
  }

  async sendOtp(params: { e164Phone: string; maskedPhone: string; otp: string }): Promise<SmsSendResult> {
    this.log(`[send-sms-hook] simulated SMS OTP ${params.otp} for ${params.maskedPhone}`);
    return { ok: true, provider: this.name };
  }
}

class DltSmsProvider implements SmsProvider {
  readonly name = "dlt";
  private readonly apiUrl: string;
  private readonly apiKey: string;
  private readonly senderId: string;
  private readonly templateId: string;
  private readonly fetchFn: typeof fetch;

  constructor(config: {
    apiUrl: string;
    apiKey: string;
    senderId: string;
    templateId: string;
    fetchFn: typeof fetch;
  }) {
    this.apiUrl = config.apiUrl;
    this.apiKey = config.apiKey;
    this.senderId = config.senderId;
    this.templateId = config.templateId;
    this.fetchFn = config.fetchFn;
  }

  async sendOtp(params: { e164Phone: string; maskedPhone: string; otp: string }): Promise<SmsSendResult> {
    const response = await this.fetchFn(this.apiUrl, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${this.apiKey}`,
      },
      body: JSON.stringify({
        to: params.e164Phone,
        sender_id: this.senderId,
        template_id: this.templateId,
        otp: params.otp,
      }),
    });

    if (!response.ok) {
      throw new Error(`DLT provider returned HTTP ${response.status}`);
    }

    return { ok: true, provider: this.name };
  }
}

export function createSmsProvider(deps: SendSmsDeps): SmsProvider {
  const mode = (deps.getEnv("SMS_PROVIDER") ?? "simulated").trim().toLowerCase();
  if (mode === "dlt") {
    const apiUrl = deps.getEnv("DLT_API_URL")?.trim() ?? "";
    const apiKey = deps.getEnv("DLT_API_KEY")?.trim() ?? "";
    const senderId = deps.getEnv("DLT_SENDER_ID")?.trim() ?? "";
    const templateId = deps.getEnv("DLT_TEMPLATE_ID")?.trim() ?? "";
    if (!apiUrl || !apiKey || !senderId || !templateId) {
      throw new Error("DLT SMS provider is selected but required DLT_* env vars are missing");
    }
    return new DltSmsProvider({
      apiUrl,
      apiKey,
      senderId,
      templateId,
      fetchFn: deps.fetchFn ?? fetch,
    });
  }

  return new SimulatedSmsProvider(deps.log ?? ((msg) => console.log(msg)));
}

/**
 * Create the HTTP request handler for the Supabase Send SMS Auth Hook.
 */
export function createSendSmsHandler(deps: SendSmsDeps) {
  return async (req: Request): Promise<Response> => {
    const corsRes = handleCors(req);
    if (corsRes) return corsRes;

    if (req.method !== "POST") {
      return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);
    }

    const hookSecret = deps.getEnv("SEND_SMS_HOOK_SECRET")?.trim();
    if (!hookSecret) {
      return jsonResponse({ error: "HOOK_SECRET_NOT_CONFIGURED" }, 500);
    }

    const rawBody = await req.text();
    const nowSeconds = (deps.nowSeconds ?? (() => Math.floor(Date.now() / 1000)))();
    const validSignature = await verifyStandardWebhook(req, rawBody, hookSecret, nowSeconds);
    if (!validSignature) {
      return jsonResponse({ error: "INVALID_WEBHOOK_SIGNATURE" }, 401);
    }

    let payload: SendSmsHookPayload;
    try {
      payload = JSON.parse(rawBody) as SendSmsHookPayload;
    } catch {
      return jsonResponse({ error: "INVALID_JSON" }, 400);
    }

    const rawPhone = payload.user?.phone;
    const otp = payload.sms?.otp?.trim() ?? "";

    if (typeof rawPhone !== "string" || !rawPhone.startsWith("+91")) {
      return jsonResponse({ error: "INVALID_INDIAN_PHONE" }, 400);
    }

    const phoneValidation = validatePhone(rawPhone);
    if (!phoneValidation.valid || !phoneValidation.normalized) {
      return jsonResponse({ error: "INVALID_INDIAN_PHONE" }, 400);
    }

    if (!/^\d{6}$/.test(otp)) {
      return jsonResponse({ error: "INVALID_OTP" }, 400);
    }

    const e164Phone = `+91${phoneValidation.normalized}`;
    const maskedPhone = maskIndianPhone(phoneValidation.normalized);

    try {
      const provider = createSmsProvider(deps);
      const result = await provider.sendOtp({ e164Phone, maskedPhone, otp });
      return jsonResponse(result, 200);
    } catch (error) {
      const message = error instanceof Error ? error.message : "SMS_DISPATCH_FAILED";
      return jsonResponse({ error: "SMS_DISPATCH_FAILED", message }, 500);
    }
  };
}
