import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError, isUuid } from "@/lib/cinema/http";

export async function GET(_request: Request, context: { params: Promise<{ id: string }> }) {
  const { id } = await context.params;
  if (!isUuid(id)) return apiError("INVALID_ID", "Branch id must be a UUID.", 400);
  try {
    const supabase = await createCinemaClient();
    const { data, error } = await supabase.from("cinema_auditoriums")
      .select("id,branch_id,name,capacity").eq("branch_id", id).eq("is_active", true).order("name").limit(100);
    if (error) return databaseError();
    return Response.json({ items: data ?? [], page: { limit: 100, nextCursor: null } });
  } catch {
    return databaseError();
  }
}
