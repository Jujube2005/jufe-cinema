export function apiError(code: string, message: string, status: number) {
  return Response.json({ error: { code, message } }, { status });
}

export function databaseError() {
  return apiError("DATABASE_ERROR", "Cinema data is temporarily unavailable.", 503);
}

export function transactionError(message: string) {
  if (message.includes("Showtime unavailable")) return apiError("SHOWTIME_UNAVAILABLE", "This showtime is no longer available.", 404);
  if (message.includes("Seat selection is invalid") || message.includes("Invalid hold request")
      || message.includes("Invalid booking request") || message.includes("Guest contact")) {
    return apiError("INVALID_REQUEST", "The seat or booking details are invalid.", 400);
  }
  if (message.includes("unavailable") || message.includes("expired") || message.includes("already used")) {
    return apiError("SEAT_CONFLICT", "A selected seat or idempotency key is no longer available.", 409);
  }
  return databaseError();
}

export function getPageLimit(raw: string | null): number | null {
  if (raw === null) return 20;
  if (!/^\d+$/.test(raw)) return null;
  const value = Number(raw);
  return value >= 1 && value <= 100 ? value : null;
}

export function isUuid(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

export function listResponse<T>(rows: T[], limit: number, cursorFor: (row: T) => string) {
  const hasMore = rows.length > limit;
  const items = hasMore ? rows.slice(0, limit) : rows;
  return Response.json({
    items,
    page: { limit, nextCursor: hasMore && items.length ? cursorFor(items[items.length - 1]) : null },
  });
}

export function validDate(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(`${value}T00:00:00.000Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value;
}

export function zonedMidnightUtc(date: string, timezone: string): string {
  const [year, month, day] = date.split("-").map(Number);
  const target = Date.UTC(year, month - 1, day);
  const formatter = new Intl.DateTimeFormat("en-CA", {
    timeZone: timezone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hourCycle: "h23",
  });
  let guess = target;
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const parts = Object.fromEntries(formatter.formatToParts(new Date(guess)).map((part) => [part.type, part.value]));
    const represented = Date.UTC(
      Number(parts.year), Number(parts.month) - 1, Number(parts.day),
      Number(parts.hour), Number(parts.minute), Number(parts.second),
    );
    guess += target - represented;
  }
  return new Date(guess).toISOString();
}
