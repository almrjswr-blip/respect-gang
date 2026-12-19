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
    return respond({ error: "Emergency alert service is not configured" }, 500);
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
  const { data: profile, error: profileError } = await serviceClient
    .from("profiles")
    .select("rank, username, nickname, fivem_name, discord_access_until")
    .eq("id", callerData.user.id)
    .maybeSingle();
  if (profileError) {
    console.error("Could not verify emergency alert permission", profileError);
    return respond({ error: "Could not verify permissions" }, 500);
  }
  if (!profile || !["زعيم", "نائب", "مشرف"].includes(profile.rank) ||
      !profile.discord_access_until || Date.parse(profile.discord_access_until) <= Date.now()) {
    return respond({ error: "Leadership permission required" }, 403);
  }

  let input: {
    action?: string;
    message?: string;
    userId?: string;
    pointsDelta?: number;
    minutesDelta?: number;
    strikesDelta?: number;
    reason?: string;
    discordUserId?: string;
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

  if (input.action === "points_adjustment") {
    const pointsDelta = input.pointsDelta;
    const minutesDelta = input.minutesDelta;
    const strikesDelta = input.strikesDelta;
    const reason = typeof input.reason === "string" ? input.reason.trim() : "";
    const discordUserId = typeof input.discordUserId === "string" ? input.discordUserId.trim() : "";
    const warningRoleId =
      strikesDelta === 1 ? "1552728301829759066" :
      strikesDelta === 2 ? "1552728303704604743" :
      strikesDelta === 3 ? "1552728305512353824" : "";
    if (
      typeof input.userId !== "string" ||
      !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(input.userId) ||
      typeof pointsDelta !== "number" ||
      !Number.isFinite(pointsDelta) ||
      typeof minutesDelta !== "number" ||
      !Number.isInteger(minutesDelta) ||
      typeof strikesDelta !== "number" ||
      !Number.isInteger(strikesDelta) ||
      (pointsDelta === 0 && minutesDelta === 0 && strikesDelta === 0) ||
      !reason ||
      reason.length > 500 ||
      (discordUserId !== "" && !/^\d{17,20}$/.test(discordUserId))
    ) {
      return respond({ error: "Invalid points adjustment" }, 400);
    }

    const pointsWebhookUrl = Deno.env.get("POINTS_ADJUSTMENT_WEBHOOK_URL");
    if (!pointsWebhookUrl) {
      console.error("Missing POINTS_ADJUSTMENT_WEBHOOK_URL secret");
      return respond({ error: "Points adjustment webhook is not configured" }, 500);
    }

    const { data: member, error: memberError } = await serviceClient
      .from("profiles")
      .select("username,nickname,fivem_name")
      .eq("id", input.userId)
      .maybeSingle();
    if (memberError) {
      console.error("Could not look up points adjustment member", memberError);
      return respond({ error: "Could not verify the selected member" }, 500);
    }
    if (!member) return respond({ error: "Member not found" }, 404);

    const { error: adjustmentError } = await callerClient.rpc("admin_adjust_member", {
      p_user_id: input.userId,
      p_points_delta: pointsDelta,
      p_minutes_delta: minutesDelta,
      p_strikes_delta: strikesDelta,
      p_reason: reason,
    });
    if (adjustmentError) {
      console.error("Could not save points adjustment", adjustmentError);
      return respond({ error: adjustmentError.message }, 400);
    }

    const amount = (value: number) => `${value > 0 ? "+" : ""}${value}`;
    const memberName = member.nickname.trim() || member.fivem_name.trim() || member.username;
    const memberValue = discordUserId ? `<@${discordUserId}>` : memberName;
    const strikesValue = warningRoleId ? `<@&${warningRoleId}>` : amount(strikesDelta);
    const mentionContent = [
      warningRoleId ? `<@&${warningRoleId}>` : "",
      discordUserId ? `<@${discordUserId}>` : "",
    ].filter(Boolean).join(" ");
    const embeds = [
      {
        title: "📋 تعديل إداري",
        color: 0x5865f2,
        fields: [
          { name: "👤 العضو", value: memberValue.slice(0, 100), inline: false },
          { name: "🛡️ المنفّذ", value: (profile.nickname.trim() || profile.fivem_name.trim() || profile.username).slice(0, 100), inline: false },
          { name: "⭐ النقاط", value: amount(pointsDelta), inline: false },
          { name: "⏱️ الدقائق", value: amount(minutesDelta), inline: false },
          { name: "⚠️ الإنذارات", value: strikesValue, inline: false },
          { name: "📝 السبب", value: reason.slice(0, 1024), inline: false },
        ],
        timestamp: new Date().toISOString(),
        footer: { text: "B4L • سجل التعديلات" },
      },
    ];

    let discordResponse: Response;
    try {
      discordResponse = await fetch(pointsWebhookUrl, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          embeds,
          allowed_mentions: { parse: [] },
        }),
      });
    } catch (error) {
      console.error("Points adjustment Discord webhook request failed", error);
      return respond({
        adjusted: true,
        webhookSent: false,
        warning: "تعذر الوصول إلى Discord.",
      });
    }

    if (!discordResponse.ok) {
      console.error("Points adjustment Discord webhook returned an unsuccessful status", discordResponse.status);
      return respond({
        adjusted: true,
        webhookSent: false,
        warning: `رفض Discord استقبال السجل (HTTP ${discordResponse.status}).`,
      });
    }

    if (mentionContent) {
      let mentionResponse: Response;
      try {
        mentionResponse = await fetch(pointsWebhookUrl, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            content: mentionContent,
            allowed_mentions: {
              parse: [],
              users: discordUserId ? [discordUserId] : [],
              roles: warningRoleId ? [warningRoleId] : [],
            },
          }),
        });
      } catch (error) {
        console.error("Points adjustment Discord mention request failed", error);
        return respond({
          adjusted: true,
          webhookSent: true,
          mentionSent: false,
          warning: "تم نشر السجل، لكن تعذر إرسال المنشن إلى Discord.",
        });
      }

      if (!mentionResponse.ok) {
        console.error("Points adjustment Discord mention returned an unsuccessful status", mentionResponse.status);
        return respond({
          adjusted: true,
          webhookSent: true,
          mentionSent: false,
          warning: `تم نشر السجل، لكن Discord رفض المنشن (HTTP ${mentionResponse.status}).`,
        });
      }
    }

    return respond({ adjusted: true, webhookSent: true, mentionSent: true });
  }

  if (input.action !== undefined && input.action !== "emergency") {
    return respond({ error: "Unsupported action" }, 400);
  }

  const webhookUrl = Deno.env.get("DISCORD_WEBHOOK_URL") ?? Deno.env.get("emergency-alert");
  if (!webhookUrl) {
    console.error("Missing Discord emergency webhook configuration");
    return respond({ error: "Emergency alert service is not configured" }, 500);
  }
  if (typeof input.message !== "string") return respond({ error: "Message must be a string" }, 400);
  const message = input.message.trim();
  if (!message || message.length > 1500) return respond({ error: "Message must be 1-1500 characters" }, 400);

  const { data: alert, error: insertError } = await serviceClient
    .from("emergency_alerts")
    .insert({ author_id: callerData.user.id, body: message })
    .select("id")
    .single();
  if (insertError) {
    console.error("Could not publish emergency alert", insertError);
    return respond({ error: "Could not publish portal alert" }, 500);
  }

  let discordResponse: Response;
  try {
    discordResponse = await fetch(webhookUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        content: `@everyone ${message}`,
        allowed_mentions: { parse: ["everyone"] },
      }),
    });
  } catch (error) {
    console.error("Discord webhook request failed", error);
    return respond({ error: "Alert appeared in the portal, but Discord could not be reached", alertId: alert.id }, 502);
  }

  if (!discordResponse.ok) {
    console.error("Discord webhook returned an unsuccessful status", discordResponse.status);
    return respond({ error: "Alert appeared in the portal, but Discord rejected the webhook", alertId: alert.id }, 502);
  }

  return respond({ alertId: alert.id });
});
