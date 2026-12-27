import type { SupabaseClient } from "@supabase/supabase-js";
import { createClient } from "@/lib/supabase/server";

/** The legacy generated type covers the retained airline schema only. */
export async function createCinemaClient(): Promise<SupabaseClient> {
  return (await createClient()) as unknown as SupabaseClient;
}
