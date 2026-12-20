-- bridgework database setup
-- In Supabase, open SQL Editor, click New query, paste everything in this file, and click Run.
-- Running it again later is safe: it updates things instead of duplicating them.
-- This file contains no passwords or codes, so it's fine to keep it in a public repository.

create extension if not exists pgcrypto with schema extensions;

-- 1. Profiles: one row per account ------------------------------------------------------------

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default '' check (char_length(display_name) <= 80),
  per_label_unlocked boolean not null default false,
  per_label_on boolean not null default false,
  unlock_attempts integer not null default 0,
  unlock_window_start timestamptz,
  created_at timestamptz not null default now()
);
alter table public.profiles enable row level security;
revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to authenticated;
grant update (display_name) on public.profiles to authenticated;   -- people can only change their own name

drop policy if exists "Read own profile" on public.profiles;
create policy "Read own profile" on public.profiles
  for select to authenticated using ((select auth.uid()) = id);
drop policy if exists "Rename own profile" on public.profiles;
create policy "Rename own profile" on public.profiles
  for update to authenticated using ((select auth.uid()) = id) with check ((select auth.uid()) = id);

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, left(coalesce(new.raw_user_meta_data ->> 'display_name', ''), 80))
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

insert into public.profiles (id) select id from auth.users on conflict (id) do nothing;

-- 2. Songs, versions, checklists and settings ---------------------------------------------------

create table if not exists public.user_docs (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  path text not null check (char_length(path) between 1 and 300),
  data jsonb not null check (pg_column_size(data) < 400000),
  updated_at timestamptz not null default now(),
  primary key (user_id, path)
);
alter table public.user_docs enable row level security;
revoke all on public.user_docs from anon;
grant select, insert, update, delete on public.user_docs to authenticated;

drop policy if exists "Own docs: read" on public.user_docs;
create policy "Own docs: read" on public.user_docs
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "Own docs: add" on public.user_docs;
create policy "Own docs: add" on public.user_docs
  for insert to authenticated with check ((select auth.uid()) = user_id);
drop policy if exists "Own docs: change" on public.user_docs;
create policy "Own docs: change" on public.user_docs
  for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
drop policy if exists "Own docs: delete" on public.user_docs;
create policy "Own docs: delete" on public.user_docs
  for delete to authenticated using ((select auth.uid()) = user_id);

-- 3. Demo limit: 3 per song, or 3 per label for unlocked accounts -------------------------------

create or replace function public.live_demo_max(doc jsonb, per_label boolean)
returns integer language sql immutable set search_path = '' as $$
  select coalesce(max(c), 0)::integer from (
    select count(*) as c
    from jsonb_array_elements(case when jsonb_typeof(doc -> 'demos') = 'array' then doc -> 'demos' else '[]'::jsonb end) as d
    where d ->> 'deletedAt' is null
    group by case when per_label then lower(btrim(coalesce(d ->> 'label', 'Demo'))) else '' end
  ) s
$$;

create or replace function public.enforce_demo_limit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  per_label boolean;
  new_max integer;
  old_max integer;
begin
  if new.data ->> 'kind' is distinct from 'song' then return new; end if;
  select (p.per_label_unlocked and p.per_label_on) into per_label from public.profiles p where p.id = new.user_id;
  per_label := coalesce(per_label, false);
  new_max := public.live_demo_max(new.data, per_label);
  if new_max <= 3 then return new; end if;
  if tg_op = 'UPDATE' then
    old_max := public.live_demo_max(old.data, per_label);
  else
    select public.live_demo_max(u.data, per_label) into old_max
    from public.user_docs u where u.user_id = new.user_id and u.path = new.path;
  end if;
  if new_max <= coalesce(old_max, 0) then return new; end if;   -- songs already over the limit can still be edited
  raise exception 'Each song can keep at most 3 demos%', case when per_label then ' per label' else '' end;
end $$;
drop trigger if exists enforce_demo_limit on public.user_docs;
create trigger enforce_demo_limit before insert or update on public.user_docs
  for each row execute function public.enforce_demo_limit();

-- 4. Unlock code for "3 demos per label" --------------------------------------------------------

create table if not exists public.app_secrets (
  name text primary key,
  code_hash text not null
);
alter table public.app_secrets enable row level security;   -- no policies: nobody can read it through the app
revoke all on public.app_secrets from anon, authenticated;

create or replace function public.set_unlock_code(new_code text)
returns text language plpgsql security definer set search_path = '' as $$
begin
  if new_code is null or char_length(new_code) < 4 then raise exception 'Use at least 4 characters'; end if;
  insert into public.app_secrets (name, code_hash)
  values ('per_label', extensions.crypt(new_code, extensions.gen_salt('bf')))
  on conflict (name) do update set code_hash = excluded.code_hash;
  return 'Unlock code saved';
end $$;
revoke execute on function public.set_unlock_code(text) from public, anon, authenticated;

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
  update public.profiles set per_label_unlocked = true, unlock_attempts = 0 where id = uid;
  return true;
end $$;
revoke execute on function public.redeem_unlock_code(text) from public, anon;
grant execute on function public.redeem_unlock_code(text) to authenticated;

create or replace function public.set_per_label(turn_on boolean)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  update public.profiles set per_label_on = coalesce(turn_on, false)
  where id = auth.uid() and per_label_unlocked;
  return found;
end $$;
revoke execute on function public.set_per_label(boolean) from public, anon;
grant execute on function public.set_per_label(boolean) to authenticated;

-- 5. Deleting your own account -----------------------------------------------------------------

create or replace function public.delete_my_account()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  delete from auth.users where id = auth.uid();   -- profile and songs are removed with it
end $$;
revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- 6. Cover and profile photos -------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('covers', 'covers', false, 5242880, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = 5242880, allowed_mime_types = array['image/jpeg'];

drop policy if exists "Covers: read own" on storage.objects;
create policy "Covers: read own" on storage.objects for select to authenticated
  using (bucket_id = 'covers' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Covers: add own" on storage.objects;
create policy "Covers: add own" on storage.objects for insert to authenticated
  with check (bucket_id = 'covers' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Covers: replace own" on storage.objects;
create policy "Covers: replace own" on storage.objects for update to authenticated
  using (bucket_id = 'covers' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'covers' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "Covers: delete own" on storage.objects;
create policy "Covers: delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'covers' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- Done. Next, set your unlock code with a separate query (see SETUP-ACCOUNTS.md):
--   select public.set_unlock_code('your code here');
