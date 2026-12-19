begin;

alter table public.profiles
    add column if not exists discord_access_until timestamptz;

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

create or replace view public.member_presence as
select p.id,
       exists (
           select 1 from public.sessions s
           where s.user_id = p.id and s.ended_at is null
       ) as is_online
from public.profiles p
where public.has_portal_access();

drop policy if exists profiles_read_members on public.profiles;
create policy profiles_read_members on public.profiles for select to authenticated
    using (public.has_portal_access());
drop policy if exists settings_read_members on public.portal_settings;
create policy settings_read_members on public.portal_settings for select to authenticated
    using (public.has_portal_access());
drop policy if exists sessions_read_own_or_leadership on public.sessions;
create policy sessions_read_own_or_leadership on public.sessions for select to authenticated
    using (public.has_portal_access() and (user_id = auth.uid() or public.is_gang_leader()));
drop policy if exists announcements_read_members on public.announcements;
create policy announcements_read_members on public.announcements for select to authenticated
    using (public.has_portal_access());
drop policy if exists messages_read_participants on public.messages;
create policy messages_read_participants on public.messages for select to authenticated
    using (public.has_portal_access() and (sender_id = auth.uid() or recipient_id = auth.uid() or recipient_id is null));
drop policy if exists activity_read_own_or_leadership on public.activity_log;
create policy activity_read_own_or_leadership on public.activity_log for select to authenticated
    using (public.has_portal_access() and (user_id = auth.uid() or public.is_gang_leader()));
drop policy if exists emergency_read_members on public.emergency_alerts;
create policy emergency_read_members on public.emergency_alerts for select to authenticated
    using (public.has_portal_access());

drop policy if exists member_avatars_read_members on storage.objects;
create policy member_avatars_read_members on storage.objects for select to authenticated
    using (bucket_id = 'member-avatars' and public.has_portal_access());
drop policy if exists member_avatars_insert_own on storage.objects;
create policy member_avatars_insert_own on storage.objects for insert to authenticated
    with check (bucket_id = 'member-avatars' and public.has_portal_access()
        and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists member_avatars_update_own on storage.objects;
create policy member_avatars_update_own on storage.objects for update to authenticated
    using (bucket_id = 'member-avatars' and public.has_portal_access()
        and (storage.foldername(name))[1] = auth.uid()::text)
    with check (bucket_id = 'member-avatars' and public.has_portal_access()
        and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists member_avatars_delete_own on storage.objects;
create policy member_avatars_delete_own on storage.objects for delete to authenticated
    using (bucket_id = 'member-avatars' and public.has_portal_access()
        and (storage.foldername(name))[1] = auth.uid()::text);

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

revoke all on function public.has_portal_access() from public, anon;
grant execute on function public.has_portal_access() to authenticated;

commit;
