// supabase/functions/send-sms-hook/index.ts
// Supabase Auth "Send SMS" Hook with pluggable Indian SMS provider (simulated by default).

import { createSendSmsHandler } from "./handler.ts";

Deno.serve(
  createSendSmsHandler({
    getEnv: (key: string) => Deno.env.get(key),
    fetchFn: fetch,
  }),
);
