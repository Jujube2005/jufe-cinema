import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, isUuid } from "@/lib/cinema/http";

export async function GET(_request: Request, context: { params: Promise<{ id: string }> }) {
  const { id } = await context.params;
  if (!isUuid(id)) return apiError("INVALID_ID", "Showtime id must be a UUID.", 400);
  try {
    const supabase = await createCinemaClient();
    const { data, error } = await supabase.rpc("cinema_showtime_seat_availability", { p_showtime_id: id });
    if (error) return databaseError();
    if (!data?.length) return apiError("NOT_FOUND", "Showtime was not found or is not bookable.", 404);
    return Response.json({ items: data.map((seat: {
      seat_id: string;
      row_label: string;
      seat_number: number;
      seat_type: string;
      is_available: boolean;
    }) => ({
      id: seat.seat_id,
      rowLabel: seat.row_label,
      seatNumber: seat.seat_number,
      seatType: seat.seat_type,
      isAvailable: seat.is_available,
    })), page: { limit: data.length, nextCursor: null } });
  } catch {
    return databaseError();
  }
}
