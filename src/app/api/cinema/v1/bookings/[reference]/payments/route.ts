import { z } from "zod";
import { createCinemaClient } from "@/lib/cinema/client";
import { apiError, databaseError } from "@/lib/cinema/http";
import { hashOpaqueToken, isOpaqueToken } from "@/lib/cinema/tokens";

const payloadSchema = z.object({
  idempotencyKey: z.uuid(),
  method: z.enum(["card", "wallet", "cash_simulated"]),
  mockOutcome: z.enum(["success", "declined"]).default("success"),
});

function paymentError(code: string) {
  if (code === "NOT_FOUND") return apiError("NOT_FOUND", "Booking was not found.", 404);
  if (code === "BOOKING_EXPIRED") return apiError("BOOKING_EXPIRED", "The seat hold expired before payment.", 409);
  if (code === "BOOKING_CLOSED") return apiError("BOOKING_CLOSED", "This booking can no longer be paid.", 409);
  if (code === "IDEMPOTENCY_KEY_REUSED") return apiError("IDEMPOTENCY_KEY_REUSED", "Payment idempotency key was already used.", 409);
  return databaseError();
}

export async function POST(request: Request, context: { params: Promise<{ reference: string }> }) {
  const { reference } = await context.params;
  if (!/^JCF-[0-9A-F]{16}$/i.test(reference)) return apiError("NOT_FOUND", "Booking was not found.", 404);
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return apiError("INVALID_JSON", "Request body must be valid JSON.", 400);
  }
  const parsed = payloadSchema.safeParse(body);
  if (!parsed.success) return apiError("INVALID_PAYMENT", "Payment details are invalid.", 400);

  const accessToken = request.headers.get("x-booking-access-token");
  if (accessToken && !isOpaqueToken(accessToken)) return apiError("UNAUTHORIZED", "Booking access is invalid.", 401);
  try {
    const supabase = await createCinemaClient();
    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError && authError.name !== "AuthSessionMissingError") return databaseError();
    if (!user && !accessToken) return apiError("UNAUTHORIZED", "Booking access credentials are required.", 401);
    const { data, error } = await supabase.rpc("cinema_process_mock_payment", {
      p_reference: reference,
      p_idempotency_key: parsed.data.idempotencyKey,
      p_method: parsed.data.method,
      p_outcome: parsed.data.mockOutcome,
      p_guest_access_token_hash: accessToken ? hashOpaqueToken(accessToken) : null,
    });
    if (error) return databaseError();
    const result = data as {
      error?: { code: string };
      item?: { status: "succeeded" | "failed" };
      replayed?: boolean;
    };
    if (result.error) return paymentError(result.error.code);
    return Response.json(result, { status: result.item?.status === "failed" ? 402 : result.replayed ? 200 : 201 });
  } catch {
    return databaseError();
  }
}
