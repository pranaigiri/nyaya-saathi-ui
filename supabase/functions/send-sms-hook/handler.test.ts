import test from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { createSendSmsHandler } from "./handler.ts";

const RAW_SECRET = Buffer.from("FUxfm+AD7trnxPKZ7FZUzc7Ps2BZSadGXKdkp+uZW+w=").toString("base64");
const HOOK_SECRET = `v1,whsec_${RAW_SECRET}`;

function makeEnv(values: Record<string, string | undefined>) {
  return (key: string) => values[key];
}

function signWebhook(body: string, timestamp = 1700000000, msgId = "msg_123") {
  const toSign = `${msgId}.${timestamp}.${body}`;
  const sig = createHmac("sha256", Buffer.from(RAW_SECRET, "base64"))
    .update(toSign)
    .digest("base64");
  return {
    "webhook-id": msgId,
    "webhook-timestamp": String(timestamp),
    "webhook-signature": `v1,${sig}`,
    "content-type": "application/json",
  };
}

test("returns 401 when webhook signature is missing or invalid", async () => {
  const handler = createSendSmsHandler({
    getEnv: makeEnv({ SEND_SMS_HOOK_SECRET: HOOK_SECRET }),
    nowSeconds: () => 1700000000,
  });

  const body = JSON.stringify({
    user: { id: "u1", phone: "+919876501234" },
    sms: { otp: "654321" },
  });

  const missingSigRes = await handler(
    new Request("https://example.com/send-sms-hook", {
      method: "POST",
      body,
    }),
  );
  assert.equal(missingSigRes.status, 401);

  const badSigRes = await handler(
    new Request("https://example.com/send-sms-hook", {
      method: "POST",
      headers: {
        "webhook-id": "msg_123",
        "webhook-timestamp": "1700000000",
        "webhook-signature": "v1,invalid",
      },
      body,
    }),
  );
  assert.equal(badSigRes.status, 401);
});

test("returns 400 for non-Indian phone or invalid OTP payload", async () => {
  const handler = createSendSmsHandler({
    getEnv: makeEnv({ SEND_SMS_HOOK_SECRET: HOOK_SECRET }),
    nowSeconds: () => 1700000000,
  });

  const badPhoneBody = JSON.stringify({
    user: { id: "u1", phone: "+14155551234" },
    sms: { otp: "654321" },
  });
  const badPhoneRes = await handler(
    new Request("https://example.com/send-sms-hook", {
      method: "POST",
      headers: signWebhook(badPhoneBody),
      body: badPhoneBody,
    }),
  );
  assert.equal(badPhoneRes.status, 400);

  const badOtpBody = JSON.stringify({
    user: { id: "u1", phone: "+919876501234" },
    sms: { otp: "123" },
  });
  const badOtpRes = await handler(
    new Request("https://example.com/send-sms-hook", {
      method: "POST",
      headers: signWebhook(badOtpBody),
      body: badOtpBody,
    }),
  );
  assert.equal(badOtpRes.status, 400);
});

test("delivers OTP via simulated provider by default when SMS_PROVIDER is unset", async () => {
  const logs: string[] = [];
  const handler = createSendSmsHandler({
    getEnv: makeEnv({ SEND_SMS_HOOK_SECRET: HOOK_SECRET }),
    nowSeconds: () => 1700000000,
    log: (msg) => logs.push(msg),
  });

  const body = JSON.stringify({
    user: { id: "u1", phone: "+919876501234" },
    sms: { otp: "654321" },
  });
  const res = await handler(
    new Request("https://example.com/send-sms-hook", {
      method: "POST",
      headers: signWebhook(body),
      body,
    }),
  );

  assert.equal(res.status, 200);
  const json = await res.json();
  assert.equal(json.ok, true);
  assert.equal(json.provider, "simulated");
  assert.ok(logs.some((l) => l.includes("******1234") && l.includes("654321")));
  assert.ok(!logs.some((l) => l.includes("9876501234")));
});

test("dispatches via configured DLT provider adapter when SMS_PROVIDER=dlt", async () => {
  const fetchCalls: Array<{ url: string; init?: RequestInit }> = [];
  const handler = createSendSmsHandler({
    getEnv: makeEnv({
      SEND_SMS_HOOK_SECRET: HOOK_SECRET,
      SMS_PROVIDER: "dlt",
      DLT_API_URL: "https://sms.example.in/v1/send",
      DLT_API_KEY: "dlt-secret-key",
      DLT_SENDER_ID: "NYAYAS",
      DLT_TEMPLATE_ID: "tmpl_otp_1",
    }),
    nowSeconds: () => 1700000000,
    fetchFn: async (url, init) => {
      fetchCalls.push({ url: String(url), init });
      return new Response(JSON.stringify({ message_id: "dlt_1" }), { status: 200 });
    },
  });

  const body = JSON.stringify({
    user: { id: "u1", phone: "+919876501234" },
    sms: { otp: "654321" },
  });
  const res = await handler(
    new Request("https://example.com/send-sms-hook", {
      method: "POST",
      headers: signWebhook(body),
      body,
    }),
  );

  assert.equal(res.status, 200);
  const json = await res.json();
  assert.equal(json.ok, true);
  assert.equal(json.provider, "dlt");
  assert.equal(fetchCalls.length, 1);
  assert.equal(fetchCalls[0].url, "https://sms.example.in/v1/send");
});
