import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { createResolvePhoneHandler } from "./handler.ts";

Deno.test("resolve-phone-signin syncs auth.users.phone when existing profile has null auth phone", async () => {
  let updatedUserId: string | null = null;
  let updatedPhone: string | null = null;

  const handler = createResolvePhoneHandler({
    findProfileByPhone: async (norm) => (norm === "9876501234" ? { id: "user-123" } : null),
    getAuthUserPhone: async () => null,
    setAuthUserPhone: async (userId, e164Phone) => {
      updatedUserId = userId;
      updatedPhone = e164Phone;
    },
  });

  const req = new Request("http://localhost/resolve-phone-signin", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone: "+91 98765-01234" }),
  });

  const res = await handler(req);
  const json = await res.json();

  assertEquals(res.status, 200);
  assertEquals(json, { ok: true });
  assertEquals(updatedUserId, "user-123");
  assertEquals(updatedPhone, "+919876501234");
});

Deno.test("resolve-phone-signin does not overwrite matching auth.users.phone", async () => {
  let setCalled = false;

  const handler = createResolvePhoneHandler({
    findProfileByPhone: async () => ({ id: "user-123" }),
    getAuthUserPhone: async () => "919876501234",
    setAuthUserPhone: async () => {
      setCalled = true;
    },
  });

  const req = new Request("http://localhost/resolve-phone-signin", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone: "9876501234" }),
  });

  const res = await handler(req);
  assertEquals(res.status, 200);
  assertEquals(setCalled, false);
});

Deno.test("resolve-phone-signin updates stale auth.users.phone when profile phone changed", async () => {
  let updatedPhone: string | null = null;

  const handler = createResolvePhoneHandler({
    findProfileByPhone: async () => ({ id: "user-123" }),
    getAuthUserPhone: async () => "919800000000",
    setAuthUserPhone: async (_userId, e164Phone) => {
      updatedPhone = e164Phone;
    },
  });

  const req = new Request("http://localhost/resolve-phone-signin", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone: "9876501234" }),
  });

  const res = await handler(req);
  assertEquals(res.status, 200);
  assertEquals(updatedPhone, "+919876501234");
});

Deno.test("resolve-phone-signin returns 200 { ok: true } without leaking when no profile matches", async () => {
  const handler = createResolvePhoneHandler({
    findProfileByPhone: async () => null,
    getAuthUserPhone: async () => null,
    setAuthUserPhone: async () => {},
  });

  const req = new Request("http://localhost/resolve-phone-signin", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone: "+919876501234" }),
  });

  const res = await handler(req);
  const json = await res.json();

  assertEquals(res.status, 200);
  assertEquals(json, { ok: true });
});

Deno.test("resolve-phone-signin rejects invalid phone numbers with 400", async () => {
  const handler = createResolvePhoneHandler({
    findProfileByPhone: async () => null,
    getAuthUserPhone: async () => null,
    setAuthUserPhone: async () => {},
  });

  const req = new Request("http://localhost/resolve-phone-signin", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ phone: "5123456789" }),
  });

  const res = await handler(req);
  assertEquals(res.status, 400);
});
