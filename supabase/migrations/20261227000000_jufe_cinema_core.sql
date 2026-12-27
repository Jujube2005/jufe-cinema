-- JUFE CINEMA core schema. Kept separate from the retained X-Fly-Anyway schema.
create extension if not exists pgcrypto with schema extensions;

create table public.cinema_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text,
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.cinema_admin_roles (
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('admin', 'manager', 'staff')),
  created_at timestamptz not null default now(),
  primary key (user_id, role)
);

create table public.cinema_movies (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  synopsis text not null default '',
  poster_url text,
  backdrop_url text,
  duration_minutes integer not null check (duration_minutes > 0),
  rating text,
  release_date date,
  status text not null default 'draft' check (status in ('draft', 'published', 'archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index cinema_movies_published_idx on public.cinema_movies (release_date desc, id) where status = 'published';
create index cinema_movies_title_search_idx on public.cinema_movies using gin (to_tsvector('simple', title));

create table public.cinema_genres (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  slug text not null unique,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table public.cinema_movie_genres (
  movie_id uuid not null references public.cinema_movies(id) on delete cascade,
  genre_id uuid not null references public.cinema_genres(id) on delete restrict,
  primary key (movie_id, genre_id)
);
create index cinema_movie_genres_genre_idx on public.cinema_movie_genres (genre_id, movie_id);

create table public.cinema_branches (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  slug text not null unique,
  address text not null,
  city text not null,
  timezone text not null default 'Asia/Bangkok',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.cinema_auditoriums (
  id uuid primary key default gen_random_uuid(),
  branch_id uuid not null references public.cinema_branches(id) on delete restrict,
  name text not null,
  capacity integer not null check (capacity > 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (branch_id, name),
  unique (id, branch_id)
);
create index cinema_auditoriums_branch_idx on public.cinema_auditoriums (branch_id) where is_active;

create table public.cinema_seats (
  id uuid primary key default gen_random_uuid(),
  auditorium_id uuid not null references public.cinema_auditoriums(id) on delete cascade,
  row_label text not null,
  seat_number integer not null check (seat_number > 0),
  seat_type text not null default 'standard' check (seat_type in ('standard', 'premium', 'accessible', 'companion')),
  is_active boolean not null default true,
  unique (auditorium_id, row_label, seat_number),
  unique (id, auditorium_id)
);
create index cinema_seats_auditorium_idx on public.cinema_seats (auditorium_id, row_label, seat_number) where is_active;

create table public.cinema_showtimes (
  id uuid primary key default gen_random_uuid(),
  movie_id uuid not null references public.cinema_movies(id) on delete restrict,
  branch_id uuid not null references public.cinema_branches(id) on delete restrict,
  auditorium_id uuid not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  price numeric(10,2) not null check (price >= 0),
  currency text not null default 'THB' check (currency ~ '^[A-Z]{3}$'),
  status text not null default 'scheduled' check (status in ('scheduled', 'cancelled', 'completed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (auditorium_id, branch_id) references public.cinema_auditoriums(id, branch_id) on delete restrict,
  check (ends_at > starts_at),
  unique (id, auditorium_id)
);
create index cinema_showtimes_public_search_idx on public.cinema_showtimes (branch_id, starts_at, movie_id) where status = 'scheduled';
create index cinema_showtimes_movie_idx on public.cinema_showtimes (movie_id, starts_at) where status = 'scheduled';

create table public.cinema_bookings (
  id uuid primary key default gen_random_uuid(),
  reference text not null unique default ('JCF-' || upper(encode(extensions.gen_random_bytes(8), 'hex'))),
  user_id uuid references auth.users(id) on delete set null,
  guest_name text,
  guest_email text,
  guest_phone text,
  guest_access_token_hash text,
  idempotency_key uuid not null unique,
  status text not null default 'pending_payment' check (status in ('pending_payment', 'confirmed', 'cancelled', 'expired')),
  total_amount numeric(10,2) not null check (total_amount >= 0),
  currency text not null default 'THB' check (currency ~ '^[A-Z]{3}$'),
  hold_expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((user_id is not null and guest_name is null and guest_email is null and guest_access_token_hash is null)
      or (user_id is null and guest_name is not null and guest_email is not null and guest_access_token_hash is not null))
);
create index cinema_bookings_user_idx on public.cinema_bookings (user_id, created_at desc) where user_id is not null;
create index cinema_bookings_guest_hash_idx on public.cinema_bookings (guest_access_token_hash) where user_id is null;

create table public.cinema_booking_seats (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.cinema_bookings(id) on delete restrict,
  showtime_id uuid not null references public.cinema_showtimes(id) on delete restrict,
  seat_id uuid not null references public.cinema_seats(id) on delete restrict,
  unit_price numeric(10,2) not null check (unit_price >= 0),
  released_at timestamptz,
  created_at timestamptz not null default now(),
  unique (booking_id, seat_id)
);
create unique index cinema_booking_seats_active_unique on public.cinema_booking_seats (showtime_id, seat_id) where released_at is null;
create index cinema_booking_seats_booking_idx on public.cinema_booking_seats (booking_id);
create index cinema_booking_seats_showtime_idx on public.cinema_booking_seats (showtime_id, seat_id) where released_at is null;

create table public.cinema_seat_holds (
  id uuid primary key default gen_random_uuid(),
  showtime_id uuid not null references public.cinema_showtimes(id) on delete cascade,
  seat_id uuid not null references public.cinema_seats(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  hold_token_hash text not null,
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  unique (showtime_id, seat_id),
  check (expires_at > created_at)
);
create index cinema_seat_holds_expiry_idx on public.cinema_seat_holds (expires_at);
create index cinema_seat_holds_owner_idx on public.cinema_seat_holds (user_id, hold_token_hash);

create table public.cinema_payments (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.cinema_bookings(id) on delete restrict,
  idempotency_key uuid not null unique,
  amount numeric(10,2) not null check (amount >= 0),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  method text not null check (method in ('card', 'wallet', 'cash_simulated')),
  status text not null default 'pending' check (status in ('pending', 'succeeded', 'failed')),
  transaction_reference text unique default ('MOCK-' || upper(encode(extensions.gen_random_bytes(8), 'hex'))),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index cinema_payments_booking_idx on public.cinema_payments (booking_id, created_at desc);

create table public.cinema_e_tickets (
  id uuid primary key default gen_random_uuid(),
  booking_seat_id uuid not null unique references public.cinema_booking_seats(id) on delete restrict,
  qr_token_hash text not null unique,
  issued_at timestamptz not null default now(),
  verified_at timestamptz,
  verified_by uuid references auth.users(id) on delete set null
);
create index cinema_e_tickets_issued_idx on public.cinema_e_tickets (issued_at desc);

create or replace function public.cinema_is_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.cinema_admin_roles r
    where r.user_id = (select auth.uid()) and r.role in ('admin', 'manager', 'staff')
  );
$$;
revoke all on function public.cinema_is_admin() from public;
grant execute on function public.cinema_is_admin() to authenticated;

create or replace function public.cinema_validate_booking_seat()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.cinema_showtimes st
    join public.cinema_seats s on s.auditorium_id = st.auditorium_id
    where st.id = new.showtime_id and s.id = new.seat_id
  ) then
    raise exception using errcode = '23514', message = 'Seat does not belong to showtime auditorium';
  end if;
  return new;
end;
$$;
create trigger cinema_booking_seat_auditorium_check
before insert or update of showtime_id, seat_id on public.cinema_booking_seats
for each row execute function public.cinema_validate_booking_seat();

create or replace function public.cinema_validate_hold_seat()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.cinema_showtimes st
    join public.cinema_seats s on s.auditorium_id = st.auditorium_id
    where st.id = new.showtime_id and s.id = new.seat_id
  ) then
    raise exception using errcode = '23514', message = 'Seat does not belong to showtime auditorium';
  end if;
  return new;
end;
$$;
create trigger cinema_hold_seat_auditorium_check
before insert or update of showtime_id, seat_id on public.cinema_seat_holds
for each row execute function public.cinema_validate_hold_seat();

alter table public.cinema_profiles enable row level security;
alter table public.cinema_admin_roles enable row level security;
alter table public.cinema_movies enable row level security;
alter table public.cinema_genres enable row level security;
alter table public.cinema_movie_genres enable row level security;
alter table public.cinema_branches enable row level security;
alter table public.cinema_auditoriums enable row level security;
alter table public.cinema_seats enable row level security;
alter table public.cinema_showtimes enable row level security;
alter table public.cinema_bookings enable row level security;
alter table public.cinema_booking_seats enable row level security;
alter table public.cinema_seat_holds enable row level security;
alter table public.cinema_payments enable row level security;
alter table public.cinema_e_tickets enable row level security;

create policy cinema_profiles_read_self_or_admin on public.cinema_profiles for select to authenticated
using (user_id = (select auth.uid()) or (select public.cinema_is_admin()));
create policy cinema_profiles_update_self on public.cinema_profiles for update to authenticated
using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy cinema_admin_roles_read_self_or_admin on public.cinema_admin_roles for select to authenticated
using (user_id = (select auth.uid()) or (select public.cinema_is_admin()));

create policy cinema_movies_public_read on public.cinema_movies for select to anon, authenticated
using (status = 'published' or (select public.cinema_is_admin()));
create policy cinema_genres_public_read on public.cinema_genres for select to anon, authenticated
using (is_active or (select public.cinema_is_admin()));
create policy cinema_movie_genres_public_read on public.cinema_movie_genres for select to anon, authenticated
using (exists (select 1 from public.cinema_movies m where m.id = movie_id and (m.status = 'published' or (select public.cinema_is_admin()))));
create policy cinema_branches_public_read on public.cinema_branches for select to anon, authenticated
using (is_active or (select public.cinema_is_admin()));
create policy cinema_auditoriums_public_read on public.cinema_auditoriums for select to anon, authenticated
using ((is_active and exists (select 1 from public.cinema_branches b where b.id = branch_id and b.is_active)) or (select public.cinema_is_admin()));
create policy cinema_seats_public_read on public.cinema_seats for select to anon, authenticated
using ((is_active and exists (select 1 from public.cinema_auditoriums a where a.id = auditorium_id and a.is_active)) or (select public.cinema_is_admin()));
create policy cinema_showtimes_public_read on public.cinema_showtimes for select to anon, authenticated
using ((status = 'scheduled' and starts_at > now() and exists (select 1 from public.cinema_movies m where m.id = movie_id and m.status = 'published')) or (select public.cinema_is_admin()));

create policy cinema_bookings_read_owner_or_admin on public.cinema_bookings for select to authenticated
using (user_id = (select auth.uid()) or (select public.cinema_is_admin()));
create policy cinema_booking_seats_read_owner_or_admin on public.cinema_booking_seats for select to authenticated
using (exists (select 1 from public.cinema_bookings b where b.id = booking_id and (b.user_id = (select auth.uid()) or (select public.cinema_is_admin()))));
create policy cinema_payments_read_owner_or_admin on public.cinema_payments for select to authenticated
using (exists (select 1 from public.cinema_bookings b where b.id = booking_id and (b.user_id = (select auth.uid()) or (select public.cinema_is_admin()))));
create policy cinema_tickets_read_owner_or_admin on public.cinema_e_tickets for select to authenticated
using (exists (select 1 from public.cinema_booking_seats bs join public.cinema_bookings b on b.id = bs.booking_id where bs.id = booking_seat_id and (b.user_id = (select auth.uid()) or (select public.cinema_is_admin()))));

-- No anon/authenticated write policies exist for bookings, holds, payments or tickets.
-- Trusted server endpoints/database RPCs own those transitions and guest lookups.
