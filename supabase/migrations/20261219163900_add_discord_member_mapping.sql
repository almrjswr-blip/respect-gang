begin;

alter table public.profiles
    add column if not exists discord_user_id text;

create unique index if not exists profiles_discord_user_id_key
    on public.profiles (discord_user_id) where discord_user_id is not null;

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

    update public.profiles
    set rank = p_rank,
        nickname = trim(coalesce(p_nickname, '')),
        fivem_name = trim(coalesce(p_fivem_name, '')),
        discord_name = trim(coalesce(p_discord_name, '')),
        discord_user_id = nullif(trim(coalesce(p_discord_user_id, '')), '')
    where id = p_user_id;
    if not found then raise exception 'member not found'; end if;

    insert into public.activity_log (user_id, actor_id, event_type, details)
    values (
        p_user_id, auth.uid(), 'admin_profile_update',
        jsonb_build_object(
            'rank', p_rank,
            'nickname', trim(coalesce(p_nickname, '')),
            'discord_user_id', nullif(trim(coalesce(p_discord_user_id, '')), '')
        )
    );
end;
$$;

revoke all on function public.admin_update_member(uuid, text, text, text, text, text) from public, anon;
grant execute on function public.admin_update_member(uuid, text, text, text, text, text) to authenticated;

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

revoke all on function public.claim_discord_profile(uuid, text, text) from public, anon, authenticated;
grant execute on function public.claim_discord_profile(uuid, text, text) to service_role;

commit;
