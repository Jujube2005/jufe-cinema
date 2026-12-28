import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, isUuid } from "@/lib/cinema/http";
import { hashOpaqueToken, isOpaqueToken } from "@/lib/cinema/tokens";

export async function DELETE(request: Request, context: { params: Promise<{ id: string }> }) {
  const { id } = await context.params;
  const holdToken = request.headers.get("x-seat-hold-token") ?? "";
  if (!isUuid(id) || !isOpaqueToken(holdToken)) {
    return apiError("INVALID_REQUEST", "A valid hold id and x-seat-hold-token are required.", 400);
  }
  try {
    const supabase = await createCinemaClient();
    const { error } = await supabase.rpc("cinema_release_seat_holds", {
      p_hold_id: id,
      p_hold_token_hash: hashOpaqueToken(holdToken),
    });
    if (error) return databaseError();
    return new Response(null, { status: 204 });
  } catch {
    return databaseError();
  }
}
