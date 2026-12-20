-- bridgework catch-up: everything since the chords update, in one file.
-- Safe to run more than once. SQL Editor, New query, paste everything, Run, then Run query on the warning.

-- Storage permission for the files server function
grant select, insert, update, delete on public.stored_files to service_role;

-- ===== Account limits (update 4) =====
-- bridgework update 4: account limits
--   Regular accounts: 20 songs, 5 demos and 2 WAV demos per song, 1 GB of storage
--   Unlocked with the code: 40 songs, 10 demos and 4 WAV demos per song, 1.5 GB of storage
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

-- ===== Sharing with friends (update 6) =====
-- bridgework update 6: share songs with friends (Full access, Edit without exports, or View lyrics only)
-- Run once after supabase-update-4.sql: SQL Editor, New query, paste everything, Run.

create table if not exists public.song_shares (
  owner uuid not null references auth.users(id) on delete cascade,
  song_path text not null check (position('/' in song_path) = 0 and char_length(song_path) <= 100),
  recipient uuid not null references auth.users(id) on delete cascade,
  level text not null check (level in ('full', 'edit', 'view')),
  created_at timestamptz not null default now(),
  primary key (owner, song_path, recipient),
  check (owner <> recipient)
);
create index if not exists song_shares_by_recipient on public.song_shares (recipient);
alter table public.song_shares enable row level security;
revoke all on public.song_shares from anon, authenticated;
grant select, insert, update, delete on public.song_shares to authenticated;
drop policy if exists "Shares: see your own" on public.song_shares;
create policy "Shares: see your own" on public.song_shares for select to authenticated
  using ((select auth.uid()) in (owner, recipient));
drop policy if exists "Shares: owner adds" on public.song_shares;
create policy "Shares: owner adds" on public.song_shares for insert to authenticated
  with check (owner = (select auth.uid()) and exists (select 1 from public.friendships f
    where f.user_a = least(owner, recipient) and f.user_b = greatest(owner, recipient) and f.status = 'accepted'));
drop policy if exists "Shares: owner changes" on public.song_shares;
create policy "Shares: owner changes" on public.song_shares for update to authenticated
  using (owner = (select auth.uid())) with check (owner = (select auth.uid()) and exists (select 1 from public.friendships f
    where f.user_a = least(owner, recipient) and f.user_b = greatest(owner, recipient) and f.status = 'accepted'));
drop policy if exists "Shares: owner or recipient removes" on public.song_shares;
create policy "Shares: owner or recipient removes" on public.song_shares for delete to authenticated
  using ((select auth.uid()) in (owner, recipient));

-- The access the current person has to someone else's song (or its versions)
create or replace function public.share_level(doc_owner uuid, doc_path text)
returns text language sql stable security definer set search_path = '' as $$
  select s.level from public.song_shares s
  where s.owner = doc_owner and s.recipient = (select auth.uid())
    and (doc_path = s.song_path or doc_path like s.song_path || '/%')
  limit 1
$$;
revoke execute on function public.share_level(uuid, text) from public, anon;
grant execute on function public.share_level(uuid, text) to authenticated;

drop policy if exists "Shared docs: read" on public.user_docs;
create policy "Shared docs: read" on public.user_docs for select to authenticated
  using (public.share_level(user_id, path) is not null);
drop policy if exists "Shared docs: add" on public.user_docs;
create policy "Shared docs: add" on public.user_docs for insert to authenticated
  with check (public.share_level(user_id, path) in ('full', 'edit'));
drop policy if exists "Shared docs: change" on public.user_docs;
create policy "Shared docs: change" on public.user_docs for update to authenticated
  using (public.share_level(user_id, path) in ('full', 'edit'))
  with check (public.share_level(user_id, path) in ('full', 'edit'));

