// supabase/functions/cleanup-orphan-drafts/index.ts
// Deletes unlinked draft-uploads/ objects older than 48 hours via the Supabase Storage API.

import { getServiceRoleClient } from "../_shared/supabase_client.ts";
import { createCleanupHandler } from "./handler.ts";

Deno.serve(
  createCleanupHandler({
    getEnv: (key: string) => Deno.env.get(key),
    getClient: getServiceRoleClient,
  }),
);
