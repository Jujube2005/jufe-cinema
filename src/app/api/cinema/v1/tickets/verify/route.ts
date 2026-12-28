import { z } from "zod";
import { requireCinemaAdmin } from "@/lib/cinema/auth";
import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError } from "@/lib/cinema/http";
import { hashOpaqueToken } from "@/lib/cinema/tokens";

const payloadSchema = z.object({ token: z.string().regex(/^[0-9a-f]{64}$/i) });

export async function POST(request: Request) {
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return apiError("INVALID_JSON", "Request body must be valid JSON.", 400);
  }
  const parsed = payloadSchema.safeParse(body);
  if (!parsed.success) return apiError("INVALID_TOKEN", "QR token is invalid.", 400);

  try {
    const auth = await requireCinemaAdmin();
    if (!auth.ok) {
      return auth.status === 503
        ? databaseError()
        : apiError(auth.status === 401 ? "UNAUTHORIZED" : "FORBIDDEN", "Admin access is required.", auth.status);
    }
    const supabase = await createCinemaClient();
    const { data, error } = await supabase.rpc("cinema_verify_ticket", {
      p_qr_token_hash: hashOpaqueToken(parsed.data.token),
    });
    if (error) return databaseError();
    return Response.json(data);
  } catch {
    return databaseError();
  }
}
