-- Run once after schema.sql. The Supabase project must have pg_cron enabled.
create extension if not exists pg_cron;

do $$
begin
    if not exists (select 1 from cron.job where jobname = 'gang-portal-session-maintenance') then
        perform cron.schedule(
            'gang-portal-session-maintenance',
            '* * * * *',
            'select public.process_scheduled_sessions();'
        );
    end if;
end;
$$;
