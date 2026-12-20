-- bridgework update 3: cloud storage for demos, project zips and clips (files live in Backblaze B2)
-- Run once after supabase-update-2.sql: SQL Editor, New query, paste everything, Run.

-- Each person's storage allowance. 1 GB by default; change it per person in Table Editor > profiles (in bytes).
alter table public.profiles add column if not exists storage_limit_bytes bigint not null default 1073741824;

create table if not exists public.stored_files (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users(id) on delete cascade,
  object_key text not null unique,
  kind text not null check (kind in ('demo', 'project', 'clip')),
  name text not null default '' check (char_length(name) <= 300),
  mime text not null default '',
  size bigint not null default 0,
  status text not null default 'pending' check (status in ('pending', 'ready')),
  upload_id text,
  created_at timestamptz not null default now()
);
create index if not exists stored_files_by_owner on public.stored_files (owner);
alter table public.stored_files enable row level security;
revoke all on public.stored_files from anon, authenticated;
grant select on public.stored_files to authenticated;
grant select, insert, update, delete on public.stored_files to service_role;   -- the files server function needs this
drop policy if exists "See own files" on public.stored_files;
create policy "See own files" on public.stored_files
  for select to authenticated using ((select auth.uid()) = owner);

-- Used by the "files" server function only
create or replace function public.storage_usage(uid uuid)
returns table (used bigint, limit_bytes bigint) language sql stable security definer set search_path = '' as $$
  select coalesce((select sum(f.size) from public.stored_files f
                   where f.owner = uid and (f.status = 'ready' or f.created_at > now() - interval '1 day')), 0)::bigint,
         coalesce((select p.storage_limit_bytes from public.profiles p where p.id = uid), 1073741824)::bigint
$$;
revoke execute on function public.storage_usage(uuid) from public, anon, authenticated;
grant execute on function public.storage_usage(uuid) to service_role;

create or replace function public.can_read_file(uid uuid, file_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.stored_files f where f.id = file_id and f.owner = uid)
      or exists (select 1 from public.messages m
                 where m.kind = 'audio' and m.payload ->> 'fileId' = file_id::text and uid in (m.sender, m.recipient))
$$;
revoke execute on function public.can_read_file(uuid, uuid) from public, anon, authenticated;
grant execute on function public.can_read_file(uuid, uuid) to service_role;

-- Messages can now carry demos and clips
alter table public.messages drop constraint if exists messages_kind_check;
alter table public.messages add constraint messages_kind_check check (kind in ('text', 'lyrics', 'audio'));

create or replace function public.send_message(to_id uuid, body text, kind text default 'text', payload jsonb default null)
returns public.messages language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  m public.messages;
begin
  if me is null then raise exception 'Sign in first'; end if;
  if not public.are_friends(me, to_id) then raise exception 'You can only message friends'; end if;
  if kind not in ('text', 'lyrics', 'audio') then raise exception 'Unknown message type'; end if;
  if kind = 'text' and btrim(coalesce(body, '')) = '' then raise exception 'The message is empty'; end if;
  if kind = 'audio' and not exists (
    select 1 from public.stored_files f
    where f.id::text = payload ->> 'fileId' and f.owner = me and f.status = 'ready') then
    raise exception 'That audio hasn’t finished uploading yet';
  end if;
  if (select count(*) from public.messages x where x.sender = me and x.created_at > now() - interval '1 minute') >= 30 then
    raise exception 'You’re sending messages too quickly. Wait a minute.';
  end if;
  insert into public.messages (sender, recipient, kind, body, payload)
  values (me, to_id, kind, left(coalesce(body, ''), 4000), case when kind in ('lyrics', 'audio') then payload else null end)
  returning * into m;
  return m;
end $$;
revoke execute on function public.send_message(uuid, text, text, jsonb) from public, anon;
grant execute on function public.send_message(uuid, text, text, jsonb) to authenticated;

-- Handy for you: storage used per person
--   select p.username, coalesce(sum(f.size), 0) / 1048576 as mb from public.profiles p
--   left join public.stored_files f on f.owner = p.id group by p.username order by mb desc;
