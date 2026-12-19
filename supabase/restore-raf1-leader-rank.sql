update public.profiles
set rank = 'زعيم'
where username = 'raf1'
returning username, rank;
