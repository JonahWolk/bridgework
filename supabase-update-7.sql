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
