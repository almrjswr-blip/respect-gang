# Supabase setup

The portal is a static front end backed by Supabase Auth, Postgres, Realtime, and protected Edge Functions. Do not put a Supabase `service_role` key or Discord webhook URL in any HTML or JavaScript file.

## 1. Create the database

1. Run [`schema.sql`](./schema.sql) in the Supabase SQL Editor.
   For an existing project, also run [`20261219011300_add_member_nickname.sql`](./migrations/20261219011300_add_member_nickname.sql) before using the updated pages or deploying the updated Edge Functions.
   To enable member profile photos on an existing project, also run [`20261219013400_add_member_avatars.sql`](./migrations/20261219013400_add_member_avatars.sql).
   To require a linked Discord account with the configured server role, then run [`20261219014300_add_discord_role_access.sql`](./migrations/20261219014300_add_discord_role_access.sql). Run the avatar migration first.
   To allow passwordless Discord sign-in with administrator-mapped member profiles, then run [`20261219163900_add_discord_member_mapping.sql`](./migrations/20261219163900_add_discord_member_mapping.sql).
2. Create a temporary Auth user in the Supabase Dashboard with:
   - Email: `raf1@members.example.com`
   - A strong password (it is not shared with the member)
3. Bootstrap that account as the first leader in the SQL Editor:

   ```sql
   insert into public.profiles (id, username, rank, discord_user_id)
   select id, 'raf1', 'زعيم', 'YOUR_DISCORD_USER_ID'
   from auth.users
   where email = 'raf1@members.example.com'
   on conflict (id) do update set username = excluded.username, rank = excluded.rank,
       discord_user_id = excluded.discord_user_id;
   ```

Replace `YOUR_DISCORD_USER_ID` with the leader's numeric Discord user ID. The temporary Auth user only seeds the initial portal profile; the leader's first successful Discord login moves that profile to the Discord-authenticated account.

Accounts created from either admin page use the same reserved `example.com` email pattern, with email confirmation already marked complete. These placeholder accounts are not used for member sign-in after the Discord profile is mapped. Leaders can still reset a placeholder password from the account manager; the password is not emailed or shown again.

## 2. Configure Discord sign-in and role checks

1. In Discord Developer Portal, create or select an application and add this OAuth2 redirect URL:

   ```text
   https://rfndcanwborhlpgkwvqf.supabase.co/auth/v1/callback
   ```

2. In Supabase Authentication settings, enable the Discord provider with that application's Client ID and Client Secret. Add the portal's exact HTTPS origin to the allowed redirect URLs; use a local HTTP origin (not `file://`) when testing locally.
3. A leader edits each existing member profile and saves that member's numeric Discord user ID (17–20 digits). To find the ID in Discord, enable Developer Mode and use **Copy User ID**. Members sign in by clicking Discord and approving; they do not enter a portal password. On first successful login, the portal verifies guild membership and role, then transfers the mapped profile and its activity to the Discord-authenticated account. An unmapped Discord account is denied.
4. Add a Discord bot to the guild and enable **Server Members Intent** in the Discord Developer Portal. Keep its Bot Token private; do not paste it into the HTML or this chat.
5. Set the role-check configuration as Edge Function secrets, then deploy `discord-access` and the existing protected functions:

   ```powershell
   supabase secrets set DISCORD_BOT_TOKEN=YOUR_BOT_TOKEN DISCORD_GUILD_ID=1552727342210883624 DISCORD_REQUIRED_ROLE_ID=1552728327402299505
   supabase functions deploy discord-access
   supabase functions deploy create-member
   supabase functions deploy bright-worker
   supabase functions deploy reset-member-password
   ```

   The function checks the linked Discord identity against the configured guild and role, and grants database access for five minutes at a time. The page rechecks periodically; database policies deny access when that authorization expires. The bot must be in the guild and able to retrieve guild members.

## 3. Configure automatic session processing

Enable the `pg_cron` extension for the project, then run [`schedule.sql`](./schedule.sql). This minute-level job starts the five-hour presence checks, closes sessions that exceed their deadlines, and processes configured daily restarts. Restart times use the database timezone shown in the Admin Panel.

## 4. Deploy the protected Edge Functions

Install and link the Supabase CLI to the existing project, then deploy:

```powershell
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase functions deploy create-member
supabase functions deploy bright-worker
supabase functions deploy reset-member-password
supabase functions deploy discord-access
```

Set the Discord webhook only as an Edge Function secret. Set `PORTAL_ORIGIN` to the exact HTTPS origin hosting the page (or your local development origin while testing):

```powershell
supabase secrets set DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...
supabase secrets set POINTS_ADJUSTMENT_WEBHOOK_URL=https://discord.com/api/webhooks/...
supabase secrets set PORTAL_ORIGIN=https://your-portal.example
```

Create each Discord webhook in its intended channel, then store its URL only as an Edge Function secret. `bright-worker` uses `DISCORD_WEBHOOK_URL` (or the existing `emergency-alert` secret as a fallback) for emergency alerts, and `POINTS_ADJUSTMENT_WEBHOOK_URL` for administrative points, time, and strike adjustment logs. Adjustment logs are sent as a structured Discord embed with separate full-width member, administrator, points, minutes, strikes, and reason fields. The admin member selectors and adjustment embed display the member's Arabic nickname, falling back to the FiveM name and then the login username. The points form may include a Discord user ID; the adjustment embed shows that user's mention in the member field, and a positive strike adjustment of 1, 2, or 3 shows the corresponding warning-role mention in the strikes field. A second webhook message sends the actual user/role pings beneath the embed, with only the supplied user and matching warning role allow-listed; this does not assign roles. If the embed or ping delivery fails after an adjustment is saved, the portal reports the partial failure and keeps the database adjustment and audit record.

Member photos use a private `member-avatars` bucket. Authenticated members can view photos, while upload, replacement, and deletion are limited to the caller's own storage folder; each image is limited to 2 MB and JPEG, PNG, or WebP.

The Edge Functions also require the project URL, anon key, and service-role key in their server environment. Supabase supplies these project variables to Edge Functions; if they are absent in the project, configure them as secrets there. Never copy the service-role key, Discord bot token, or Discord webhook URLs into the HTML. The Discord Client Secret is a one-time application credential stored in Supabase Auth; it is not a member password and must not be shared with members.

## 5. Connect and host the page

[`portal-config.js`](../portal-config.js) contains the shared project URL and anon/publishable key used by both [`B4L.HTML`](../B4L.HTML) and [`B4L-Accounts.html`](../B4L-Accounts.html). The anon/publishable key is intended for browser use; SQL Row Level Security and server-side leader checks protect the data. Never use a `service_role`/secret key in the browser.

Serve the page over HTTP or HTTPS and add that origin to Supabase Auth's allowed redirect/site URLs and the `PORTAL_ORIGIN` Edge Function secret. Opening the file directly with `file://` is not a supported deployment mode.

The [account manager](../B4L-Accounts.html) lets leadership create accounts and set a new password. Password reset is performed by a protected Edge Function and recorded in the audit log; passwords are never displayed or stored by the page.

The schema grants members read access to the roster and public announcements, restricts DMs to their participants, and routes all score, rank, strike, settings, and session changes through permission-checked database functions.
