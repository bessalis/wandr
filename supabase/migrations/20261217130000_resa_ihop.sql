-- Ferð: resa ihop. Telefonen är originalet, det här är den gemensamma kopian.
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  name text not null default '' check (length(name) <= 80),
  created_at timestamptz not null default now()
);

-- Resan: ort, datum, fas och annat som gäller alla
create table public.trips (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users on delete cascade,
  data jsonb not null default '{}' check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 100000),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users on delete set null
);
create index on public.trips (owner_id);
create index on public.trips (updated_by);

-- Sällskapet. Väntande ser inget av resan.
create table public.trip_members (
  trip_id uuid not null references public.trips on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  role text not null default 'member' check (role in ('owner', 'member')),
  status text not null default 'pending' check (status in ('pending', 'active', 'removed')),
  name text not null default '' check (length(name) <= 80),
  email text not null default '',
  created_at timestamptz not null default now(),
  primary key (trip_id, user_id)
);
create index on public.trip_members (user_id);

-- Händelser och gemensamma checklistor, en rad var, så att två kan ändra samtidigt.
-- Packlistan hör inte hit.
create table public.trip_rows (
  trip_id uuid not null references public.trips on delete cascade,
  kind text not null check (kind in ('event', 'book', 'go')),
  id text not null check (length(id) between 1 and 64),
  data jsonb not null default '{}' check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 50000),
  deleted boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users on delete set null,
  primary key (trip_id, kind, id)
);
create index on public.trip_rows (trip_id, updated_at);
create index on public.trip_rows (updated_by);

create table public.hearts (
  trip_id uuid not null references public.trips on delete cascade,
  event_id text not null check (length(event_id) between 1 and 64),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  created_at timestamptz not null default now(),
  primary key (trip_id, event_id, user_id)
);
create index on public.hearts (user_id);

-- Eget: packlista, reflektioner, packminne och grundlista
create table public.private_data (
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  key text not null check (length(key) between 1 and 120),
  data jsonb not null default '{}' check (pg_column_size(data) < 200000),
  updated_at timestamptz not null default now(),
  primary key (user_id, key)
);

create table public.invites (
  token text primary key default replace(gen_random_uuid()::text, '-', ''),
  trip_id uuid not null references public.trips on delete cascade,
  created_by uuid not null default auth.uid() references auth.users on delete cascade,
  expires_at timestamptz not null default now() + interval '7 days'
);
create index on public.invites (trip_id);
create index on public.invites (created_by);

-- Vem är jag i den här resan?
create function private.is_member(t uuid) returns boolean language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.trip_members m where m.trip_id = t and m.user_id = (select auth.uid()) and m.status = 'active') $$;
create function private.is_owner(t uuid) returns boolean language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.trips x where x.id = t and x.owner_id = (select auth.uid())) $$;

-- Servern sätter tid och avsändare, aldrig telefonen
create function private.stamp() returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := clock_timestamp();
  if tg_table_name <> 'private_data' then new.updated_by := (select auth.uid()); end if;
  return new;
end $$;
create trigger stamp before insert or update of data on public.trips for each row execute function private.stamp();
create trigger stamp before insert or update of data, deleted on public.trip_rows for each row execute function private.stamp();
create trigger stamp before insert or update on public.private_data for each row execute function private.stamp();

create function private.add_owner() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.trip_members (trip_id, user_id, role, status, name, email)
  select new.id, new.owner_id, 'owner', 'active', coalesce((select p.name from public.profiles p where p.id = new.owner_id), ''), coalesce(u.email, '')
  from auth.users u where u.id = new.owner_id;
  return new;
end $$;
create trigger add_owner after insert on public.trips for each row execute function private.add_owner();

alter table public.profiles enable row level security;
alter table public.trips enable row level security;
alter table public.trip_members enable row level security;
alter table public.trip_rows enable row level security;
alter table public.hearts enable row level security;
alter table public.private_data enable row level security;
alter table public.invites enable row level security;

create policy "egen profil" on public.profiles for all to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

