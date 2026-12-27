-- Phase 2: profile provisioning and a narrow public seat availability RPC.
-- Public RLS policies call this helper; anon receives only a false result without auth.uid().
grant execute on function public.cinema_is_admin() to anon;

create or replace function public.cinema_provision_profile()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  insert into public.cinema_profiles (user_id, display_name)
  values (
    new.id,
    left(nullif(btrim(coalesce(new.raw_user_meta_data ->> 'display_name', '')), ''), 120)
  )
  on conflict (user_id) do nothing;
  return new;
end;
$$;

drop trigger if exists cinema_auth_user_profile on auth.users;
create trigger cinema_auth_user_profile
after insert on auth.users
for each row execute function public.cinema_provision_profile();

insert into public.cinema_profiles (user_id, display_name)
select u.id, left(nullif(btrim(coalesce(u.raw_user_meta_data ->> 'display_name', '')), ''), 120)
from auth.users u
on conflict (user_id) do nothing;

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
    (bs.id is null and h.id is null) as is_available
  from public.cinema_showtimes st
  join public.cinema_movies m on m.id = st.movie_id and m.status = 'published'
  join public.cinema_branches b on b.id = st.branch_id and b.is_active
  join public.cinema_auditoriums a on a.id = st.auditorium_id and a.is_active
  join public.cinema_seats s on s.auditorium_id = st.auditorium_id and s.is_active
  left join public.cinema_booking_seats bs
    on bs.showtime_id = st.id and bs.seat_id = s.id and bs.released_at is null
  left join public.cinema_seat_holds h
    on h.showtime_id = st.id and h.seat_id = s.id and h.expires_at > statement_timestamp()
  where st.id = p_showtime_id
    and st.status = 'scheduled'
    and st.starts_at > statement_timestamp()
  order by s.row_label, s.seat_number;
$$;
revoke all on function public.cinema_showtime_seat_availability(uuid) from public;
grant execute on function public.cinema_showtime_seat_availability(uuid) to anon, authenticated;
