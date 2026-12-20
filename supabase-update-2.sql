-- bridgework update 2: usernames, friends, messages and notifications
-- Run this once after supabase-setup.sql: SQL Editor, New query, paste everything, Run.
-- Supabase will warn about "destructive operations"; that's the "drop ... if exists" lines, which only replace old versions.
-- Running it again later is safe.

-- 1. Usernames --------------------------------------------------------------------------------

alter table public.profiles add column if not exists username text;
alter table public.profiles drop constraint if exists username_format;
alter table public.profiles add constraint username_format
  check (username is null or (username ~ '^[A-Za-z0-9_.]{3,20}$' and username !~ '(^\.|\.$|\.\.)'));
create unique index if not exists profiles_username_unique on public.profiles (lower(username));   -- one person per username, ignoring capitals

create or replace function public.username_ok(name text)
returns boolean language sql immutable set search_path = '' as $$
  select name is not null
     and name ~ '^[A-Za-z0-9_.]{3,20}$'
     and name !~ '(^\.|\.$|\.\.)'
     and lower(name) not in ('admin','administrator','bridgework','support','help','root','system','moderator','mod','staff','official','me','null','undefined','everyone')
$$;

create or replace function public.username_available(name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.username_ok(btrim(name))
     and not exists (select 1 from public.profiles p where lower(p.username) = lower(btrim(name)))
$$;
grant execute on function public.username_available(text) to anon, authenticated;

create or replace function public.set_username(new_name text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then raise exception 'Sign in first'; end if;
  new_name := btrim(new_name);
  if not public.username_ok(new_name) then raise exception 'Usernames are 3 to 20 letters, numbers, periods or underscores'; end if;
  if exists (select 1 from public.profiles p where lower(p.username) = lower(new_name) and p.id <> uid) then
    raise exception 'That username is taken';
  end if;
  insert into public.profiles (id) values (uid) on conflict (id) do nothing;
  update public.profiles set username = new_name where id = uid;
  return new_name;
exception when unique_violation then
  raise exception 'That username is taken';
end $$;
revoke execute on function public.set_username(text) from public, anon;
grant execute on function public.set_username(text) to authenticated;

-- New accounts get the username they picked at sign-up, if it's still free
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  wanted text := btrim(coalesce(new.raw_user_meta_data ->> 'username', ''));
  shown text := left(coalesce(new.raw_user_meta_data ->> 'display_name', ''), 80);
begin
  begin
    insert into public.profiles (id, display_name, username)
    values (new.id, shown, case when public.username_available(wanted) then wanted else null end)
    on conflict (id) do nothing;
  exception when unique_violation then
    insert into public.profiles (id, display_name) values (new.id, shown) on conflict (id) do nothing;
  end;
  return new;
end $$;

-- Names and usernames of other people, looked up by account id
create or replace function public.profiles_for(ids uuid[])
returns table (id uuid, username text, display_name text)
language sql stable security definer set search_path = '' as $$
  select p.id, p.username, p.display_name from public.profiles p
  where auth.uid() is not null and p.id = any(ids)
$$;
revoke execute on function public.profiles_for(uuid[]) from public, anon;
grant execute on function public.profiles_for(uuid[]) to authenticated;

-- 2. Friends ----------------------------------------------------------------------------------

create table if not exists public.friendships (
  user_a uuid not null references auth.users(id) on delete cascade,
  user_b uuid not null references auth.users(id) on delete cascade,
  requested_by uuid not null,
  status text not null default 'pending' check (status in ('pending', 'accepted')),
  created_at timestamptz not null default now(),
  accepted_at timestamptz,
  primary key (user_a, user_b),
  check (user_a < user_b)
);
alter table public.friendships enable row level security;
revoke all on public.friendships from anon, authenticated;
grant select on public.friendships to authenticated;
drop policy if exists "See own friendships" on public.friendships;
create policy "See own friendships" on public.friendships
  for select to authenticated using ((select auth.uid()) in (user_a, user_b));

create table if not exists public.notifications (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('friend_request', 'friend_accepted')),
  actor uuid references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists notifications_by_user on public.notifications (user_id, created_at desc);
alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
drop policy if exists "See own notifications" on public.notifications;
create policy "See own notifications" on public.notifications
  for select to authenticated using ((select auth.uid()) = user_id);

create or replace function public.are_friends(x uuid, y uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.friendships f
                 where f.user_a = least(x, y) and f.user_b = greatest(x, y) and f.status = 'accepted')
$$;
revoke execute on function public.are_friends(uuid, uuid) from public, anon, authenticated;

create or replace function public.send_friend_request(target_username text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  other uuid;
  a uuid;
  b uuid;
  fr public.friendships;
begin
  if me is null then raise exception 'Sign in first'; end if;
  if not exists (select 1 from public.profiles where id = me and username is not null) then
    raise exception 'Choose a username first';
  end if;
  select p.id into other from public.profiles p where lower(p.username) = lower(btrim(replace(target_username, '@', '')));
  if other is null then raise exception 'No one has that username'; end if;
  if other = me then raise exception 'That’s your own username'; end if;
  a := least(me, other); b := greatest(me, other);
  select * into fr from public.friendships f where f.user_a = a and f.user_b = b for update;
  if found then
    if fr.status = 'accepted' then raise exception 'You’re already friends'; end if;
    if fr.requested_by = me then return 'already_sent'; end if;
    update public.friendships set status = 'accepted', accepted_at = now() where user_a = a and user_b = b;
    insert into public.notifications (user_id, kind, actor) values (other, 'friend_accepted', me);
    return 'accepted';
  end if;
  if (select count(*) from public.friendships f where f.requested_by = me and f.status = 'pending') >= 50 then
    raise exception 'You have too many requests waiting. Wait for some answers first.';
  end if;
  insert into public.friendships (user_a, user_b, requested_by) values (a, b, me);
  insert into public.notifications (user_id, kind, actor) values (other, 'friend_request', me);
  return 'sent';
end $$;
revoke execute on function public.send_friend_request(text) from public, anon;
grant execute on function public.send_friend_request(text) to authenticated;

create or replace function public.respond_friend_request(other uuid, accept boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
begin
  if me is null then raise exception 'Sign in first'; end if;
  if accept then
    update public.friendships set status = 'accepted', accepted_at = now()
    where user_a = least(me, other) and user_b = greatest(me, other) and status = 'pending' and requested_by = other;
    if not found then raise exception 'That request isn’t there anymore'; end if;
    insert into public.notifications (user_id, kind, actor) values (other, 'friend_accepted', me);
  else
    delete from public.friendships
    where user_a = least(me, other) and user_b = greatest(me, other) and status = 'pending' and requested_by = other;
  end if;
end $$;
revoke execute on function public.respond_friend_request(uuid, boolean) from public, anon;
grant execute on function public.respond_friend_request(uuid, boolean) to authenticated;

create or replace function public.remove_friend(other uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  delete from public.friendships where user_a = least(auth.uid(), other) and user_b = greatest(auth.uid(), other);
end $$;
revoke execute on function public.remove_friend(uuid) from public, anon;
grant execute on function public.remove_friend(uuid) to authenticated;

create or replace function public.mark_notifications_read()
returns void language sql security definer set search_path = '' as $$
  update public.notifications set read_at = now() where user_id = auth.uid() and read_at is null
$$;
revoke execute on function public.mark_notifications_read() from public, anon;
grant execute on function public.mark_notifications_read() to authenticated;

-- 3. Messages between friends -----------------------------------------------------------------

create table if not exists public.messages (
  id bigint generated always as identity primary key,
  sender uuid not null references auth.users(id) on delete cascade,
  recipient uuid not null references auth.users(id) on delete cascade,
  kind text not null default 'text' check (kind in ('text', 'lyrics')),
  body text not null default '' check (char_length(body) <= 4000),
  payload jsonb check (payload is null or pg_column_size(payload) < 200000),
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists messages_to on public.messages (recipient, sender, created_at desc);
create index if not exists messages_from on public.messages (sender, created_at desc);
alter table public.messages enable row level security;
revoke all on public.messages from anon, authenticated;
grant select on public.messages to authenticated;
drop policy if exists "See own messages" on public.messages;
create policy "See own messages" on public.messages
  for select to authenticated using ((select auth.uid()) in (sender, recipient));

create or replace function public.send_message(to_id uuid, body text, kind text default 'text', payload jsonb default null)
returns public.messages language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  m public.messages;
begin
  if me is null then raise exception 'Sign in first'; end if;
  if not public.are_friends(me, to_id) then raise exception 'You can only message friends'; end if;
  if kind not in ('text', 'lyrics') then raise exception 'Unknown message type'; end if;
  if kind = 'text' and btrim(coalesce(body, '')) = '' then raise exception 'The message is empty'; end if;
  if (select count(*) from public.messages x where x.sender = me and x.created_at > now() - interval '1 minute') >= 30 then
    raise exception 'You’re sending messages too quickly. Wait a minute.';
  end if;
  insert into public.messages (sender, recipient, kind, body, payload)
  values (me, to_id, kind, left(coalesce(body, ''), 4000), case when kind = 'lyrics' then payload else null end)
  returning * into m;
  return m;
end $$;
revoke execute on function public.send_message(uuid, text, text, jsonb) from public, anon;
grant execute on function public.send_message(uuid, text, text, jsonb) to authenticated;

create or replace function public.mark_read(other uuid)
returns void language sql security definer set search_path = '' as $$
  update public.messages set read_at = now()
  where recipient = auth.uid() and sender = other and read_at is null
$$;
revoke execute on function public.mark_read(uuid) from public, anon;
grant execute on function public.mark_read(uuid) to authenticated;

-- 4. Live updates, so messages and requests show up right away ----------------------------------

do $$
declare t text;
begin
  foreach t in array array['messages', 'notifications', 'friendships'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- Handy for you, not the app: how many people have signed up
--   select count(*) from auth.users;
