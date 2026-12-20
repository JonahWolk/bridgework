-- bridgework update 5: the WAV limit counts per song (2 per song, or 4 with the unlock code)
-- Run once after supabase-update-4.sql: SQL Editor, New query, paste everything, Run.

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

  -- WAV demos per song (songs already over the limit can still be edited)
  n := public.wav_count(new.data);
  if n > wav_cap and n > coalesce(public.wav_count(old_doc), 0) then
    raise exception 'Each song can keep at most % WAV demos', wav_cap;
  end if;
  return new;
end $$;
drop trigger if exists enforce_demo_limit on public.user_docs;
create trigger enforce_demo_limit before insert or update on public.user_docs
  for each row execute function public.enforce_demo_limit();

