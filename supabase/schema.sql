-- Run in the Supabase SQL Editor. Bootstrap the first leader after creating
-- that user in Authentication: see the final query in the setup instructions.

create table if not exists public.profiles (
    id uuid primary key references auth.users(id) on delete cascade,
    username text not null unique,
    nickname text not null default '',
    avatar_path text,
    discord_access_until timestamptz,
    discord_user_id text,
    rank text not null default 'مستجد'
        check (rank in ('زعيم', 'نائب', 'مشرف', 'عضو', 'مستجد')),
    fivem_name text not null default '',
    discord_name text not null default '',
    points numeric(20, 12) not null default 0 check (points >= 0),
    total_minutes bigint not null default 0 check (total_minutes >= 0),
    strikes smallint not null default 0 check (strikes between 0 and 3),
    created_at timestamptz not null default now()
);

alter table public.profiles
    add column if not exists nickname text not null default '';
alter table public.profiles
    add column if not exists avatar_path text;
alter table public.profiles
    add column if not exists discord_access_until timestamptz;
alter table public.profiles
    add column if not exists discord_user_id text;
create unique index if not exists profiles_discord_user_id_key
    on public.profiles (discord_user_id) where discord_user_id is not null;

create table if not exists public.portal_settings (
    singleton boolean primary key default true check (singleton),
    rules text[] not null default array[
        'احترام جميع أعضاء العصابة والالتزام بتوجيهات القيادة.',
        'الالتزام بقواعد لعب الأدوار (RP) وقوانين سيرفر Respect RP.',
        'يُمنع استغلال الثغرات أو استخدام معلومات من خارج سياق الشخصية.',
        'يجب تسجيل الخروج عند مغادرة السيرفر لتسجيل الوقت والنقاط بشكل صحيح.',
        'تُراجع المخالفات من القيادة وتُطبق العقوبات بحسب شدتها.'
    ],
    restart_times text[] not null default '{}',
    updated_at timestamptz not null default now()
);

insert into public.portal_settings (singleton) values (true)
on conflict (singleton) do nothing;

create table if not exists public.sessions (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references public.profiles(id) on delete cascade,
    mode text not null check (mode in ('normal', 'scenario')),
    expected_hours smallint check (expected_hours between 1 and 3),
    started_at timestamptz not null default now(),
    deadline timestamptz not null,
    ended_at timestamptz,
    status text not null default 'active'
        check (status in ('active', 'checked_out', 'forgot_logout', 'afk_timeout', 'restart')),
    elapsed_minutes integer not null default 0,
    points_awarded numeric(20, 12) not null default 0,
    scenario_note text not null default '',
    afk_challenge_at timestamptz,
    afk_deadline timestamptz,
    afk_verified_at timestamptz,
    check ((mode = 'normal' and expected_hours is not null) or (mode = 'scenario' and expected_hours is null))
);

create unique index if not exists one_active_session_per_member
    on public.sessions (user_id) where ended_at is null;
create index if not exists sessions_started_at_idx on public.sessions (started_at desc);
create index if not exists sessions_deadline_idx on public.sessions (deadline) where ended_at is null;

create table if not exists public.announcements (
    id uuid primary key default gen_random_uuid(),
    author_id uuid not null references public.profiles(id),
    body text not null check (length(body) between 1 and 4000),
    created_at timestamptz not null default now()
);

create table if not exists public.messages (
    id uuid primary key default gen_random_uuid(),
    sender_id uuid not null references public.profiles(id),
    recipient_id uuid references public.profiles(id),
    body text not null check (length(body) between 1 and 4000),
    created_at timestamptz not null default now()
);

create index if not exists messages_created_at_idx on public.messages (created_at desc);

