// supabase/functions/resolve-phone-signin/index.ts
// Syncs auth.users.phone for existing Email + Password profiles before Phone + OTP sign-in.

import { getServiceRoleClient } from "../_shared/supabase_client.ts";
import { createResolvePhoneHandler } from "./handler.ts";

Deno.serve(async (req: Request) => {
  const supabase = getServiceRoleClient();

  const handler = createResolvePhoneHandler({
    findProfileByPhone: async (normalized10: string) => {
      const { data, error } = await supabase
        .from("profiles")
        .select("id")
        .eq("phone_number", normalized10)
        .limit(1)
        .maybeSingle();

      if (error) throw error;
      return data ? { id: String(data.id) } : null;
    },
    getAuthUserPhone: async (userId: string) => {
      const { data, error } = await supabase.auth.admin.getUserById(userId);
      if (error) throw error;
      return data.user?.phone ?? null;
    },
    setAuthUserPhone: async (userId: string, e164Phone: string) => {
      const { error } = await supabase.auth.admin.updateUserById(userId, {
        phone: e164Phone,
      });
      if (error) throw error;
    },
  });

  return handler(req);
});
