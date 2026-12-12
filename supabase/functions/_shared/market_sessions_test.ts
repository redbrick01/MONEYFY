import { deepStrictEqual, equal } from "node:assert/strict";
import { stockQuotePlan } from "./market_sessions.ts";

Deno.test("a missed close can be recovered later on the same trading date", () => {
  const close = "2026-11-30T06:30:00.000Z";
  const plan = { kind: "close", date: "20261130", checkedAt: close };
  equal(stockQuotePlan("KR", new Date("2026-11-30T06:32Z")), null);
  deepStrictEqual(stockQuotePlan("KR", new Date("2026-11-30T06:35Z")), plan);
  deepStrictEqual(stockQuotePlan("KR", new Date("2026-11-30T11:30:14Z")), plan);
  equal(stockQuotePlan("KR", new Date("2026-11-30T11:35Z")), null);
  equal(stockQuotePlan("KR", new Date("2026-12-01T23:00Z")), null);
  equal(stockQuotePlan("KR", new Date("2026-12-05T03:00Z")), null);
});

Deno.test("a late US retry keeps the early close on the exchange's local date", () => {
  deepStrictEqual(stockQuotePlan("US", new Date("2026-11-28T01:00Z")), {
    kind: "close",
    date: "20261127",
    checkedAt: "2026-11-27T18:00:00.000Z",
  });
});
