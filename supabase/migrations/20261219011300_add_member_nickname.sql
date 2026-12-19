begin;

alter table public.profiles
    add column if not exists nickname text not null default '';

drop function if exists public.admin_update_member(uuid, text, text, text);

create or replace function public.admin_update_member(
    p_user_id uuid,
    p_rank text,
    p_nickname text,
    p_fivem_name text,
    p_discord_name text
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

    update public.profiles
    set rank = p_rank,
        nickname = trim(coalesce(p_nickname, '')),
        fivem_name = trim(coalesce(p_fivem_name, '')),
        discord_name = trim(coalesce(p_discord_name, ''))
    where id = p_user_id;
    if not found then raise exception 'member not found'; end if;

    insert into public.activity_log (user_id, actor_id, event_type, details)
    values (
        p_user_id,
        auth.uid(),
        'admin_profile_update',
        jsonb_build_object('rank', p_rank, 'nickname', trim(coalesce(p_nickname, '')))
    );
end;
$$;

revoke all on function public.admin_update_member(uuid, text, text, text, text) from public, anon;
grant execute on function public.admin_update_member(uuid, text, text, text, text) to authenticated;

commit;
