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
  const botToken = Deno.env.get("DISCORD_BOT_TOKEN");
  const guildId = Deno.env.get("DISCORD_GUILD_ID");
  const requiredRoleId = Deno.env.get("DISCORD_REQUIRED_ROLE_ID");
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
    .select("id,discord_user_id")
    .eq("id", callerData.user.id)
    .maybeSingle();
  if (profileError) {
    console.error("Could not verify the member profile", profileError);
    return respond({ error: "Could not verify the member profile" }, 500);
  }
  const { data: authData, error: authError } = await serviceClient.auth.admin.getUserById(callerData.user.id);
  if (authError || !authData.user) {
    console.error("Could not load linked Discord identity", authError);
    return respond({ error: "Could not load the linked Discord identity" }, 500);
  }
  const identity = (authData.user.identities || []).find((item) => item.provider === "discord");
  if (!identity) return respond({ authorized: false, reason: "link_required" });

  const identityData = identity.identity_data || {};
  const rawDiscordId = [identityData.sub, identityData.id, identity.id].find(
    (value) => typeof value === "string" && /^\d{17,20}$/.test(value),
  );
  if (typeof rawDiscordId !== "string") {
    console.error("Linked Discord identity did not contain a valid Discord user ID");
    return respond({ error: "Could not verify the linked Discord identity" }, 500);
  }
  if (!botToken || !guildId || !requiredRoleId) {
    console.error("Missing Discord access verification configuration");
    return respond({ error: "Discord access verification is not configured" }, 500);
  }
  if (!/^\d{17,20}$/.test(guildId) || !/^\d{17,20}$/.test(requiredRoleId)) {
    console.error("Invalid Discord guild or role ID configuration");
    return respond({ error: "Discord access verification is not configured correctly" }, 500);
  }

  let memberResponse: Response;
  try {
    memberResponse = await fetch(
      `https://discord.com/api/v10/guilds/${guildId}/members/${rawDiscordId}`,
      { headers: { Authorization: `Bot ${botToken}` } },
    );
  } catch (error) {
    console.error("Discord membership request failed", error);
    return respond({ error: "Could not contact Discord to verify membership" }, 502);
  }

  if (memberResponse.status === 404) {
    if (callerProfile) {
      const { error } = await serviceClient.from("profiles")
        .update({ discord_access_until: null })
        .eq("id", callerData.user.id);
      if (error) {
        console.error("Could not revoke portal access", error);
        return respond({ error: "Could not update portal access" }, 500);
      }
    }
    return respond({ authorized: false, reason: "guild_membership_required" });
  }
  if (!memberResponse.ok) {
    console.error("Discord membership request returned HTTP", memberResponse.status);
    return respond({ error: "Discord membership verification failed" }, 502);
  }

  let member: { roles?: unknown };
  try {
    member = await memberResponse.json();
  } catch (error) {
    console.error("Discord returned invalid membership data", error);
    return respond({ error: "Discord returned invalid membership data" }, 502);
  }
  const roles: unknown = member && typeof member === "object" ? member.roles : null;
  if (!Array.isArray(roles) || !roles.includes(requiredRoleId)) {
    if (callerProfile) {
      const { error } = await serviceClient.from("profiles")
        .update({ discord_access_until: null })
        .eq("id", callerData.user.id);
      if (error) {
        console.error("Could not revoke portal access", error);
        return respond({ error: "Could not update portal access" }, 500);
      }
    }
    return respond({ authorized: false, reason: "required_role_missing" });
  }

  let warning: string | null = null;
  if (callerProfile && callerProfile.discord_user_id && callerProfile.discord_user_id !== rawDiscordId) {
    return respond({ authorized: false, reason: "discord_account_mismatch" });
  }

  if (!callerProfile) {
    const { data: mappedProfile, error: mappingError } = await serviceClient
      .from("profiles")
      .select("id,avatar_path")
      .eq("discord_user_id", rawDiscordId)
      .maybeSingle();
    if (mappingError) {
      console.error("Could not find mapped member profile", mappingError);
      return respond({ error: "Could not verify the mapped member profile" }, 500);
    }
    if (!mappedProfile) return respond({ authorized: false, reason: "existing_account_required" });

    let newAvatarPath: string | null = null;
    if (mappedProfile.avatar_path) {
      newAvatarPath = `${callerData.user.id}/profile`;
      const { error: copyError } = await serviceClient.storage
        .from("member-avatars")
        .copy(mappedProfile.avatar_path, newAvatarPath);
      if (copyError) {
        console.error("Could not copy the mapped member avatar", copyError);
        return respond({ error: "Could not transfer the member avatar" }, 500);
      }
    }

    const { error: claimError } = await serviceClient.rpc("claim_discord_profile", {
      p_new_auth_user_id: callerData.user.id,
      p_discord_user_id: rawDiscordId,
      p_new_avatar_path: newAvatarPath,
    });
    if (claimError) {
      if (newAvatarPath) {
        const { error: cleanupError } = await serviceClient.storage
          .from("member-avatars")
          .remove([newAvatarPath]);
        if (cleanupError) console.error("Could not clean up an unclaimed member avatar", cleanupError);
      }
      console.error("Could not transfer the mapped member profile", claimError);
      return respond({ error: "Could not link the Discord account to the member profile" }, 500);
    }

    if (mappedProfile.avatar_path) {
      const { error: removeError } = await serviceClient.storage
        .from("member-avatars")
        .remove([mappedProfile.avatar_path]);
      if (removeError) {
        console.error("Could not remove the previous member avatar after transfer", removeError);
        warning = "تم ربط الحساب، لكن تعذر حذف نسخة الصورة القديمة.";
      }
    }
  } else if (!callerProfile.discord_user_id) {
    const { error: mappingError } = await serviceClient.from("profiles")
      .update({ discord_user_id: rawDiscordId })
      .eq("id", callerData.user.id)
      .is("discord_user_id", null);
    if (mappingError) {
      console.error("Could not save the verified Discord account mapping", mappingError);
      return respond({ error: "Could not save the Discord account mapping" }, 500);
    }
  }

  const expiresAt = new Date(Date.now() + 5 * 60 * 1000).toISOString();
  const { error: updateError } = await serviceClient.from("profiles")
    .update({ discord_access_until: expiresAt })
    .eq("id", callerData.user.id);
  if (updateError) {
    console.error("Could not grant temporary portal access", updateError);
    return respond({ error: "Could not update portal access" }, 500);
  }

  return respond({ authorized: true, expiresAt, warning });
});
