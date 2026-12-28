-- Phase 3: serialize seat claims per showtime and make booking conversion atomic.

create or replace function public.cinema_acquire_seat_holds(
  p_showtime_id uuid,
  p_seat_ids uuid[],
  p_hold_token_hash text
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_auditorium_id uuid;
  v_starts_at timestamptz;
  v_expires_at timestamptz;
  v_count integer;
  v_now timestamptz;
begin
  if p_hold_token_hash is null
     or p_hold_token_hash !~ '^[0-9a-f]{64}$'
     or p_seat_ids is null
     or cardinality(p_seat_ids) < 1
     or cardinality(p_seat_ids) > 8
     or (select count(distinct requested.seat_id) from unnest(p_seat_ids) as requested(seat_id)) <> cardinality(p_seat_ids) then
    raise exception using errcode = '22023', message = 'Invalid hold request';
  end if;

  select st.auditorium_id, st.starts_at into v_auditorium_id, v_starts_at
  from public.cinema_showtimes st
  join public.cinema_movies m on m.id = st.movie_id and m.status = 'published'
  join public.cinema_branches b on b.id = st.branch_id and b.is_active
  join public.cinema_auditoriums a on a.id = st.auditorium_id and a.is_active
  where st.id = p_showtime_id and st.status = 'scheduled'
  for update of st;
  if not found then
    raise exception using errcode = 'P0002', message = 'Showtime unavailable';
  end if;
  v_now := clock_timestamp();
  if v_starts_at <= v_now then
    raise exception using errcode = 'P0002', message = 'Showtime unavailable';
  end if;

  with expired_bookings as (
    update public.cinema_bookings b
    set status = 'expired', updated_at = v_now
    where b.status = 'pending_payment'
      and b.hold_expires_at <= v_now
      and exists (
        select 1 from public.cinema_booking_seats bs
        where bs.booking_id = b.id and bs.showtime_id = p_showtime_id and bs.released_at is null
      )
    returning b.id
  )
  update public.cinema_booking_seats bs
  set released_at = v_now
  where bs.booking_id in (select id from expired_bookings)
    and bs.showtime_id = p_showtime_id and bs.released_at is null;

  delete from public.cinema_seat_holds h
  where h.showtime_id = p_showtime_id and h.expires_at <= v_now;

  select count(*) into v_count
  from public.cinema_seats s
  where s.id = any(p_seat_ids) and s.auditorium_id = v_auditorium_id and s.is_active;
  if v_count <> cardinality(p_seat_ids) then
    raise exception using errcode = '22023', message = 'Seat selection is invalid';
  end if;

  if exists (
    select 1 from public.cinema_booking_seats bs
    where bs.showtime_id = p_showtime_id and bs.seat_id = any(p_seat_ids) and bs.released_at is null
  ) or exists (
    select 1 from public.cinema_seat_holds h
    where h.showtime_id = p_showtime_id and h.seat_id = any(p_seat_ids) and h.expires_at > v_now
  ) then
    raise exception using errcode = '23P01', message = 'One or more seats are unavailable';
  end if;

  v_expires_at := v_now + interval '5 minutes';
  insert into public.cinema_seat_holds (showtime_id, seat_id, user_id, hold_token_hash, expires_at)
  select p_showtime_id, requested.seat_id, (select auth.uid()), p_hold_token_hash, v_expires_at
  from unnest(p_seat_ids) as requested(seat_id);

  return jsonb_build_object(
    'holdId', (select h.id from public.cinema_seat_holds h where h.showtime_id = p_showtime_id and h.hold_token_hash = p_hold_token_hash limit 1),
    'showtimeId', p_showtime_id,
    'seatIds', to_jsonb(p_seat_ids),
    'expiresAt', v_expires_at
  );
end;
$$;

-- Expired pending bookings become available to reads immediately, before a new hold sweeps them.
create or replace function public.cinema_showtime_seat_availability(p_showtime_id uuid)
returns table (
  seat_id uuid,
  row_label text,
  seat_number integer,
  seat_type text,
  is_available boolean
)
language sql stable security definer
set search_path = ''
as $$
  select s.id, s.row_label, s.seat_number, s.seat_type,
    (b.id is null and h.id is null) as is_available
  from public.cinema_showtimes st
  join public.cinema_movies m on m.id = st.movie_id and m.status = 'published'
  join public.cinema_branches br on br.id = st.branch_id and br.is_active
  join public.cinema_auditoriums a on a.id = st.auditorium_id and a.is_active
  join public.cinema_seats s on s.auditorium_id = st.auditorium_id and s.is_active
  left join public.cinema_booking_seats bs
    on bs.showtime_id = st.id and bs.seat_id = s.id and bs.released_at is null
  left join public.cinema_bookings b
    on b.id = bs.booking_id and (
      b.status = 'confirmed'
      or (b.status = 'pending_payment' and b.hold_expires_at > statement_timestamp())
    )
  left join public.cinema_seat_holds h
    on h.showtime_id = st.id and h.seat_id = s.id and h.expires_at > statement_timestamp()
  where st.id = p_showtime_id and st.status = 'scheduled' and st.starts_at > statement_timestamp()
  order by s.row_label, s.seat_number;
$$;
revoke all on function public.cinema_showtime_seat_availability(uuid) from public;
grant execute on function public.cinema_showtime_seat_availability(uuid) to anon, authenticated;
revoke all on function public.cinema_acquire_seat_holds(uuid, uuid[], text) from public;
grant execute on function public.cinema_acquire_seat_holds(uuid, uuid[], text) to anon, authenticated;

create or replace function public.cinema_release_seat_holds(p_hold_id uuid, p_hold_token_hash text)
returns boolean
language plpgsql security definer
set search_path = ''
as $$
declare
  v_showtime_id uuid;
  v_user_id uuid;
  v_deleted integer;
begin
  if p_hold_token_hash is null or p_hold_token_hash !~ '^[0-9a-f]{64}$' then return false; end if;
  select h.showtime_id, h.user_id into v_showtime_id, v_user_id
  from public.cinema_seat_holds h
  where h.id = p_hold_id and h.hold_token_hash = p_hold_token_hash;
  if not found or v_user_id is distinct from (select auth.uid()) then return false; end if;

  perform 1 from public.cinema_showtimes st where st.id = v_showtime_id for update;
  delete from public.cinema_seat_holds h
  where h.showtime_id = v_showtime_id
    and h.hold_token_hash = p_hold_token_hash
    and h.user_id is not distinct from (select auth.uid());
  get diagnostics v_deleted = row_count;
  return v_deleted > 0;
end;
$$;
revoke all on function public.cinema_release_seat_holds(uuid, text) from public;
grant execute on function public.cinema_release_seat_holds(uuid, text) to anon, authenticated;

create or replace function public.cinema_booking_response(p_booking_id uuid)
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select jsonb_build_object('item', jsonb_build_object(
    'id', b.id,
    'reference', b.reference,
    'status', b.status,
    'totalAmount', b.total_amount::text,
    'currency', b.currency,
    'createdAt', b.created_at,
    'holdExpiresAt', b.hold_expires_at,
    'guest', case when b.user_id is null then jsonb_build_object(
      'name', b.guest_name, 'email', b.guest_email, 'phone', b.guest_phone
    ) else null end,
    'showtime', (
      select jsonb_build_object(
        'id', st.id, 'startsAt', st.starts_at, 'endsAt', st.ends_at,
        'movieTitle', m.title, 'branchName', br.name, 'auditoriumName', a.name
      )
      from public.cinema_booking_seats bs
      join public.cinema_showtimes st on st.id = bs.showtime_id
      join public.cinema_movies m on m.id = st.movie_id
      join public.cinema_branches br on br.id = st.branch_id
      join public.cinema_auditoriums a on a.id = st.auditorium_id
      where bs.booking_id = b.id limit 1
    ),
    'seats', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', s.id, 'rowLabel', s.row_label, 'seatNumber', s.seat_number,
        'unitPrice', bs.unit_price::text
      ) order by s.row_label, s.seat_number)
      from public.cinema_booking_seats bs
      join public.cinema_seats s on s.id = bs.seat_id
      where bs.booking_id = b.id
    ), '[]'::jsonb)
  ))
  from public.cinema_bookings b where b.id = p_booking_id;
