import assert from "node:assert/strict";
import { rebuildBuySnapshot, type ReplayJob } from "./snapshot_buy_replay.ts";

const asset = { asset_id: 1, asset_client_id: "a", asset_title: "증권" };
const amounts = {
  total_purchase_amount: 1000000,
  total_valuation_amount: 1000000,
  profit_amount: 0,
  profit_rate: 0,
};
const account = {
  ...asset,
  cash_account_id: 2,
  cash_account_client_id: "c",
  cash_account_name: "예수금",
  balance: 1000000,
  currency_code: "KRW",
  note: "",
};
const buy = {
  ...account,
  cash_account_id: 0,
  balance: 0,
  asset_type: "주식",
  exchange: "",
  holding_id: 3,
  holding_client_id: "h",
  holding_name: "ETF",
  holding_symbol: "487230",
  quantity: 31,
  cost: 31 * 18980,
};
const settlement = {
  ...buy,
  holding_id: 0,
  cash_account_id: 2,
  quantity: 0,
  cost: 0,
  balance: -buy.cost,
};
const job: ReplayJob = {
  snapshot_id: 1,
  revision: "",
  snapshot_date: "2026-08-26",
  legs: [buy, settlement],
  original: {
    exchange_rate: 1300,
    items: [{ ...asset, ...amounts, holding_count: 1 }],
    cash: [account],
    holdings: [],
  },
};

Deno.test("late purchase uses each day's close and settlement exactly once", async () => {
  for (
    const [date, price] of [["2026-08-26", 19145], [
      "2026-08-27",
      19885,
    ]] as const
  ) {
    const input = { ...job, snapshot_date: date };
    const close = async (_leg: unknown, day: string) => {
      assert.equal(day, date);
      return price;
    };
    const day = await rebuildBuySnapshot(input, close);
    assert.equal(day.holdings[0].quantity, 31);
    assert.equal(day.holdings[0].total_valuation_amount, 31 * price);
    assert.equal(day.cash[0].balance, 1000000 - buy.cost);
    assert.equal(day.header.total_purchase_amount, 1000000);
    assert.equal(day.header.profit_amount, 31 * (price - 18980));
    assert.equal(day.items[0].holding_count, 2);
    assert.deepEqual(await rebuildBuySnapshot(input, close), day);
  }
  assert.equal(
    (await rebuildBuySnapshot({ ...job, legs: [] }, async () => 0)).cash[0]
      .balance,
    1000000,
  );
});
Deno.test("existing holding uses captured price and USD settlement uses captured FX", async () => {
  const original = {
    ...job.original,
    holdings: [{
      ...buy,
      ...amounts,
      quantity: 10,
      currency_code: "USD",
      total_purchase_amount: 100000,
      total_valuation_amount: 130000,
    }],
    cash: [{ ...account, currency_code: "USD", balance: 1000 }],
  };
  const legs = [{ ...buy, currency_code: "USD", quantity: 1, cost: 11700 }, {
    ...settlement,
    currency_code: "USD",
    balance: -9,
  }];
  const day = await rebuildBuySnapshot({ ...job, original, legs }, async () => {
    throw Error("unexpected price request");
  });
  assert.equal(day.holdings[0].total_valuation_amount, 143000);
  assert.equal(day.header.total_purchase_amount, 1400000);
  assert.equal(day.cash[0].balance, 991);
});
Deno.test("missing close leaves captured rows intact", async () => {
  const baseline = structuredClone(job.original);
  await assert.rejects(
    rebuildBuySnapshot(job, async () => 0),
    /Missing historical close/,
  );
  assert.deepEqual(job.original, baseline);
});