-- Cover photos can be seen by people the owner shares songs with (and the other way around)
drop policy if exists "Covers: read shared" on storage.objects;
create policy "Covers: read shared" on storage.objects for select to authenticated
  using (bucket_id = 'covers' and exists (
    select 1 from public.song_shares s
    where (s.owner::text = (storage.foldername(name))[1] and s.recipient = (select auth.uid()))
       or (s.recipient::text = (storage.foldername(name))[1] and s.owner = (select auth.uid()))));

-- Demos in a shared song can be played by everyone the song is shared with
create or replace function public.can_read_file(uid uuid, file_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.stored_files f where f.id = file_id and f.owner = uid)
      or exists (select 1 from public.messages m
                 where m.kind = 'audio' and m.payload ->> 'fileId' = file_id::text and uid in (m.sender, m.recipient))
      or exists (select 1 from public.user_docs u
                 where position('/' in u.path) = 0
                   and u.data -> 'demos' @> jsonb_build_array(jsonb_build_object('fileId', file_id::text))
                   and (u.user_id = uid or exists (select 1 from public.song_shares s
                        where s.owner = u.user_id and s.song_path = u.path and s.recipient = uid)))
$$;
revoke execute on function public.can_read_file(uuid, uuid) from public, anon, authenticated;
grant execute on function public.can_read_file(uuid, uuid) to service_role;

-- A chat message can announce a shared song
alter table public.messages drop constraint if exists messages_kind_check;
alter table public.messages add constraint messages_kind_check check (kind in ('text', 'lyrics', 'audio', 'share'));

create or replace function public.send_message(to_id uuid, body text, kind text default 'text', payload jsonb default null)
returns public.messages language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  m public.messages;
begin
  if me is null then raise exception 'Sign in first'; end if;
  if not public.are_friends(me, to_id) then raise exception 'You can only message friends'; end if;
  if kind not in ('text', 'lyrics', 'audio', 'share') then raise exception 'Unknown message type'; end if;
  if kind = 'text' and btrim(coalesce(body, '')) = '' then raise exception 'The message is empty'; end if;
  if kind = 'audio' and not exists (
    select 1 from public.stored_files f
    where f.id::text = payload ->> 'fileId' and f.owner = me and f.status = 'ready') then
    raise exception 'That audio hasn’t finished uploading yet';
  end if;
  if kind = 'share' and not exists (
    select 1 from public.song_shares s
    where s.owner = me and s.recipient = to_id and s.song_path = payload ->> 'songId') then
    raise exception 'Share the song first';
  end if;
  if (select count(*) from public.messages x where x.sender = me and x.created_at > now() - interval '1 minute') >= 30 then
    raise exception 'You’re sending messages too quickly. Wait a minute.';
  end if;
  insert into public.messages (sender, recipient, kind, body, payload)
  values (me, to_id, kind, left(coalesce(body, ''), 4000), case when kind in ('lyrics', 'audio', 'share') then payload else null end)
  returning * into m;
  return m;
end $$;
revoke execute on function public.send_message(uuid, text, text, jsonb) from public, anon;
grant execute on function public.send_message(uuid, text, text, jsonb) to authenticated;

-- ===== Invite links (update 7) =====
-- bridgework update 7: invite links (by text message, share sheet or copied link)
-- A link works for one person, expires after 7 days, and can be canceled from the song's Share panel.
-- Run once after supabase-update-6.sql: SQL Editor, New query, paste everything, Run. Safe to run again.

