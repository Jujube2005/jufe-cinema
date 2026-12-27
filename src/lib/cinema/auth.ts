import { createCinemaClient } from "@/lib/cinema/client";

export async function requireCinemaAdmin() {
  const supabase = await createCinemaClient();
  const { data: { user }, error: authError } = await supabase.auth.getUser();
  if (authError || !user) return { ok: false as const, status: 401 as const };

  const { data: roles, error } = await supabase
    .from("cinema_admin_roles")
    .select("role")
    .eq("user_id", user.id)
    .limit(1);

  if (error) return { ok: false as const, status: 503 as const };
  if (!roles?.length) return { ok: false as const, status: 403 as const };
  return { ok: true as const, supabase, user };
}
