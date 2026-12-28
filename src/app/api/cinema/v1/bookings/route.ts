import { z } from "zod";
import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, transactionError } from "@/lib/cinema/http";
import { hashOpaqueToken } from "@/lib/cinema/tokens";

const payloadSchema = z.object({
  showtimeId: z.uuid(),
  seatIds: z.array(z.uuid()).min(1).max(8).refine((ids) => new Set(ids).size === ids.length),
  holdToken: z.string().regex(/^[A-Za-z0-9_-]{43}$/),
  idempotencyKey: z.uuid(),
  guest: z.object({
    name: z.string().trim().min(1).max(120),
    email: z.email().trim().max(254),
    phone: z.string().trim().max(32).optional(),
  }).optional(),
});

export async function POST(request: Request) {
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return apiError("INVALID_JSON", "Request body must be valid JSON.", 400);
  }
  const parsed = payloadSchema.safeParse(body);
  if (!parsed.success) return apiError("INVALID_REQUEST", "Booking details are invalid.", 400);

  try {
    const supabase = await createCinemaClient();
    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError && authError.name !== "AuthSessionMissingError") return databaseError();
    if ((user && parsed.data.guest) || (!user && !parsed.data.guest)) {
      return apiError("INVALID_BOOKING_OWNER", "Provide guest contact details only for a guest booking.", 400);
    }

    const holdHash = hashOpaqueToken(parsed.data.holdToken);
    const { data, error } = await supabase.rpc("cinema_create_booking", {
      p_showtime_id: parsed.data.showtimeId,
      p_seat_ids: parsed.data.seatIds,
      p_hold_token_hash: holdHash,
      p_idempotency_key: parsed.data.idempotencyKey,
      p_guest_access_token_hash: user ? null : holdHash,
      p_guest_name: parsed.data.guest?.name ?? null,
      p_guest_email: parsed.data.guest?.email.toLowerCase() ?? null,
      p_guest_phone: parsed.data.guest?.phone ?? null,
    });
    if (error) return transactionError(error.message);
    const result = data as { item: { reference: string }; replayed: boolean };
    return Response.json({
      ...result,
      ...(!user ? { guestAccessToken: parsed.data.holdToken } : {}),
    }, { status: result.replayed ? 200 : 201 });
  } catch {
    return databaseError();
  }
}
