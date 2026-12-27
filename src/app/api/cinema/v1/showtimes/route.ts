import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, getPageLimit, isUuid, listResponse, validDate, zonedMidnightUtc } from "@/lib/cinema/http";

export async function GET(request: Request) {
  const url = new URL(request.url);
  const movieId = url.searchParams.get("movieId");
  const branchId = url.searchParams.get("branchId");
  const date = url.searchParams.get("date");
  const limit = getPageLimit(url.searchParams.get("limit"));
  const cursor = url.searchParams.get("cursor");
  if (!movieId || !isUuid(movieId) || !branchId || !isUuid(branchId) || !date || !validDate(date)
      || limit === null || (cursor !== null && !isUuid(cursor))) {
    return apiError("INVALID_QUERY", "movieId, branchId, date, or pagination is invalid.", 400);
  }
  try {
    const supabase = await createCinemaClient();
    const { data: branch, error: branchError } = await supabase.from("cinema_branches")
      .select("timezone").eq("id", branchId).eq("is_active", true).maybeSingle();
    if (branchError) return databaseError();
    if (!branch) return apiError("NOT_FOUND", "Branch was not found.", 404);
    let start: string;
    let end: string;
    try {
      start = zonedMidnightUtc(date, branch.timezone);
      const [year, month, day] = date.split("-").map(Number);
      const nextDay = new Date(Date.UTC(year, month - 1, day + 1)).toISOString().slice(0, 10);
      end = zonedMidnightUtc(nextDay, branch.timezone);
    } catch {
      return apiError("INVALID_BRANCH_TIMEZONE", "Branch timezone is invalid.", 500);
    }
    let query = supabase.from("cinema_showtimes")
      .select("id,movie_id,branch_id,auditorium_id,starts_at,ends_at,price,currency,cinema_auditoriums(name)")
      .eq("movie_id", movieId).eq("branch_id", branchId).eq("status", "scheduled")
      .gte("starts_at", start).lt("starts_at", end).order("id").limit(limit + 1);
    if (cursor) query = query.gt("id", cursor);
    const { data, error } = await query;
    if (error) return databaseError();
    const items = (data ?? []).map((showtime) => ({
      id: showtime.id,
      movieId: showtime.movie_id,
      branchId: showtime.branch_id,
      auditoriumId: showtime.auditorium_id,
      auditoriumName: showtime.cinema_auditoriums?.[0]?.name ?? null,
      startsAt: showtime.starts_at,
      endsAt: showtime.ends_at,
      price: String(showtime.price),
      currency: showtime.currency,
    }));
    return listResponse(items, limit, (item) => item.id);
  } catch {
    return databaseError();
  }
}
