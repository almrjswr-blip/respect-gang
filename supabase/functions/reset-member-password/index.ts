import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": Deno.env.get("PORTAL_ORIGIN") ?? "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function respond(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return respond({ error: "Method not allowed" }, 405);

  const authorization = request.headers.get("Authorization");
  if (!authorization) return respond({ error: "Authentication required" }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    console.error("Missing Supabase environment configuration");
    return respond({ error: "Server is not configured" }, 500);
  }

  const callerClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false },
  });
  const { data: callerData, error: callerError } = await callerClient.auth.getUser();
  if (callerError || !callerData.user) return respond({ error: "Invalid session" }, 401);

  const serviceClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: callerProfile, error: profileError } = await serviceClient
    .from("profiles")
    .select("rank, discord_access_until")
    .eq("id", callerData.user.id)
    .maybeSingle();
  if (profileError) {
    console.error("Could not verify password reset permission", profileError);
    return respond({ error: "Could not verify permissions" }, 500);
  }
  if (!callerProfile || !["زعيم", "نائب", "مشرف"].includes(callerProfile.rank) ||
      !callerProfile.discord_access_until || Date.parse(callerProfile.discord_access_until) <= Date.now()) {
    return respond({ error: "Leadership permission required" }, 403);
  }

  let input: { user_id?: string; password?: string; reason?: string };
  try {
    const body = await request.json();
    if (!body || typeof body !== "object" || Array.isArray(body)) {
      return respond({ error: "Request body must be an object" }, 400);
    }
    input = body;
  } catch {
    return respond({ error: "Invalid JSON request" }, 400);
  }

  if (typeof input.user_id !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(input.user_id)) {
    return respond({ error: "Invalid member account" }, 400);
  }
  if (typeof input.password !== "string" || input.password.length < 8 || input.password.length > 128) {
    return respond({ error: "Password must contain 8-128 characters" }, 400);
  }
  if (typeof input.reason !== "string" || input.reason.trim().length < 3 || input.reason.trim().length > 500) {
    return respond({ error: "A 3-500 character reason is required" }, 400);
  }

  const { data: target, error: targetError } = await serviceClient
    .from("profiles")
    .select("id,username")
    .eq("id", input.user_id)
    .maybeSingle();
  if (targetError) {
    console.error("Could not find password reset target", targetError);
    return respond({ error: "Could not load member account" }, 500);
  }
  if (!target) return respond({ error: "Member account not found" }, 404);

  const { error: updateError } = await serviceClient.auth.admin.updateUserById(target.id, {
    password: input.password,
  });
  if (updateError) {
    console.error("Supabase password update failed", updateError);
    return respond({ error: "Could not update member password" }, 400);
  }

  const { error: auditError } = await serviceClient.from("activity_log").insert({
    user_id: target.id,
    actor_id: callerData.user.id,
    event_type: "admin_password_reset",
    reason: input.reason.trim(),
    details: { username: target.username },
  });
  if (auditError) {
    console.error("Password changed, but audit logging failed", auditError);
    return respond({ error: "Password changed, but its audit record could not be saved. Check the Supabase logs." }, 500);
  }

  return respond({ updated: true, username: target.username });
});
