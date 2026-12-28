import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError } from "@/lib/cinema/http";
import { hashOpaqueToken, isOpaqueToken } from "@/lib/cinema/tokens";

export async function GET(request: Request, context: { params: Promise<{ reference: string }> }) {
  const { reference } = await context.params;
  if (!/^JCF-[0-9A-F]{16}$/i.test(reference)) return apiError("NOT_FOUND", "Booking was not found.", 404);
  const accessToken = request.headers.get("x-booking-access-token");
  if (accessToken && !isOpaqueToken(accessToken)) return apiError("UNAUTHORIZED", "Booking access is invalid.", 401);

  try {
    const supabase = await createCinemaClient();
    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError && authError.name !== "AuthSessionMissingError") return databaseError();
    if (!user && !accessToken) return apiError("UNAUTHORIZED", "Booking access credentials are required.", 401);
    const { data, error } = await supabase.rpc("cinema_get_booking", {
      p_reference: reference,
      p_guest_access_token_hash: accessToken ? hashOpaqueToken(accessToken) : null,
    });
    if (error) return databaseError();
    if (!data) return apiError("NOT_FOUND", "Booking was not found.", 404);
    return Response.json(data);
  } catch {
    return databaseError();
  }
}
