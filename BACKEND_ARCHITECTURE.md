# JUFE CINEMA Backend Architecture

## Baseline and migration policy

The repository contains the X-Fly-Anyway airline application and its existing Supabase migrations. No JUFE CINEMA architecture plan or audit report was present during the initial audit. The airline migrations and seed data are retained unchanged; the cinema schema is introduced using new `cinema_*` tables so both systems can coexist during development. Cinema APIs must never read or write airline tables.

The browser uses the Supabase publishable key only. Server handlers use the cookie-aware authenticated client for user-scoped reads. Operations requiring guest access or atomic multi-row changes run in trusted server code and database functions after validating their inputs. The service role key is server-only.

## Phases

1. **Schema and contract (current):** add isolated cinema tables, constraints, indexes and RLS; document API payloads and status/error conventions.
2. **Read APIs and auth:** movie, genre, branch, auditorium/seat and showtime reads; profile provisioning and admin role checks.
3. **Seat holds and booking:** validated input, short-lived holds, database transaction for booking/seat allocation, idempotency and guest access credentials.
4. **Mock payment and tickets:** replay-safe payment transaction, ticket issuance only after successful payment, QR verification.
5. **Admin operations and hardening:** protected CRUD, auditing, rate limits and integration coverage.

Each phase is kept in focused migrations/modules. Existing customer UI, shared components and shared types are not part of this backend change.

## Data model

`cinema_profiles` and `cinema_admin_roles` are keyed by Supabase Auth user IDs. `cinema_movies` and `cinema_genres` connect through `cinema_movie_genres`. `cinema_branches` contain `cinema_auditoriums`, which contain stable `cinema_seats`. `cinema_showtimes` references one movie and auditorium. `cinema_bookings` has either an authenticated owner or guest contact and a random guest credential hash; `cinema_booking_seats` ties seats to a showtime and has a partial unique index on `(showtime_id, seat_id)` while `released_at` is null. `cinema_seat_holds` uniquely claims the same pair until expiration. `cinema_payments` records attempts with unique idempotency keys. `cinema_e_tickets` stores a per-ticket QR token hash.

Seat identity is auditorium-scoped. A seat may therefore be sold again in a different showtime, and cancellation can release a seat by setting `released_at` while retaining booking history. The database index on active booking seats is the final duplicate-sale guard. Phase 3 database functions lock the showtime row while acquiring holds or converting them to a booking, so seat checks, price calculation and writes share one transaction.

## API contract

All endpoints are under `/api/cinema/v1`. JSON errors use `{ "error": { "code": string, "message": string } }`. List endpoints return `{ "items": [...], "page": { "limit": number, "nextCursor": string | null } }`; detail endpoints return `{ "item": ... }`. IDs are UUIDs. Times are ISO 8601 UTC strings; monetary values are decimal strings with an ISO currency code.

| Method and path | Access | Contract |
| --- | --- | --- |
| `GET /movies` | Public; admin for non-published statuses | Filters: `q`, `genreId`, `status`, `limit`, `cursor`; published movies only by default. |
| `GET /movies/:id` | Public | Published movie detail and genre objects (`id`, `name`, `slug`). |
| `GET /genres` | Public | Active genres. |
| `GET /branches` | Public | Active branches. |
| `GET /branches/:id/auditoriums` | Public | Active auditoriums at a branch. |
| `GET /showtimes` | Public | Requires `movieId`, `branchId`, `date` (local calendar date in the branch timezone); includes auditorium and price. |
| `GET /showtimes/:id/seats` | Public | Seat layout plus availability; does not expose hold owners or booking identities. |
| `POST /seat-holds` | Guest or member | `{showtimeId, seatIds: UUID[]}` with 1–8 unique seats; server returns opaque `holdToken`, `holdId`, `expiresAt` (5 minutes), and held seats. |
| `DELETE /seat-holds/:id` | Hold owner | Requires `x-seat-hold-token`; idempotently releases all seats in the hold group. |
| `POST /bookings` | Guest or member | `{showtimeId, seatIds, holdToken, idempotencyKey, guest?: {name,email,phone}}`; server prices and validates seats. Returns booking and, for guests, the same opaque token as `guestAccessToken`. |
| `POST /bookings/:reference/payments` | Booking owner | `{idempotencyKey, method, mockOutcome?: "success" | "declined"}` plus `x-booking-access-token` for guests; successful payment issues one e-ticket per seat. |
| `GET /bookings/:reference` | Owner/admin | Member session or `x-booking-access-token` required; never reference-only access. |
| `GET /tickets/:id/qr` | Ticket owner/admin | Returns opaque QR token only after successful payment; guests pass `x-booking-access-token`. |
| `POST /tickets/verify` | Admin | `{token}`; checks token hash and returns `valid`, `used` or `invalid` without exposing customer data. |

Phase-specific route implementations may add fields, but must preserve these ownership and response guarantees. Admin write endpoints are reserved for Phase 5 and require a server-verified role.

## Security and transaction rules

RLS is enabled on every cinema table. Public read policies expose only active catalog data. Authenticated users can read their profile and bookings; admin reads and mutations require a row in `cinema_admin_roles`. Guest bookings and holds have no direct public table policy. Guest credentials and QR tokens are generated with cryptographic randomness, returned only at creation, and stored as hashes. Route handlers must not authorize based only on a booking UUID/reference. Booking, payment and ticket state changes must be atomic, idempotent and enforced by database constraints/functions.

## Initial audit findings

The current source still imports airline types and implements flight booking; there are no cinema endpoints, tests, architecture/audit documents or cinema schema. `@supabase/ssr`, `@supabase/supabase-js`, `zod` and Next.js Route Handlers are already available. The current service-role helper reads `SUPABASE_SERVICE_ROLE_KEY` only in server code and is not used by client components. `.env` and `.env.local` were not changed.

## Phase 2 implementation status

Read endpoints are implemented under `src/app/api/cinema/v1` for movies, genres, branches, branch auditoriums, showtimes and showtime seat availability. New Auth users receive a cinema profile through a database trigger; the server-side admin helper validates the session with `auth.getUser()` and checks `cinema_admin_roles` under RLS. Seat availability uses a security-definer function that returns only seat layout and a boolean availability flag. Showtimes interpret `date` in the branch's configured timezone.

## Phase 3 implementation status

Seat holds expire after five minutes and are limited to eight unique seats. RPCs serialize seat acquisition and booking conversion by locking the showtime row, validate auditorium membership and current availability, and calculate booking totals from the showtime price. Booking creation accepts an idempotency key; guest booking reads require a 256-bit opaque token whose SHA-256 hash is stored in the database. The token is sent in headers for booking reads and hold release.

## Phase 4 implementation status

Mock payment is serialized on the booking row and keyed by a unique idempotency key. A successful result confirms the booking and creates one e-ticket row per seat in the same transaction; a declined result cancels the booking and releases its seats. QR tokens are random and stored only as hashes. Ticket QR retrieval requires an owner credential and rotates the token; admin verification marks a ticket as used atomically so later scans return `used`.