$$;
revoke all on function public.cinema_booking_response(uuid) from public;

create or replace function public.cinema_create_booking(
  p_showtime_id uuid,
  p_seat_ids uuid[],
  p_hold_token_hash text,
  p_idempotency_key uuid,
  p_guest_access_token_hash text default null,
  p_guest_name text default null,
  p_guest_email text default null,
  p_guest_phone text default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_booking public.cinema_bookings%rowtype;
  v_auditorium_id uuid;
  v_starts_at timestamptz;
  v_price numeric(10,2);
  v_currency text;
  v_now timestamptz;
  v_expiry timestamptz;
  v_count integer;
  v_expected uuid[];
  v_actual uuid[];
  v_owned boolean;
  v_replayed boolean := false;
begin
  if p_hold_token_hash is null
     or p_hold_token_hash !~ '^[0-9a-f]{64}$'
     or p_idempotency_key is null
     or p_seat_ids is null
     or cardinality(p_seat_ids) < 1
     or cardinality(p_seat_ids) > 8
     or (select count(distinct requested.seat_id) from unnest(p_seat_ids) as requested(seat_id)) <> cardinality(p_seat_ids) then
    raise exception using errcode = '22023', message = 'Invalid booking request';
  end if;
  if v_user_id is null and (
    p_guest_access_token_hash is distinct from p_hold_token_hash
    or nullif(btrim(p_guest_name), '') is null
    or nullif(btrim(p_guest_email), '') is null
  ) then
    raise exception using errcode = '22023', message = 'Guest contact and access credential are required';
  elsif v_user_id is not null and p_guest_access_token_hash is not null then
    raise exception using errcode = '22023', message = 'Guest contact is not allowed for a member booking';
  end if;

  select * into v_booking from public.cinema_bookings b where b.idempotency_key = p_idempotency_key;
  if found then
    v_owned := (v_user_id is not null and v_booking.user_id = v_user_id and v_booking.guest_access_token_hash is null)
      or (v_user_id is null and v_booking.user_id is null and v_booking.guest_access_token_hash = p_guest_access_token_hash);
    select coalesce(array_agg(bs.seat_id order by bs.seat_id), '{}'::uuid[]) into v_actual
    from public.cinema_booking_seats bs where bs.booking_id = v_booking.id and bs.showtime_id = p_showtime_id;
    select coalesce(array_agg(seat_id order by seat_id), '{}'::uuid[]) into v_expected
    from unnest(p_seat_ids) as requested(seat_id);
    if not v_owned or v_actual is distinct from v_expected then
      raise exception using errcode = '22023', message = 'Idempotency key was already used';
    end if;
    v_replayed := true;
    return (public.cinema_booking_response(v_booking.id) || jsonb_build_object('replayed', v_replayed));
  end if;

  select st.auditorium_id, st.starts_at, st.price, st.currency
  into v_auditorium_id, v_starts_at, v_price, v_currency
  from public.cinema_showtimes st
  join public.cinema_movies m on m.id = st.movie_id and m.status = 'published'
  join public.cinema_branches br on br.id = st.branch_id and br.is_active
  join public.cinema_auditoriums a on a.id = st.auditorium_id and a.is_active
  where st.id = p_showtime_id and st.status = 'scheduled'
  for update of st;
  if not found then
    raise exception using errcode = 'P0002', message = 'Showtime unavailable';
  end if;
  v_now := clock_timestamp();
  if v_starts_at <= v_now then
    raise exception using errcode = 'P0002', message = 'Showtime unavailable';
  end if;

  delete from public.cinema_seat_holds h
  where h.showtime_id = p_showtime_id and h.expires_at <= v_now;
  select count(*), min(h.expires_at) into v_count, v_expiry
  from public.cinema_seat_holds h
  join public.cinema_seats s on s.id = h.seat_id and s.auditorium_id = v_auditorium_id and s.is_active
  where h.showtime_id = p_showtime_id
    and h.seat_id = any(p_seat_ids)
    and h.hold_token_hash = p_hold_token_hash
    and h.user_id is not distinct from v_user_id
    and h.expires_at > v_now;
  if v_count <> cardinality(p_seat_ids) then
    raise exception using errcode = '23P01', message = 'Seat hold is missing or expired';
  end if;

  insert into public.cinema_bookings (
    user_id, guest_name, guest_email, guest_phone, guest_access_token_hash,
    idempotency_key, total_amount, currency, hold_expires_at
  ) values (
    v_user_id,
    case when v_user_id is null then left(btrim(p_guest_name), 120) else null end,
    case when v_user_id is null then lower(btrim(p_guest_email)) else null end,
    case when v_user_id is null then nullif(left(btrim(coalesce(p_guest_phone, '')), 32), '') else null end,
    case when v_user_id is null then p_guest_access_token_hash else null end,
    p_idempotency_key,
    v_price * cardinality(p_seat_ids),
    v_currency,
    v_expiry
  ) on conflict (idempotency_key) do nothing returning * into v_booking;

  if not found then
    select * into v_booking from public.cinema_bookings b where b.idempotency_key = p_idempotency_key;
    v_owned := (v_user_id is not null and v_booking.user_id = v_user_id)
      or (v_user_id is null and v_booking.user_id is null and v_booking.guest_access_token_hash = p_guest_access_token_hash);
    select coalesce(array_agg(bs.seat_id order by bs.seat_id), '{}'::uuid[]) into v_actual
    from public.cinema_booking_seats bs where bs.booking_id = v_booking.id and bs.showtime_id = p_showtime_id;
    select coalesce(array_agg(seat_id order by seat_id), '{}'::uuid[]) into v_expected
    from unnest(p_seat_ids) as requested(seat_id);
    if not v_owned or v_actual is distinct from v_expected then
      raise exception using errcode = '22023', message = 'Idempotency key was already used';
    end if;
    return (public.cinema_booking_response(v_booking.id) || jsonb_build_object('replayed', true));
  end if;

  insert into public.cinema_booking_seats (booking_id, showtime_id, seat_id, unit_price)
  select v_booking.id, p_showtime_id, requested.seat_id, v_price
  from unnest(p_seat_ids) as requested(seat_id);
  delete from public.cinema_seat_holds h
  where h.showtime_id = p_showtime_id and h.hold_token_hash = p_hold_token_hash
    and h.user_id is not distinct from v_user_id;

  return (public.cinema_booking_response(v_booking.id) || jsonb_build_object('replayed', false));
end;
$$;
revoke all on function public.cinema_create_booking(uuid, uuid[], text, uuid, text, text, text, text) from public;
grant execute on function public.cinema_create_booking(uuid, uuid[], text, uuid, text, text, text, text) to anon, authenticated;

create or replace function public.cinema_get_booking(p_reference text, p_guest_access_token_hash text default null)
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select public.cinema_booking_response(b.id)
  from public.cinema_bookings b
  where b.reference = p_reference
    and (
      b.user_id = (select auth.uid())
      or (b.user_id is null and p_guest_access_token_hash is not null and b.guest_access_token_hash = p_guest_access_token_hash)
      or (select public.cinema_is_admin())
    );
$$;
revoke all on function public.cinema_get_booking(text, text) from public;
grant execute on function public.cinema_get_booking(text, text) to anon, authenticated;