create policy "sällskapet ser resan" on public.trips for select to authenticated using (owner_id = (select auth.uid()) or private.is_member(id));
create policy "skapa egen resa" on public.trips for insert to authenticated with check (owner_id = (select auth.uid()));
create policy "sällskapet ändrar resan" on public.trips for update to authenticated using (private.is_member(id)) with check (private.is_member(id));
create policy "bara den som skapade tar bort" on public.trips for delete to authenticated using (owner_id = (select auth.uid()));

create policy "sällskapet ser varandra, skaparen ser väntande" on public.trip_members for select to authenticated
  using (user_id = (select auth.uid()) or private.is_owner(trip_id) or (status = 'active' and private.is_member(trip_id)));
create policy "skaparen släpper in och tar bort" on public.trip_members for update to authenticated
  using (role <> 'owner' and private.is_owner(trip_id)) with check (role <> 'owner' and private.is_owner(trip_id));
create policy "lämna själv" on public.trip_members for delete to authenticated
  using (user_id = (select auth.uid()) and role <> 'owner' and status <> 'removed');

create policy "sällskapet ser rader" on public.trip_rows for select to authenticated using (private.is_member(trip_id));
create policy "sällskapet lägger till rader" on public.trip_rows for insert to authenticated with check (private.is_member(trip_id));
create policy "sällskapet ändrar rader" on public.trip_rows for update to authenticated using (private.is_member(trip_id)) with check (private.is_member(trip_id));

create policy "sällskapet ser hjärtan" on public.hearts for select to authenticated using (private.is_member(trip_id));
create policy "ge eget hjärta" on public.hearts for insert to authenticated with check (user_id = (select auth.uid()) and private.is_member(trip_id));
create policy "ta bort eget hjärta" on public.hearts for delete to authenticated using (user_id = (select auth.uid()));

create policy "bara mitt" on public.private_data for all to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

create policy "skaparen ser länkar" on public.invites for select to authenticated using (private.is_owner(trip_id));
create policy "skaparen gör länkar" on public.invites for insert to authenticated with check (created_by = (select auth.uid()) and private.is_owner(trip_id));
create policy "skaparen stänger länkar" on public.invites for delete to authenticated using (private.is_owner(trip_id));

-- Rättigheter: inget för den som inte är inloggad, och bara de kolumner som får ändras
revoke all on all tables in schema public from anon, authenticated;
grant select, insert, update, delete on public.profiles, public.private_data to authenticated;
grant select, delete on public.trips, public.trip_members, public.hearts, public.invites to authenticated;
grant insert (id, data) on public.trips to authenticated;
grant update (data) on public.trips to authenticated;
grant update (status) on public.trip_members to authenticated;
grant select on public.trip_rows to authenticated;
grant insert (trip_id, kind, id, data, deleted) on public.trip_rows to authenticated;
grant update (trip_id, kind, id, data, deleted) on public.trip_rows to authenticated;
grant insert (trip_id, event_id) on public.hearts to authenticated;
grant insert (trip_id) on public.invites to authenticated;

-- Inbjudan: länken visar bara ort och vem som bjuder in
create function public.invite_info(invite text) returns table (dest text, inviter text) language sql stable security definer set search_path = '' as $$
  select coalesce(t.data->>'dest', ''), coalesce(p.name, '')
  from public.invites i join public.trips t on t.id = i.trip_id left join public.profiles p on p.id = i.created_by
  where i.token = invite and i.expires_at > now()
$$;
create function public.join_trip(invite text, display_name text) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid; s text; me uuid := auth.uid();
begin
  if me is null then raise exception 'Logga in först'; end if;
  select i.trip_id into t from public.invites i where i.token = invite and i.expires_at > now();
  if t is null then raise exception 'Länken gäller inte längre'; end if;
  insert into public.trip_members (trip_id, user_id, name, email)
  select t, me, left(trim(coalesce(display_name, '')), 80), coalesce(u.email, '') from auth.users u where u.id = me
  on conflict (trip_id, user_id) do nothing;
  select m.status into s from public.trip_members m where m.trip_id = t and m.user_id = me;
  return s;
end $$;

revoke execute on all functions in schema public, private from public, anon, authenticated;
grant execute on function private.is_member(uuid), private.is_owner(uuid) to authenticated;
grant execute on function public.invite_info(text) to anon, authenticated;
grant execute on function public.join_trip(text, text) to authenticated;