create table if not exists public.song_invites (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique,
  owner uuid not null references auth.users(id) on delete cascade,
  song_path text not null check (position('/' in song_path) = 0 and char_length(song_path) <= 100),
  song_title text not null default '' check (char_length(song_title) <= 200),
  level text not null check (level in ('full', 'edit', 'view')),
  kind text not null default 'song' check (kind in ('song', 'demo', 'lyrics')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '7 days',
  used_by uuid references auth.users(id) on delete set null,
  used_at timestamptz,
  canceled boolean not null default false
);
create index if not exists song_invites_by_owner on public.song_invites (owner, song_path);
alter table public.song_invites enable row level security;
revoke all on public.song_invites from anon, authenticated;
grant select on public.song_invites to authenticated;
grant update (canceled) on public.song_invites to authenticated;
drop policy if exists "Invites: owner sees" on public.song_invites;
create policy "Invites: owner sees" on public.song_invites for select to authenticated using (owner = (select auth.uid()));
drop policy if exists "Invites: owner cancels" on public.song_invites;
create policy "Invites: owner cancels" on public.song_invites for update to authenticated
  using (owner = (select auth.uid())) with check (owner = (select auth.uid()));

create or replace function public.create_invite(p_song text, p_level text, p_kind text default 'song', p_title text default '')
returns text language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  tok text;
begin
  if me is null then raise exception 'Sign in first'; end if;
  if p_level not in ('full', 'edit', 'view') then raise exception 'Unknown access level'; end if;
  if coalesce(p_kind, 'song') not in ('song', 'demo', 'lyrics') then raise exception 'Unknown invite type'; end if;
  if not exists (select 1 from public.user_docs u where u.user_id = me and u.path = p_song and u.data ->> 'kind' = 'song') then
    raise exception 'Only the song’s owner can invite people';
  end if;
  if (select count(*) from public.song_invites i where i.owner = me and i.created_at > now() - interval '1 day') >= 40 then
    raise exception 'You’ve made a lot of invite links today. Try again tomorrow.';
  end if;
  tok := encode(extensions.gen_random_bytes(16), 'hex');
  insert into public.song_invites (token_hash, owner, song_path, song_title, level, kind)
  values (encode(extensions.digest(tok, 'sha256'), 'hex'), me, p_song, left(coalesce(p_title, ''), 200), p_level, coalesce(p_kind, 'song'));
  return tok;
end $$;
revoke execute on function public.create_invite(text, text, text, text) from public, anon;
grant execute on function public.create_invite(text, text, text, text) to authenticated;

-- What the sign-up page may show before someone has an account: who invited them and the song title, nothing else
create or replace function public.invite_preview(p_token text)
returns table (inviter text, song_title text, kind text, valid boolean)
language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(p.display_name, ''), '@' || p.username, 'Someone'), i.song_title, i.kind,
         (not i.canceled and i.used_by is null and i.expires_at > now())
  from public.song_invites i left join public.profiles p on p.id = i.owner
  where i.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
$$;
revoke execute on function public.invite_preview(text) from public;
grant execute on function public.invite_preview(text) to anon, authenticated;

create or replace function public.redeem_invite(p_token text)
returns table (owner_id uuid, song_path text, song_title text, level text)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  me uuid := auth.uid();
  inv public.song_invites;
begin
  if me is null then raise exception 'Sign in first'; end if;
  select * into inv from public.song_invites i where i.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') for update;
  if inv.id is null then raise exception 'This invite link wasn’t found'; end if;
  if inv.owner = me then return query select inv.owner, inv.song_path, inv.song_title, inv.level; return; end if;
  if inv.used_by is not null and inv.used_by <> me then raise exception 'This invite link was already used'; end if;
  if inv.canceled or inv.expires_at < now() then raise exception 'This invite link has expired or was canceled'; end if;
  insert into public.song_shares (owner, song_path, recipient, level) values (inv.owner, inv.song_path, me, inv.level)
    on conflict (owner, song_path, recipient) do update set level = excluded.level;
  insert into public.friendships (user_a, user_b, requested_by, status, accepted_at)
    values (least(me, inv.owner), greatest(me, inv.owner), inv.owner, 'accepted', now())
    on conflict (user_a, user_b) do update set status = 'accepted', accepted_at = coalesce(public.friendships.accepted_at, now());
  update public.song_invites set used_by = me, used_at = now() where id = inv.id;
  return query select inv.owner, inv.song_path, inv.song_title, inv.level;
end $$;
revoke execute on function public.redeem_invite(text) from public, anon;
grant execute on function public.redeem_invite(text) to authenticated;
