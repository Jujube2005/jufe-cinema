import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, isUuid } from "@/lib/cinema/http";

export async function GET(_request: Request, context: { params: Promise<{ id: string }> }) {
  const { id } = await context.params;
  if (!isUuid(id)) return apiError("INVALID_ID", "Movie id must be a UUID.", 400);
  try {
    const supabase = await createCinemaClient();
    const { data: movie, error } = await supabase.from("cinema_movies")
      .select("id,title,synopsis,poster_url,backdrop_url,duration_minutes,rating,release_date,status")
      .eq("id", id).eq("status", "published").maybeSingle();
    if (error) return databaseError();
    if (!movie) return apiError("NOT_FOUND", "Movie was not found.", 404);
    const { data: genres, error: genreError } = await supabase.from("cinema_movie_genres")
      .select("genre_id,cinema_genres(id,name,slug)").eq("movie_id", id);
    if (genreError) return databaseError();
    return Response.json({ item: {
      id: movie.id,
      title: movie.title,
      synopsis: movie.synopsis,
      posterUrl: movie.poster_url,
      backdropUrl: movie.backdrop_url,
      durationMinutes: movie.duration_minutes,
      rating: movie.rating,
      releaseDate: movie.release_date,
      genres: (genres ?? []).map((row) => row.cinema_genres).flat().filter(Boolean),
    } });
  } catch {
    return databaseError();
  }
}
