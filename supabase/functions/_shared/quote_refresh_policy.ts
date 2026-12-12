import type { Market, StockQuotePlan } from "./market_sessions.ts";

// Filter before pagination. A failed close stays eligible until it succeeds.
export function refreshFilter(plans: Record<Market, StockQuotePlan | null>) {
  const filters = ["quote_market.eq.continuous"];
  for (const market of ["KR", "US"] as const) {
    const plan = plans[market];
    if (!plan) continue;
    const match = "quote_market.eq." + market;
    filters.push(
      plan.kind === "intraday"
        ? match
        : `and(${match},or(quote_checked_at.is.null,quote_checked_at.lt."${plan.checkedAt}"))`,
    );
  }
  return filters.join(",");
}

// The domestic endpoint cannot safely resolve foreign tickers.
export function unsupportedStock(
  type: string,
  currency: string,
  exchange: string,
) {
  return type === "주식" && (currency === "CNY" || currency === "HKD" ||
    exchange === "CN" || exchange === "HK");
}

export function deferHeartbeat(
  current: number | null,
  price: number,
  last: string | null,
  at: string,
  plan: StockQuotePlan | null,
) {
  if (plan?.kind === "close" || current !== price || !last) return false;
  const elapsed = Date.parse(at) - Date.parse(last);
  // Allow one minute of jitter on the third five-minute cron tick.
  return elapsed >= 0 && elapsed < 14 * 60_000;
}
