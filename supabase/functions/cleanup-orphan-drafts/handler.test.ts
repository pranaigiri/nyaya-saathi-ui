import test from "node:test";
import assert from "node:assert/strict";
import { createCleanupHandler, type CleanupSupabaseClient } from "./handler.ts";

function makeEnv(values: Record<string, string | undefined>) {
  return (key: string) => values[key];
}

test("returns 401 when authorization header and cron secret are missing or invalid", async () => {
  let clientCalled = false;
  const handler = createCleanupHandler({
    getEnv: makeEnv({
      CRON_SECRET: "secret-cron-token",
      SUPABASE_SERVICE_ROLE_KEY: "service-role-secret",
    }),
    getClient: () => {
      clientCalled = true;
      throw new Error("Should not create Supabase client when unauthorized");
    },
  });

  const unauthRes = await handler(
    new Request("https://example.com/cleanup-orphan-drafts", {
      method: "POST",
    }),
  );
  assert.equal(unauthRes.status, 401);
  assert.deepEqual(await unauthRes.json(), { error: "UNAUTHORIZED" });

  const wrongSecretRes = await handler(
    new Request("https://example.com/cleanup-orphan-drafts", {
      method: "POST",
      headers: {
        "x-cron-secret": "wrong",
        authorization: "Bearer anon-key",
      },
    }),
  );
  assert.equal(wrongSecretRes.status, 401);
  assert.equal(clientCalled, false);
});

test("returns 405 for non-POST requests and 200 for OPTIONS preflight", async () => {
  const handler = createCleanupHandler({
    getEnv: makeEnv({ CRON_SECRET: "secret-cron-token" }),
    getClient: () => {
      throw new Error("Should not create Supabase client");
    },
  });

  const optionsRes = await handler(
    new Request("https://example.com/cleanup-orphan-drafts", {
      method: "OPTIONS",
    }),
  );
  assert.equal(optionsRes.status, 200);

  const getRes = await handler(
    new Request("https://example.com/cleanup-orphan-drafts", {
      method: "GET",
      headers: { "x-cron-secret": "secret-cron-token" },
    }),
  );
  assert.equal(getRes.status, 405);
  assert.deepEqual(await getRes.json(), { error: "METHOD_NOT_ALLOWED" });
});

test("deletes unlinked draft objects in batches via Storage API when authorized with CRON_SECRET", async () => {
  const rpcCalls: Array<{ fn: string; params: { p_older_than_hours: number; p_limit: number } }> = [];
  const removedBatches: Array<{ bucket: string; paths: string[] }> = [];

  const firstBatch = Array.from(
    { length: 100 },
    (_, i) => `draft-uploads/11111111-1111-1111-1111-111111111111/doc-${i}.jpg`,
  );
  const secondBatch = [
    "draft-uploads/22222222-2222-2222-2222-222222222222/doc-last.pdf",
  ];

  let batchIndex = 0;
  const mockClient: CleanupSupabaseClient = {
    rpc: async (fn, params) => {
      rpcCalls.push({ fn, params });
      const rows = (batchIndex === 0 ? firstBatch : secondBatch).map((name) => ({ name }));
      batchIndex++;
      return { data: rows, error: null };
    },
    storage: {
      from: (bucket) => ({
        remove: async (paths) => {
          removedBatches.push({ bucket, paths });
          return { data: paths.map((name) => ({ name })), error: null };
        },
      }),
    },
  };

  const handler = createCleanupHandler({
    getEnv: makeEnv({ CRON_SECRET: "secret-cron-token" }),
    getClient: () => mockClient,
  });

  const res = await handler(
    new Request("https://example.com/cleanup-orphan-drafts", {
      method: "POST",
      headers: { "x-cron-secret": "secret-cron-token" },
    }),
  );

  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    ok: true,
    bucket: "legal-documents",
    olderThanHours: 48,
    deletedCount: 101,
  });
  assert.equal(rpcCalls.length, 2);
  assert.deepEqual(rpcCalls[0], {
    fn: "get_orphan_draft_document_paths",
    params: { p_older_than_hours: 48, p_limit: 100 },
  });
  assert.equal(removedBatches.length, 2);
  assert.equal(removedBatches[0].bucket, "legal-documents");
  assert.equal(removedBatches[0].paths.length, 100);
  assert.deepEqual(removedBatches[1].paths, secondBatch);
});

test("accepts service-role bearer token and custom older_than_hours", async () => {
  let receivedHours = 0;
  const mockClient: CleanupSupabaseClient = {
    rpc: async (_fn, params) => {
      receivedHours = params.p_older_than_hours;
      return { data: [], error: null };
    },
    storage: {
      from: () => ({
        remove: async () => ({ data: [], error: null }),
      }),
    },
  };

  const handler = createCleanupHandler({
    getEnv: makeEnv({ SUPABASE_SERVICE_ROLE_KEY: "service-role-secret" }),
    getClient: () => mockClient,
  });

  const res = await handler(
    new Request("https://example.com/cleanup-orphan-drafts", {
      method: "POST",
      headers: {
        authorization: "Bearer service-role-secret",
        "content-type": "application/json",
      },
      body: JSON.stringify({ older_than_hours: 72 }),
    }),
  );

  assert.equal(res.status, 200);
  assert.equal(receivedHours, 72);
  assert.deepEqual(await res.json(), {
    ok: true,
    bucket: "legal-documents",
    olderThanHours: 72,
    deletedCount: 0,
  });
});

test("returns 500 when Storage API remove fails", async () => {
  const mockClient: CleanupSupabaseClient = {
    rpc: async () => ({
      data: [{ name: "draft-uploads/11111111-1111-1111-1111-111111111111/a.jpg" }],
      error: null,
    }),
    storage: {
      from: () => ({
        remove: async () => ({
          data: null,
          error: { message: "Storage service unavailable" },
        }),
      }),
    },
  };

  const handler = createCleanupHandler({
    getEnv: makeEnv({ CRON_SECRET: "secret-cron-token" }),
    getClient: () => mockClient,
  });

  const res = await handler(
    new Request("https://example.com/cleanup-orphan-drafts", {
      method: "POST",
      headers: { "x-cron-secret": "secret-cron-token" },
    }),
  );

  assert.equal(res.status, 500);
  assert.deepEqual(await res.json(), {
    error: "STORAGE_REMOVE_FAILED",
    message: "Storage service unavailable",
    deletedCount: 0,
  });
});
