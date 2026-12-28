import { z } from "zod";
import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, transactionError } from "@/lib/cinema/http";
import { createOpaqueToken, hashOpaqueToken } from "@/lib/cinema/tokens";

const payloadSchema = z.object({
  showtimeId: z.uuid(),
  seatIds: z.array(z.uuid()).min(1).max(8).refine((ids) => new Set(ids).size === ids.length),
});

export async function POST(request: Request) {
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return apiError("INVALID_JSON", "Request body must be valid JSON.", 400);
  }
  const parsed = payloadSchema.safeParse(body);
  if (!parsed.success) return apiError("INVALID_REQUEST", "showtimeId and 1–8 unique seatIds are required.", 400);

  const holdToken = createOpaqueToken();
  try {
    const supabase = await createCinemaClient();
    const { data, error } = await supabase.rpc("cinema_acquire_seat_holds", {
      p_showtime_id: parsed.data.showtimeId,
      p_seat_ids: parsed.data.seatIds,
      p_hold_token_hash: hashOpaqueToken(holdToken),
    });
    if (error) return transactionError(error.message);
    const result = data as { holdId: string; showtimeId: string; seatIds: string[]; expiresAt: string };
    return Response.json({ item: { ...result, holdToken } }, { status: 201 });
  } catch {
    return databaseError();
  }
}
