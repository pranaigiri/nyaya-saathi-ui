import { corsHeaders, handleCors } from "../_shared/cors.ts";

const BUCKET_ID = "legal-documents";
const DEFAULT_OLDER_THAN_HOURS = 48;
const BATCH_SIZE = 100;
const MAX_BATCHES_PER_RUN = 10;

export interface CleanupSupabaseClient {
  rpc: (
    fn: string,
    params: { p_older_than_hours: number; p_limit: number },
  ) => PromiseLike<{ data: unknown; error: { message: string } | null }>;
  storage: {
    from: (bucket: string) => {
      remove: (
        paths: string[],
      ) => PromiseLike<{ data: unknown; error: { message: string } | null }>;
    };
  };
}

export interface CleanupDeps {
  getEnv: (key: string) => string | undefined;
  getClient: () => CleanupSupabaseClient;
}

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function isAuthorized(req: Request, getEnv: (key: string) => string | undefined): boolean {
  const cronSecret = getEnv("CRON_SECRET")?.trim();
  const providedCronSecret = req.headers.get("x-cron-secret")?.trim();
  if (cronSecret && providedCronSecret === cronSecret) {
    return true;
  }

  const serviceRoleKey = (
    getEnv("SUPABASE_SERVICE_ROLE_KEY") ??
    getEnv("SERVICE_ROLE_KEY") ??
    ""
  ).trim();
  const authHeader = req.headers.get("authorization") ?? "";
  const token = authHeader.toLowerCase().startsWith("bearer ")
    ? authHeader.slice(7).trim()
    : "";

  return Boolean(serviceRoleKey && token && token === serviceRoleKey);
}

/**
 * Create the HTTP request handler for deleting orphaned draft storage objects.
 */
export function createCleanupHandler(deps: CleanupDeps) {
  return async (req: Request): Promise<Response> => {
    const corsRes = handleCors(req);
    if (corsRes) return corsRes;

    if (req.method !== "POST") {
      return jsonResponse({ error: "METHOD_NOT_ALLOWED" }, 405);
    }

    if (!isAuthorized(req, deps.getEnv)) {
      return jsonResponse({ error: "UNAUTHORIZED" }, 401);
    }

    let olderThanHours = DEFAULT_OLDER_THAN_HOURS;
    try {
      const body = await req.json();
      if (
        body &&
        typeof body.older_than_hours === "number" &&
        Number.isFinite(body.older_than_hours) &&
        body.older_than_hours >= 1
      ) {
        olderThanHours = Math.floor(body.older_than_hours);
      }
    } catch {
      // Empty or non-JSON body uses default 48h threshold.
    }

    const supabase = deps.getClient();
    let totalDeleted = 0;

    for (let batch = 0; batch < MAX_BATCHES_PER_RUN; batch++) {
      const { data, error: rpcError } = await supabase.rpc(
        "get_orphan_draft_document_paths",
        {
          p_older_than_hours: olderThanHours,
          p_limit: BATCH_SIZE,
        },
      );

      if (rpcError) {
        return jsonResponse(
          {
            error: "RPC_FAILED",
            message: rpcError.message,
            deletedCount: totalDeleted,
          },
          500,
        );
      }

      const paths = Array.isArray(data)
        ? data
            .map((row: { name?: unknown }) =>
              typeof row?.name === "string" ? row.name : null
            )
            .filter((name: string | null): name is string => Boolean(name))
        : [];

      if (paths.length === 0) {
        break;
      }

      const { data: removed, error: removeError } = await supabase.storage
        .from(BUCKET_ID)
        .remove(paths);

      if (removeError) {
        return jsonResponse(
          {
            error: "STORAGE_REMOVE_FAILED",
            message: removeError.message,
            deletedCount: totalDeleted,
          },
          500,
        );
      }

      const removedCount = Array.isArray(removed) ? removed.length : paths.length;
      totalDeleted += removedCount;

      if (paths.length < BATCH_SIZE) {
        break;
      }
    }

    return jsonResponse({
      ok: true,
      bucket: BUCKET_ID,
      olderThanHours,
      deletedCount: totalDeleted,
    });
  };
}
