import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, isUuid } from "@/lib/cinema/http";
import { hashOpaqueToken, isOpaqueToken } from "@/lib/cinema/tokens";

export async function GET(request: Request, context: { params: Promise<{ id: string }> }) {
  const { id } = await context.params;
  if (!isUuid(id)) return apiError("NOT_FOUND", "Ticket was not found.", 404);
  const accessToken = request.headers.get("x-booking-access-token");
  if (accessToken && !isOpaqueToken(accessToken)) return apiError("UNAUTHORIZED", "Booking access is invalid.", 401);
  try {
    const supabase = await createCinemaClient();
    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError && authError.name !== "AuthSessionMissingError") return databaseError();
    if (!user && !accessToken) return apiError("UNAUTHORIZED", "Booking access credentials are required.", 401);
    const { data, error } = await supabase.rpc("cinema_get_ticket_qr", {
      p_ticket_id: id,
      p_guest_access_token_hash: accessToken ? hashOpaqueToken(accessToken) : null,
    });
    if (error) return databaseError();
    const result = data as { error?: { code: string } } | null;
    if (!result) return apiError("NOT_FOUND", "Ticket was not found.", 404);
    if (result.error?.code === "TICKET_ALREADY_USED") {
      return apiError("TICKET_ALREADY_USED", "This ticket has already been verified.", 409);
    }
    return Response.json(result);
  } catch {
    return databaseError();
  }
}
