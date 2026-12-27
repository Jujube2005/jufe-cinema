import { z } from "zod";
import { requireCinemaAdmin } from "@/lib/cinema/auth";
import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, getPageLimit, isUuid, listResponse } from "@/lib/cinema/http";

const querySchema = z.object({
  q: z.string().trim().max(100).optional(),
  genreId: z.string().optional(),
  status: z.enum(["published", "draft", "archived"]).default("published"),
});

export async function GET(request: Request) {
  const url = new URL(request.url);
  const params = querySchema.safeParse({
    q: url.searchParams.get("q") ?? undefined,
    genreId: url.searchParams.get("genreId") ?? undefined,
    status: url.searchParams.get("status") ?? undefined,
  });
  const limit = getPageLimit(url.searchParams.get("limit"));
  const cursor = url.searchParams.get("cursor");
  if (!params.success || limit === null || (cursor !== null && !isUuid(cursor))) {
    return apiError("INVALID_QUERY", "Movie filters or pagination are invalid.", 400);
  }
  if (params.data.genreId && !isUuid(params.data.genreId)) {
    return apiError("INVALID_QUERY", "genreId must be a UUID.", 400);
  }
  if (params.data.status !== "published") {
    try {
      const auth = await requireCinemaAdmin();
      if (!auth.ok) {
        return auth.status === 503
          ? databaseError()
          : apiError(auth.status === 401 ? "UNAUTHORIZED" : "FORBIDDEN", "Admin access is required for unpublished movies.", auth.status);
      }
    } catch {
      return databaseError();
    }
  }

  try {
    const supabase = await createCinemaClient();
    const movieFields = "id,title,synopsis,poster_url,backdrop_url,duration_minutes,rating,release_date,status";
    let query = supabase.from("cinema_movies").select(movieFields)
      .eq("status", params.data.status).order("id", { ascending: false }).limit(limit + 1);
    if (params.data.q) query = query.ilike("title", `%${params.data.q.replace(/[%,_]/g, "\\$&")}%`);
    if (cursor) query = query.lt("id", cursor);
    if (params.data.genreId) {
      const { data: genreRows, error: genreError } = await supabase.from("cinema_movie_genres")
        .select("movie_id").eq("genre_id", params.data.genreId).limit(5000);
      if (genreError) return databaseError();
      const movieIds = genreRows?.map((row) => row.movie_id) ?? [];
      if (!movieIds.length) return listResponse([], limit, (row: { id: string }) => row.id);
      query = query.in("id", movieIds);
    }
    const { data, error } = await query;
    if (error) return databaseError();
    const items = (data ?? []).map((movie) => ({
      id: movie.id,
      title: movie.title,
      synopsis: movie.synopsis,
      posterUrl: movie.poster_url,
      backdropUrl: movie.backdrop_url,
      durationMinutes: movie.duration_minutes,
      rating: movie.rating,
      releaseDate: movie.release_date,
      status: movie.status,
    }));
    return listResponse(items, limit, (item) => item.id);
  } catch {
    return databaseError();
  }
}
