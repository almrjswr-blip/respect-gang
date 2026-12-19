begin;

alter table public.profiles
    add column if not exists avatar_path text;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('member-avatars', 'member-avatars', false, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists member_avatars_read_members on storage.objects;
create policy member_avatars_read_members on storage.objects for select to authenticated
    using (bucket_id = 'member-avatars');
drop policy if exists member_avatars_insert_own on storage.objects;
create policy member_avatars_insert_own on storage.objects for insert to authenticated
    with check (bucket_id = 'member-avatars' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists member_avatars_update_own on storage.objects;
create policy member_avatars_update_own on storage.objects for update to authenticated
    using (bucket_id = 'member-avatars' and (storage.foldername(name))[1] = auth.uid()::text)
    with check (bucket_id = 'member-avatars' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists member_avatars_delete_own on storage.objects;
create policy member_avatars_delete_own on storage.objects for delete to authenticated
    using (bucket_id = 'member-avatars' and (storage.foldername(name))[1] = auth.uid()::text);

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
    if p_avatar_path is not null and p_avatar_path <> (v_user_id::text || '/profile') then
        raise exception 'invalid avatar path';
    end if;

    update public.profiles set avatar_path = p_avatar_path where id = v_user_id;
    if not found then raise exception 'member profile not found'; end if;
end;
$$;

revoke all on function public.update_my_avatar(text) from public, anon;
grant execute on function public.update_my_avatar(text) to authenticated;

commit;
