-- bridgework update 4: account limits
--   Regular accounts: 20 songs, 5 demos per song, 2 WAV demos, 1 GB of storage
--   Unlocked with the code: 40 songs, 10 demos per song, 4 WAV demos, 1.5 GB of storage
-- Run once: SQL Editor, New query, paste everything, Run. Safe to run again.

create or replace function public.live_demo_count(doc jsonb)
returns integer language sql immutable set search_path = '' as $$
  select count(*)::integer
  from jsonb_array_elements(case when jsonb_typeof(doc -> 'demos') = 'array' then doc -> 'demos' else '[]'::jsonb end) as d
  where d ->> 'deletedAt' is null
$$;

create or replace function public.wav_count(doc jsonb)
returns integer language sql immutable set search_path = '' as $$
  select count(*)::integer
  from jsonb_array_elements(case when jsonb_typeof(doc -> 'demos') = 'array' then doc -> 'demos' else '[]'::jsonb end) as d
  where d ->> 'deletedAt' is null
    and (coalesce(d ->> 'file', '') ~* '\.wave?$' or coalesce(d ->> 'type', '') ilike '%wav%')
$$;

create or replace function public.enforce_demo_limit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  unlocked boolean;
  demo_cap integer;
  song_cap integer;
  wav_cap integer;
  old_doc jsonb;
  n integer;
begin
  if new.data ->> 'kind' is distinct from 'song' or position('/' in new.path) > 0 then return new; end if;
  select p.per_label_unlocked into unlocked from public.profiles p where p.id = new.user_id;
  unlocked := coalesce(unlocked, false);
  demo_cap := case when unlocked then 10 else 5 end;
  song_cap := case when unlocked then 40 else 20 end;
  wav_cap  := case when unlocked then 4 else 2 end;

  if tg_op = 'UPDATE' then old_doc := old.data;
  else select u.data into old_doc from public.user_docs u where u.user_id = new.user_id and u.path = new.path;
  end if;

  -- Demos per song (songs already over the limit can still be edited)
  n := public.live_demo_count(new.data);
  if n > demo_cap and n > coalesce(public.live_demo_count(old_doc), 0) then
    raise exception 'Each song can keep at most % demos', demo_cap;
  end if;

  -- Number of songs, checked when a song is added or brought back from Recently deleted
  if new.data ->> 'deletedAt' is null and (old_doc is null or old_doc ->> 'deletedAt' is not null) then
    select count(*) into n from public.user_docs u
    where u.user_id = new.user_id and u.path <> new.path and position('/' in u.path) = 0
      and u.data ->> 'kind' = 'song' and u.data ->> 'deletedAt' is null;
    if n >= song_cap then raise exception 'Your account can have at most % songs', song_cap; end if;
  end if;

  -- WAV demos across the whole account, checked only when this song gains one
  if public.wav_count(new.data) > coalesce(public.wav_count(old_doc), 0) then
    select coalesce(sum(public.wav_count(u.data)), 0) into n from public.user_docs u
    where u.user_id = new.user_id and u.path <> new.path and position('/' in u.path) = 0 and u.data ->> 'kind' = 'song';
    if n + public.wav_count(new.data) > wav_cap then raise exception 'Your account can keep at most % WAV demos', wav_cap; end if;
  end if;
  return new;
end $$;
drop trigger if exists enforce_demo_limit on public.user_docs;
create trigger enforce_demo_limit before insert or update on public.user_docs
  for each row execute function public.enforce_demo_limit();

-- The unlock code now also raises storage to 1.5 GB
create or replace function public.redeem_unlock_code(code text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
  tries integer;
  started timestamptz;
  stored text;
begin
  if uid is null then raise exception 'Sign in first'; end if;
  insert into public.profiles (id) values (uid) on conflict (id) do nothing;
  select unlock_attempts, unlock_window_start into tries, started from public.profiles where id = uid for update;
  if started is null or started < now() - interval '1 hour' then tries := 0; started := now(); end if;
  if tries >= 5 then raise exception 'Too many tries. Wait an hour and try again.'; end if;
  update public.profiles set unlock_attempts = tries + 1, unlock_window_start = started where id = uid;
  select code_hash into stored from public.app_secrets where name = 'per_label';
  if stored is null or code is null or extensions.crypt(code, stored) <> stored then return false; end if;
  update public.profiles
  set per_label_unlocked = true, unlock_attempts = 0, storage_limit_bytes = greatest(storage_limit_bytes, 1610612736)
  where id = uid;
  return true;
end $$;
revoke execute on function public.redeem_unlock_code(text) from public, anon;
grant execute on function public.redeem_unlock_code(text) to authenticated;

-- Accounts that already unlocked get the bigger storage too
update public.profiles set storage_limit_bytes = greatest(storage_limit_bytes, 1610612736) where per_label_unlocked;
