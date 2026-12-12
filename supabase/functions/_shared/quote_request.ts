import { isCoinMarketMode } from "./coinone_market_data.ts";
import { isMarketDetailMode } from "./kis_market_details.ts";

export async function parseQuoteRequest(req: Request, trustedCron: boolean) {
  if (req.method !== "POST") {
    return Response.json({ ok: false, error: "method_not_allowed" }, {
      status: 405,
      headers: { Allow: "POST" },
    });
  }
  const body = await req.json().catch(() => null);
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return Response.json({ ok: false, error: "invalid_body" }, { status: 400 });
  }
  if (trustedCron && Object.keys(body).length === 0) return { mode: "refresh" };
  if (
    body.mode === "read" || isMarketDetailMode(body.mode) ||
    isCoinMarketMode(body.mode) ||
    (body.mode === "refresh" && trustedCron)
  ) return body as Record<string, unknown>;
  return Response.json({ ok: false, error: "invalid_mode" }, { status: 400 });
}
