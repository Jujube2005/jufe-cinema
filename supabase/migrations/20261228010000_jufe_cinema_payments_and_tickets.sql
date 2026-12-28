-- Phase 4: mock payment state transitions and e-ticket/QR verification.

create or replace function public.cinema_payment_response(p_payment_id uuid, p_replayed boolean)
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'item', jsonb_build_object(
      'id', p.id,
      'bookingId', p.booking_id,
      'status', p.status,
      'amount', p.amount::text,
      'currency', p.currency,
      'method', p.method,
      'transactionReference', p.transaction_reference,
      'createdAt', p.created_at,
      'tickets', coalesce((
        select jsonb_agg(jsonb_build_object('id', t.id, 'bookingSeatId', t.booking_seat_id) order by t.id)
        from public.cinema_e_tickets t
        join public.cinema_booking_seats bs on bs.id = t.booking_seat_id
        where bs.booking_id = p.booking_id
      ), '[]'::jsonb)
    ),
    'replayed', p_replayed
  )
  from public.cinema_payments p where p.id = p_payment_id;
$$;
revoke all on function public.cinema_payment_response(uuid, boolean) from public;

create or replace function public.cinema_process_mock_payment(
  p_reference text,
  p_idempotency_key uuid,
  p_method text,
  p_outcome text,
  p_guest_access_token_hash text default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_booking public.cinema_bookings%rowtype;
  v_payment public.cinema_payments%rowtype;
  v_payment_id uuid;
  v_payment_status text;
  v_now timestamptz;
begin
  if p_idempotency_key is null
     or p_method is null
     or p_method not in ('card', 'wallet', 'cash_simulated')
     or p_outcome is null
     or p_outcome not in ('success', 'declined')
     or (p_guest_access_token_hash is not null and p_guest_access_token_hash !~ '^[0-9a-f]{64}$') then
    raise exception using errcode = '22023', message = 'Invalid mock payment request';
  end if;

  select b.* into v_booking
  from public.cinema_bookings b
  where b.reference = p_reference
  for update;
  if not found then
    return jsonb_build_object('error', jsonb_build_object('code', 'NOT_FOUND'));
  end if;
  v_now := clock_timestamp();
  if not (
    (v_user_id is not null and v_booking.user_id = v_user_id)
    or (v_user_id is null and v_booking.user_id is null
      and p_guest_access_token_hash is not null
      and v_booking.guest_access_token_hash = p_guest_access_token_hash)
  ) then
    return jsonb_build_object('error', jsonb_build_object('code', 'NOT_FOUND'));
  end if;

  select p.* into v_payment from public.cinema_payments p where p.idempotency_key = p_idempotency_key;
  if found then
    if v_payment.booking_id <> v_booking.id or v_payment.method <> p_method
       or (v_payment.status = 'succeeded') is distinct from (p_outcome = 'success') then
      return jsonb_build_object('error', jsonb_build_object('code', 'IDEMPOTENCY_KEY_REUSED'));
    end if;
    return public.cinema_payment_response(v_payment.id, true);
  end if;

  if v_booking.status = 'confirmed' then
    select p.id into v_payment_id from public.cinema_payments p
    where p.booking_id = v_booking.id and p.status = 'succeeded'
    order by p.created_at limit 1;
    if v_payment_id is not null then
      return public.cinema_payment_response(v_payment_id, true);
    end if;
    return jsonb_build_object('error', jsonb_build_object('code', 'BOOKING_CLOSED'));
  end if;
  if v_booking.status <> 'pending_payment' then
    return jsonb_build_object('error', jsonb_build_object('code', 'BOOKING_CLOSED'));
  end if;
  if v_booking.hold_expires_at <= v_now then
    update public.cinema_bookings b set status = 'expired', updated_at = v_now where b.id = v_booking.id;
    update public.cinema_booking_seats bs set released_at = v_now
    where bs.booking_id = v_booking.id and bs.released_at is null;
    return jsonb_build_object('error', jsonb_build_object('code', 'BOOKING_EXPIRED'));
  end if;

  v_payment_status := case when p_outcome = 'success' then 'succeeded' else 'failed' end;
  insert into public.cinema_payments (booking_id, idempotency_key, amount, currency, method, status)
  values (v_booking.id, p_idempotency_key, v_booking.total_amount, v_booking.currency, p_method, v_payment_status)
  on conflict (idempotency_key) do nothing
  returning id into v_payment_id;

  if v_payment_id is null then
    select p.* into v_payment from public.cinema_payments p where p.idempotency_key = p_idempotency_key;
    if v_payment.booking_id <> v_booking.id or v_payment.method <> p_method
       or (v_payment.status = 'succeeded') is distinct from (p_outcome = 'success') then
      return jsonb_build_object('error', jsonb_build_object('code', 'IDEMPOTENCY_KEY_REUSED'));
    end if;
    return public.cinema_payment_response(v_payment.id, true);
  end if;

  if p_outcome = 'success' then
    update public.cinema_bookings b set status = 'confirmed', updated_at = v_now where b.id = v_booking.id;
    insert into public.cinema_e_tickets (booking_seat_id, qr_token_hash)
    select bs.id,
      encode(extensions.digest(
        convert_to(encode(extensions.gen_random_bytes(32), 'hex'), 'UTF8'), 'sha256'
      ), 'hex')
    from public.cinema_booking_seats bs
    where bs.booking_id = v_booking.id and bs.released_at is null
    on conflict (booking_seat_id) do nothing;
  else
    update public.cinema_bookings b set status = 'cancelled', updated_at = v_now where b.id = v_booking.id;
    update public.cinema_booking_seats bs set released_at = v_now
    where bs.booking_id = v_booking.id and bs.released_at is null;
  end if;

  return public.cinema_payment_response(v_payment_id, false);
end;
$$;
revoke all on function public.cinema_process_mock_payment(text, uuid, text, text, text) from public;
grant execute on function public.cinema_process_mock_payment(text, uuid, text, text, text) to anon, authenticated;

create or replace function public.cinema_get_ticket_qr(p_ticket_id uuid, p_guest_access_token_hash text default null)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_ticket public.cinema_e_tickets%rowtype;
  v_reference text;
  v_row_label text;
  v_seat_number integer;
  v_token text;
begin
  select t, b.reference, s.row_label, s.seat_number
  into v_ticket, v_reference, v_row_label, v_seat_number
  from public.cinema_e_tickets t
  join public.cinema_booking_seats bs on bs.id = t.booking_seat_id
  join public.cinema_bookings b on b.id = bs.booking_id
  join public.cinema_seats s on s.id = bs.seat_id
  where t.id = p_ticket_id
    and b.status = 'confirmed'
    and exists (select 1 from public.cinema_payments p where p.booking_id = b.id and p.status = 'succeeded')
    and (
      b.user_id = (select auth.uid())
      or (b.user_id is null and p_guest_access_token_hash is not null
        and b.guest_access_token_hash = p_guest_access_token_hash)
      or (select public.cinema_is_admin())
    )
  for update of t;
  if not found then return null; end if;
  if v_ticket.verified_at is not null then
    return jsonb_build_object('error', jsonb_build_object('code', 'TICKET_ALREADY_USED'));
  end if;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  update public.cinema_e_tickets t
  set qr_token_hash = encode(extensions.digest(convert_to(v_token, 'UTF8'), 'sha256'), 'hex')
  where t.id = v_ticket.id;
  return jsonb_build_object('item', jsonb_build_object(
    'ticketId', v_ticket.id,
    'bookingReference', v_reference,
    'token', v_token,
    'seat', jsonb_build_object('rowLabel', v_row_label, 'seatNumber', v_seat_number)
  ));
end;
$$;
revoke all on function public.cinema_get_ticket_qr(uuid, text) from public;
grant execute on function public.cinema_get_ticket_qr(uuid, text) to anon, authenticated;

create or replace function public.cinema_verify_ticket(p_qr_token_hash text)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_ticket_id uuid;
  v_verified_at timestamptz;
begin
  if not (select public.cinema_is_admin()) then
    return jsonb_build_object('status', 'invalid');
  end if;
  if p_qr_token_hash is null or p_qr_token_hash !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('status', 'invalid');
  end if;

  select t.id, t.verified_at into v_ticket_id, v_verified_at
  from public.cinema_e_tickets t
  join public.cinema_booking_seats bs on bs.id = t.booking_seat_id
  join public.cinema_bookings b on b.id = bs.booking_id and b.status = 'confirmed'
  join public.cinema_payments p on p.booking_id = b.id and p.status = 'succeeded'
  where t.qr_token_hash = p_qr_token_hash
  for update of t;
  if not found then return jsonb_build_object('status', 'invalid'); end if;
  if v_verified_at is not null then return jsonb_build_object('status', 'used'); end if;

  update public.cinema_e_tickets t
  set verified_at = clock_timestamp(), verified_by = (select auth.uid())
  where t.id = v_ticket_id;
  return jsonb_build_object('status', 'valid');
end;
$$;
revoke all on function public.cinema_verify_ticket(text) from public;
grant execute on function public.cinema_verify_ticket(text) to authenticated;
