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
