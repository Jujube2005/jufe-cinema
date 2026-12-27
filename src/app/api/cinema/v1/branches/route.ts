import { createCinemaClient } from "@/lib/cinema/client";
import { databaseError } from "@/lib/cinema/http";

export async function GET() {
  try {
    const supabase = await createCinemaClient();
    const { data, error } = await supabase.from("cinema_branches")
      .select("id,name,slug,address,city,timezone").eq("is_active", true).order("name").limit(100);
    if (error) return databaseError();
    return Response.json({ items: data ?? [], page: { limit: 100, nextCursor: null } });
  } catch {
    return databaseError();
  }
}
