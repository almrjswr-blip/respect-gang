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
    console.error("Could not verify account creation permission", profileError);
    return respond({ error: "Could not verify permissions" }, 500);
  }
  if (!callerProfile || !["زعيم", "نائب", "مشرف"].includes(callerProfile.rank) ||
      !callerProfile.discord_access_until || Date.parse(callerProfile.discord_access_until) <= Date.now()) {
    return respond({ error: "Leadership permission required" }, 403);
  }

  let input: {
    username?: string;
    nickname?: string;
    password?: string;
    rank?: string;
    fivem_name?: string;
    discord_name?: string;
  };
  try {
    const body = await request.json();
    if (!body || typeof body !== "object" || Array.isArray(body)) {
      return respond({ error: "Request body must be an object" }, 400);
    }
    input = body;
  } catch {
    return respond({ error: "Invalid JSON request" }, 400);
  }

  if (typeof input.username !== "string" || typeof input.password !== "string") {
    return respond({ error: "Username and password must be strings" }, 400);
  }
  if ((input.nickname != null && typeof input.nickname !== "string") ||
      (input.fivem_name != null && typeof input.fivem_name !== "string") ||
      (input.discord_name != null && typeof input.discord_name !== "string")) {
    return respond({ error: "Member display names must be strings" }, 400);
  }
  const username = input.username.trim().toLowerCase();
  const nickname = input.nickname?.trim() ?? "";
  const password = input.password;
  const fivemName = input.fivem_name?.trim() ?? "";
  const discordName = input.discord_name?.trim() ?? "";
  const allowedRanks = ["زعيم", "نائب", "مشرف", "عضو", "مستجد"];
  if (!/^[a-z0-9._-]{3,30}$/.test(username)) {
    return respond({ error: "Username must be 3-30 characters (a-z, 0-9, dot, underscore or hyphen)" }, 400);
  }
  if (password.length < 8 || password.length > 128) return respond({ error: "Password must contain 8-128 characters" }, 400);
  if (typeof input.rank !== "string" || !allowedRanks.includes(input.rank)) return respond({ error: "Invalid rank" }, 400);
  if (nickname.length > 100 || fivemName.length > 100 || discordName.length > 100) {
    return respond({ error: "Member display names must be at most 100 characters" }, 400);
  }

  const email = `${username}@members.example.com`;
  const { data: created, error: createError } = await serviceClient.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
    user_metadata: { username },
  });
  if (createError || !created.user) {
    console.error("Supabase account creation failed", createError);
    return respond({ error: createError?.message ?? "Could not create account" }, 400);
  }

  const { error: insertError } = await serviceClient.from("profiles").insert({
    id: created.user.id,
    username,
    nickname,
    rank: input.rank,
    fivem_name: fivemName,
    discord_name: discordName,
  });
  if (insertError) {
    const { error: rollbackError } = await serviceClient.auth.admin.deleteUser(created.user.id);
    if (rollbackError) console.error("Could not remove incomplete Auth account", rollbackError);
    console.error("Could not create member profile", insertError);
    return respond({ error: "Could not create member profile" }, 500);
  }

  return respond({ id: created.user.id, username }, 201);
});