create table if not exists public.activity_log (
    id bigint generated always as identity primary key,
    user_id uuid not null references public.profiles(id),
    actor_id uuid references public.profiles(id),
    event_type text not null,
    reason text not null default '',
    details jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

create index if not exists activity_log_user_created_idx on public.activity_log (user_id, created_at desc);

create table if not exists public.emergency_alerts (
    id uuid primary key default gen_random_uuid(),
    author_id uuid not null references public.profiles(id),
    body text not null check (length(body) between 1 and 1500),
    created_at timestamptz not null default now()
);

create table if not exists public.processed_restarts (
    restart_date date not null,
    restart_time text not null,
    processed_at timestamptz not null default now(),
    primary key (restart_date, restart_time)
);

create or replace function public.has_portal_access()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select exists (
        select 1 from public.profiles
        where id = auth.uid() and discord_access_until > now()
    );
$$;

create or replace function public.is_gang_leader()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select exists (
        select 1 from public.profiles
        where id = auth.uid()
          and discord_access_until > now()
          and rank in ('زعيم', 'نائب', 'مشرف')
    );
$$;

create or replace function public.update_my_avatar(p_avatar_path text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_user_id uuid := auth.uid();
begin
    if v_user_id is null then raise exception 'authentication required'; end if;
    if not public.has_portal_access() then raise exception 'Discord role verification required'; end if;
    if p_avatar_path is not null and p_avatar_path <> (v_user_id::text || '/profile') then
        raise exception 'invalid avatar path';
    end if;

    update public.profiles set avatar_path = p_avatar_path where id = v_user_id;
    if not found then raise exception 'member profile not found'; end if;
end;
$$;

create or replace view public.member_presence as
select p.id,
       exists (
           select 1 from public.sessions s
           where s.user_id = p.id and s.ended_at is null
       ) as is_online
from public.profiles p
where public.has_portal_access();

alter table public.profiles enable row level security;
alter table public.portal_settings enable row level security;
alter table public.sessions enable row level security;
alter table public.announcements enable row level security;
alter table public.messages enable row level security;
alter table public.activity_log enable row level security;
alter table public.emergency_alerts enable row level security;

drop policy if exists profiles_read_members on public.profiles;
create policy profiles_read_members on public.profiles for select to authenticated using (public.has_portal_access());
drop policy if exists settings_read_members on public.portal_settings;
create policy settings_read_members on public.portal_settings for select to authenticated using (public.has_portal_access());
drop policy if exists sessions_read_own_or_leadership on public.sessions;
create policy sessions_read_own_or_leadership on public.sessions for select to authenticated
    using (public.has_portal_access() and (user_id = auth.uid() or public.is_gang_leader()));
drop policy if exists announcements_read_members on public.announcements;
create policy announcements_read_members on public.announcements for select to authenticated using (public.has_portal_access());
drop policy if exists messages_read_participants on public.messages;
create policy messages_read_participants on public.messages for select to authenticated
    using (public.has_portal_access() and (sender_id = auth.uid() or recipient_id = auth.uid() or recipient_id is null));
drop policy if exists activity_read_own_or_leadership on public.activity_log;
create policy activity_read_own_or_leadership on public.activity_log for select to authenticated
    using (public.has_portal_access() and (user_id = auth.uid() or public.is_gang_leader()));
drop policy if exists emergency_read_members on public.emergency_alerts;
create policy emergency_read_members on public.emergency_alerts for select to authenticated using (public.has_portal_access());

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('member-avatars', 'member-avatars', false, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists member_avatars_read_members on storage.objects;
create policy member_avatars_read_members on storage.objects for select to authenticated
    using (bucket_id = 'member-avatars' and public.has_portal_access());
drop policy if exists member_avatars_insert_own on storage.objects;
create policy member_avatars_insert_own on storage.objects for insert to authenticated
    with check (bucket_id = 'member-avatars' and public.has_portal_access() and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists member_avatars_update_own on storage.objects;
create policy member_avatars_update_own on storage.objects for update to authenticated
    using (bucket_id = 'member-avatars' and public.has_portal_access() and (storage.foldername(name))[1] = auth.uid()::text)
    with check (bucket_id = 'member-avatars' and public.has_portal_access() and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists member_avatars_delete_own on storage.objects;
create policy member_avatars_delete_own on storage.objects for delete to authenticated
    using (bucket_id = 'member-avatars' and public.has_portal_access() and (storage.foldername(name))[1] = auth.uid()::text);

revoke all on public.profiles, public.portal_settings, public.sessions, public.announcements,
    public.messages, public.activity_log, public.emergency_alerts, public.processed_restarts
    from anon, authenticated;
grant select on public.profiles, public.portal_settings, public.sessions, public.announcements,
    public.messages, public.activity_log, public.emergency_alerts, public.member_presence
    to authenticated;
revoke all on public.member_presence from anon, authenticated;
grant select on public.member_presence to authenticated;

create or replace function public.check_in(p_mode text, p_expected_hours smallint default null)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_id uuid;
    v_duration interval;
begin
    if auth.uid() is null then raise exception 'authentication required'; end if;
    if not public.has_portal_access() then raise exception 'Discord role verification required'; end if;
    if p_mode = 'normal' and p_expected_hours between 1 and 3 then
        v_duration := make_interval(hours => p_expected_hours + 1);
    elsif p_mode = 'scenario' and p_expected_hours is null then
        v_duration := interval '6 hours';
    else
        raise exception 'invalid session mode or duration';
    end if;

    insert into public.sessions (user_id, mode, expected_hours, deadline)
    values (auth.uid(), p_mode, p_expected_hours, now() + v_duration)
    returning id into v_id;

    insert into public.activity_log (user_id, actor_id, event_type, details)
    values (auth.uid(), auth.uid(), 'check_in', jsonb_build_object('mode', p_mode, 'expected_hours', p_expected_hours));
    return v_id;
end;
$$;

create or replace function public.finish_session(
    p_session_id uuid,
    p_reason text,
    p_scenario_note text default '',
    p_closed_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_session public.sessions%rowtype;
    v_actual_now timestamptz := now();
    v_now timestamptz;
    v_minutes integer;
    v_points numeric(20, 12);
    v_status text;
begin
    select * into v_session
    from public.sessions
    where id = p_session_id and ended_at is null
    for update;
    if not found then raise exception 'no active session'; end if;

    v_status := p_reason;
    v_now := coalesce(p_closed_at, v_actual_now);
    if v_status = 'manual' and v_session.afk_deadline is not null and v_session.afk_deadline <= v_actual_now then
        v_status := 'afk_timeout';
        v_now := v_session.afk_deadline;
    elsif v_status = 'manual' and v_session.deadline <= v_actual_now then
        v_status := 'forgot_logout';
        v_now := v_session.deadline;
    elsif v_status = 'restart' and v_session.deadline <= v_actual_now then
        v_status := 'forgot_logout';
        v_now := v_session.deadline;
    end if;
    if v_status not in ('manual', 'restart', 'forgot_logout', 'afk_timeout') then
        raise exception 'invalid close reason';
    end if;
    if v_status = 'manual' and v_session.mode = 'scenario' and length(trim(coalesce(p_scenario_note, ''))) = 0 then
        raise exception 'scenario details and leader name are required';
    end if;

    v_minutes := greatest(0, floor(extract(epoch from (v_now - v_session.started_at)) / 60)::integer);
    v_points := 0;
    if v_status in ('manual', 'restart') then
        v_points := v_minutes::numeric / 60;
        if v_status = 'manual' and v_session.mode = 'scenario' then v_points := v_points + 5; end if;
    end if;
    v_status := case v_status
        when 'manual' then 'checked_out'
        when 'forgot_logout' then 'forgot_logout'
        when 'afk_timeout' then 'afk_timeout'
        else 'restart'
    end;

    update public.sessions
    set ended_at = v_now, status = v_status, elapsed_minutes = v_minutes,
        points_awarded = v_points,
        scenario_note = case when v_session.mode = 'scenario' then coalesce(p_scenario_note, '') else '' end
    where id = v_session.id;

    update public.profiles
    set total_minutes = total_minutes + v_minutes, points = points + v_points
    where id = v_session.user_id;

    insert into public.activity_log (user_id, actor_id, event_type, reason, details)
    values (
        v_session.user_id, auth.uid(), 'check_out', v_status,
        jsonb_build_object('session_id', v_session.id, 'minutes', v_minutes, 'points', v_points,
                           'scenario_note', coalesce(p_scenario_note, ''))
    );
    return jsonb_build_object('status', v_status, 'minutes', v_minutes, 'points', v_points);
end;
$$;

create or replace function public.check_out(p_scenario_note text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_session_id uuid;
begin
    if not public.has_portal_access() then raise exception 'Discord role verification required'; end if;
    select id into v_session_id from public.sessions
    where user_id = auth.uid() and ended_at is null for update;
    if not found then raise exception 'no active session'; end if;
    return public.finish_session(v_session_id, 'manual', p_scenario_note);
end;
$$;

create or replace function public.confirm_afk(p_phrase text)
returns timestamptz
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_session public.sessions%rowtype;
begin
    if not public.has_portal_access() then raise exception 'Discord role verification required'; end if;
    select * into v_session from public.sessions
    where user_id = auth.uid() and ended_at is null for update;
    if not found or v_session.afk_deadline is null then raise exception 'no active presence check'; end if;
    if v_session.afk_deadline <= now() then raise exception 'presence check has expired'; end if;
    if coalesce(p_phrase, '') <> 'انا لسه موجود' then raise exception 'incorrect confirmation phrase'; end if;
    update public.sessions set afk_verified_at = now(), afk_deadline = null where id = v_session.id;
    insert into public.activity_log (user_id, actor_id, event_type, details)
    values (auth.uid(), auth.uid(), 'afk_confirmed', jsonb_build_object('session_id', v_session.id));
    return now();
end;
$$;

create or replace function public.send_message(p_recipient_id uuid, p_body text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_id uuid;
begin
    if not public.has_portal_access() then raise exception 'Discord role verification required'; end if;
    if auth.uid() is null or length(trim(p_body)) not between 1 and 4000 then raise exception 'invalid message'; end if;
    if p_recipient_id = auth.uid() then raise exception 'cannot message yourself'; end if;
    insert into public.messages (sender_id, recipient_id, body)
    values (auth.uid(), p_recipient_id, trim(p_body))
    returning id into v_id;
    return v_id;
end;
$$;

create or replace function public.admin_post_announcement(p_body text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_id uuid;
begin
    if not public.is_gang_leader() then raise exception 'leadership permission required'; end if;
    if length(trim(p_body)) not between 1 and 4000 then raise exception 'invalid announcement'; end if;
    insert into public.announcements (author_id, body) values (auth.uid(), trim(p_body)) returning id into v_id;
    return v_id;
end;
$$;

create or replace function public.admin_adjust_member(
    p_user_id uuid,
    p_points_delta numeric,
    p_minutes_delta integer,
    p_strikes_delta integer,
    p_reason text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_points numeric(20, 12); v_minutes bigint; v_strikes smallint;
begin
    if not public.is_gang_leader() then raise exception 'leadership permission required'; end if;
    if length(trim(p_reason)) = 0 then raise exception 'a reason is required'; end if;
    update public.profiles
    set points = greatest(0, points + coalesce(p_points_delta, 0)),
        total_minutes = greatest(0, total_minutes + coalesce(p_minutes_delta, 0)),
        strikes = least(3, greatest(0, strikes + coalesce(p_strikes_delta, 0)))
    where id = p_user_id
    returning points, total_minutes, strikes into v_points, v_minutes, v_strikes;
    if not found then raise exception 'member not found'; end if;
    insert into public.activity_log (user_id, actor_id, event_type, reason, details)
    values (p_user_id, auth.uid(), 'admin_adjustment', trim(p_reason),
            jsonb_build_object('points', p_points_delta, 'minutes', p_minutes_delta, 'strikes', p_strikes_delta,
                               'result_points', v_points, 'result_minutes', v_minutes, 'result_strikes', v_strikes));
end;
$$;

drop function if exists public.admin_update_member(uuid, text, text, text);
drop function if exists public.admin_update_member(uuid, text, text, text, text);
create or replace function public.admin_update_member(
    p_user_id uuid,
    p_rank text,
    p_nickname text,
    p_fivem_name text,
    p_discord_name text,
    p_discord_user_id text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if not public.is_gang_leader() then raise exception 'leadership permission required'; end if;
    if p_rank not in ('زعيم', 'نائب', 'مشرف', 'عضو', 'مستجد') then raise exception 'invalid rank'; end if;
    if length(trim(coalesce(p_nickname, ''))) > 100 then raise exception 'nickname must be at most 100 characters'; end if;
    if nullif(trim(coalesce(p_discord_user_id, '')), '') is not null
       and trim(p_discord_user_id) !~ '^[0-9]{17,20}$' then
        raise exception 'invalid Discord user ID';
    end if;
    update public.profiles set rank = p_rank, nickname = trim(coalesce(p_nickname, '')),
        fivem_name = trim(coalesce(p_fivem_name, '')),
        discord_name = trim(coalesce(p_discord_name, '')),
        discord_user_id = nullif(trim(coalesce(p_discord_user_id, '')), '') where id = p_user_id;
    if not found then raise exception 'member not found'; end if;
    insert into public.activity_log (user_id, actor_id, event_type, details)
    values (p_user_id, auth.uid(), 'admin_profile_update', jsonb_build_object('rank', p_rank, 'nickname', trim(coalesce(p_nickname, ''))));
end;
$$;

create or replace function public.claim_discord_profile(
    p_new_auth_user_id uuid,
    p_discord_user_id text,
    p_new_avatar_path text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_source public.profiles%rowtype;
    v_temporary_username text := 'discord_link_' || replace(p_new_auth_user_id::text, '-', '');
begin
    if p_new_auth_user_id is null or p_discord_user_id !~ '^[0-9]{17,20}$' then
        raise exception 'invalid Discord profile claim';
    end if;
    if p_new_avatar_path is not null
       and p_new_avatar_path <> (p_new_auth_user_id::text || '/profile') then
        raise exception 'invalid avatar path';
    end if;
    if not exists (select 1 from auth.users where id = p_new_auth_user_id) then
        raise exception 'authenticated user not found';
    end if;

    select * into v_source from public.profiles
    where discord_user_id = p_discord_user_id
    for update;
    if not found then raise exception 'mapped member profile not found'; end if;
    if v_source.id = p_new_auth_user_id then return; end if;
    if exists (select 1 from public.profiles where id = p_new_auth_user_id) then
        raise exception 'authenticated user already has a member profile';
    end if;

    insert into public.profiles (
        id, username, nickname, avatar_path, discord_access_until, rank,
        fivem_name, discord_name, points, total_minutes, strikes, created_at
    ) values (
        p_new_auth_user_id, v_temporary_username, v_source.nickname, p_new_avatar_path, null, v_source.rank,
        v_source.fivem_name, v_source.discord_name, v_source.points, v_source.total_minutes,
        v_source.strikes, v_source.created_at
    );

    update public.sessions set user_id = p_new_auth_user_id where user_id = v_source.id;
    update public.announcements set author_id = p_new_auth_user_id where author_id = v_source.id;
    update public.messages set sender_id = p_new_auth_user_id where sender_id = v_source.id;
    update public.messages set recipient_id = p_new_auth_user_id where recipient_id = v_source.id;
    update public.activity_log set user_id = p_new_auth_user_id where user_id = v_source.id;
    update public.activity_log set actor_id = p_new_auth_user_id where actor_id = v_source.id;
    update public.emergency_alerts set author_id = p_new_auth_user_id where author_id = v_source.id;

    delete from public.profiles where id = v_source.id;
    update public.profiles
    set username = v_source.username, discord_user_id = p_discord_user_id
    where id = p_new_auth_user_id;
end;
$$;

create or replace function public.admin_update_settings(p_rules text[], p_restart_times text[])
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if not public.is_gang_leader() then raise exception 'leadership permission required'; end if;
    if coalesce(array_length(p_rules, 1), 0) = 0 then raise exception 'at least one rule is required'; end if;
    if array_position(p_rules, null) is not null then raise exception 'rules cannot contain null values'; end if;
    if array_position(p_restart_times, null) is not null then raise exception 'restart times cannot contain null values'; end if;
    if exists (select 1 from unnest(coalesce(p_restart_times, '{}')) as u(value) where value !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$') then
        raise exception 'restart times must use HH:MM';
    end if;
    update public.portal_settings set rules = p_rules, restart_times = coalesce(p_restart_times, '{}'), updated_at = now()
    where singleton = true;
end;
$$;

create or replace function public.process_scheduled_sessions()
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_now timestamptz := now();
    v_local timestamp := now() at time zone current_setting('TIMEZONE');
    v_time text := to_char(v_local, 'HH24:MI');
    v_restarted boolean := false;
    v_restart_at timestamptz;
    v_session public.sessions%rowtype;
    v_reason text;
begin
    if exists (
        select 1 from public.portal_settings
        where singleton = true and v_time = any(restart_times)
    ) then
        insert into public.processed_restarts (restart_date, restart_time)
        values (v_local::date, v_time)
        on conflict do nothing;
        v_restarted := found;
        if v_restarted then
            v_restart_at := (v_local::date + v_time::time) at time zone current_setting('TIMEZONE');
        end if;
    end if;

    update public.sessions
    set afk_challenge_at = v_now, afk_deadline = v_now + interval '15 minutes'
    where ended_at is null and mode = 'scenario' and afk_verified_at is null
      and afk_challenge_at is null and started_at <= v_now - interval '5 hours';

    for v_session in select * from public.sessions where ended_at is null for update loop
        if v_restarted and v_session.started_at <= v_restart_at and v_session.deadline > v_now
           and (v_session.afk_deadline is null or v_session.afk_deadline > v_now) then
            v_reason := 'restart';
            perform public.finish_session(v_session.id, v_reason, '', v_restart_at);
        elsif v_session.afk_deadline is not null and v_session.afk_deadline <= v_now then
            v_reason := 'afk_timeout';
            perform public.finish_session(v_session.id, v_reason, '', v_session.afk_deadline);
        elsif v_session.deadline <= v_now then
            v_reason := 'forgot_logout';
            perform public.finish_session(v_session.id, v_reason, '', v_session.deadline);
        else
            continue;
        end if;
    end loop;
end;
$$;

revoke all on function public.is_gang_leader() from public, anon;
revoke all on function public.has_portal_access() from public, anon;
revoke all on function public.update_my_avatar(text) from public, anon;
revoke all on function public.finish_session(uuid, text, text, timestamptz) from public, anon, authenticated;
revoke all on function public.check_in(text, smallint) from public, anon;
revoke all on function public.check_out(text) from public, anon;
revoke all on function public.confirm_afk(text) from public, anon;
revoke all on function public.send_message(uuid, text) from public, anon;
revoke all on function public.admin_post_announcement(text) from public, anon;
revoke all on function public.admin_adjust_member(uuid, numeric, integer, integer, text) from public, anon;
revoke all on function public.admin_update_member(uuid, text, text, text, text, text) from public, anon;
revoke all on function public.claim_discord_profile(uuid, text, text) from public, anon, authenticated;
revoke all on function public.admin_update_settings(text[], text[]) from public, anon;
revoke all on function public.process_scheduled_sessions() from public, anon, authenticated;
grant execute on function public.is_gang_leader() to authenticated;
grant execute on function public.has_portal_access() to authenticated;
grant execute on function public.update_my_avatar(text) to authenticated;
grant execute on function public.check_in(text, smallint), public.check_out(text),
    public.confirm_afk(text), public.send_message(uuid, text) to authenticated;
grant execute on function public.admin_post_announcement(text), public.admin_adjust_member(uuid, numeric, integer, integer, text),
    public.admin_update_member(uuid, text, text, text, text, text), public.admin_update_settings(text[], text[]) to authenticated;
grant execute on function public.claim_discord_profile(uuid, text, text) to service_role;

do $$
begin
    if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
        if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'profiles') then
            alter publication supabase_realtime add table public.profiles;
        end if;
        if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'sessions') then
            alter publication supabase_realtime add table public.sessions;
        end if;
        if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages') then
            alter publication supabase_realtime add table public.messages;
        end if;
        if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'announcements') then
            alter publication supabase_realtime add table public.announcements;
        end if;
        if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'emergency_alerts') then
            alter publication supabase_realtime add table public.emergency_alerts;
        end if;
        if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'portal_settings') then
            alter publication supabase_realtime add table public.portal_settings;
        end if;
    end if;
end;
$$;

-- Bootstrap once, after creating the first Auth user in Supabase Dashboard.
-- Replace the username and use the exact synthetic email created for that account.
-- insert into public.profiles (id, username, rank)
-- select id, 'raf1', 'زعيم' from auth.users
-- where email = 'raf1@members.example.com'
-- on conflict (id) do update set username = excluded.username, rank = excluded.rank;
