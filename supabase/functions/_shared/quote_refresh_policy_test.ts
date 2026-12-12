import { equal } from "node:assert/strict";
import {
  deferHeartbeat,
  refreshFilter,
  unsupportedStock,
} from "./quote_refresh_policy.ts";
const at = "2026-12-11T06:30:00.000Z";
const close = { kind: "close" as const, checkedAt: at, date: "20261211" };
Deno.test("closed markets, intraday and missing close retries", () => {
  equal(refreshFilter({ KR: null, US: null }), "quote_market.eq.continuous");
  equal(
    refreshFilter({ KR: close, US: { ...close, kind: "intraday" } }),
    'quote_market.eq.continuous,and(quote_market.eq.KR,or(quote_checked_at.is.null,quote_checked_at.lt."2026-12-11T06:30:00.000Z")),quote_market.eq.US',
  );
});
Deno.test("do not send CN/HK equities to the domestic endpoint", () => {
  equal(unsupportedStock("주식", "CNY", "CN"), true);
  equal(unsupportedStock("주식", "HKD", "HK"), true);
  equal(unsupportedStock("주식", "KRW", "KRX"), false);
  equal(unsupportedStock("코인", "KRW", ""), false);
});
Deno.test("persist close, changes, first quote and periodic freshness", () => {
  const recent = "2026-12-11T06:20Z";
  equal(deferHeartbeat(10, 10, recent, at, null), true);
  equal(deferHeartbeat(10, 11, recent, at, null), false);
  equal(deferHeartbeat(10, 10, recent, at, close), false);
  equal(deferHeartbeat(10, 10, null, at, null), false);
  equal(deferHeartbeat(10, 10, "2026-12-11T06:15Z", at, null), false);
});
