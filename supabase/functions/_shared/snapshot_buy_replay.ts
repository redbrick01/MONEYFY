// Monetary amounts in snapshots are KRW. Cash balances and market quotes are
// in the instrument's currency. Only convert these at the captured day's FX.
type Asset = { asset_id: number; asset_client_id: string; asset_title: string };
type Totals = {
  total_purchase_amount: number;
  total_valuation_amount: number;
  profit_amount: number;
  profit_rate: number;
};
type Holding = Asset & Totals & {
  holding_id: number;
  holding_client_id: string;
  holding_name: string;
  holding_symbol: string;
  quantity: number;
  currency_code: string;
};
type Cash = Asset & {
  cash_account_id: number;
  cash_account_client_id: string;
  cash_account_name: string;
  balance: number;
  currency_code: string;
  note: string;
};
type Item = Asset & Totals & { holding_count: number };
type Leg =
  & Asset
  & Pick<
    Holding,
    | "holding_id"
    | "holding_client_id"
    | "holding_name"
    | "holding_symbol"
    | "currency_code"
    | "quantity"
  >
  & Pick<
    Cash,
    | "cash_account_id"
    | "cash_account_client_id"
    | "cash_account_name"
    | "note"
    | "balance"
  >
  & { asset_type: string; exchange: string; cost: number };
type Original = {
  items: Item[];
  holdings: Holding[];
  cash: Cash[];
  exchange_rate: number;
};
export type ReplayJob = {
  original: Original;
  legs: Leg[];
  snapshot_date: string;
  revision: string;
  snapshot_id: number;
};
type Close = (leg: Leg, date: string) => Promise<number>;

function totals(cost: number, value: number): Totals {
  return {
    total_purchase_amount: cost,
    total_valuation_amount: value,
    profit_amount: value - cost,
    profit_rate: cost === 0 ? 0 : (value - cost) / cost * 100,
  };
}

export async function rebuildBuySnapshot(job: ReplayJob, close: Close) {
  const { items, holdings, cash, exchange_rate } = structuredClone(
    job.original,
  );
  const touched = new Set<number>();
  function fx(currency: string) {
    if (currency === "KRW") return 1;
    if (currency === "USD" && exchange_rate > 0) return exchange_rate;
    throw new Error("Missing historical exchange rate");
  }
  for (const leg of job.legs) {
    let item = items.find((i) => i.asset_id === leg.asset_id);
    if (!item) {
      item = {
        asset_id: leg.asset_id,
        asset_title: leg.asset_title,
        asset_client_id: leg.asset_client_id,
        holding_count: 0,
        ...totals(0, 0),
      };
      items.push(item);
    }
    const asset = {
      asset_id: item.asset_id,
      asset_client_id: item.asset_client_id,
      asset_title: item.asset_title,
    };
    touched.add(item.asset_id);
    if (leg.holding_id) {
      const holding = holdings.find((h) => h.holding_id === leg.holding_id);
      const unitValue =
        holding && holding.quantity > 0 && holding.total_valuation_amount > 0
          ? holding.total_valuation_amount / holding.quantity
          : await close(leg, job.snapshot_date) * fx(leg.currency_code);
      if (!(unitValue > 0 && Number.isFinite(unitValue))) {
        throw new Error("Missing historical close");
      }
      const quantity = (holding?.quantity ?? 0) + leg.quantity;
      const amounts = totals(
        (holding?.total_purchase_amount ?? 0) + leg.cost,
        quantity * unitValue,
      );
      if (holding) Object.assign(holding, amounts, { quantity });
      else {holdings.push({
          ...asset,
          ...amounts,
          quantity,
          currency_code: leg.currency_code,
          holding_id: leg.holding_id,
          holding_client_id: leg.holding_client_id,
          holding_name: leg.holding_name,
          holding_symbol: leg.holding_symbol,
        });}
    }
    if (leg.cash_account_id) {
      const account = cash.find((c) =>
        c.cash_account_id === leg.cash_account_id
      );
      if (account) account.balance += leg.balance;
      else {cash.push({
          ...asset,
          cash_account_id: leg.cash_account_id,
          cash_account_client_id: leg.cash_account_client_id,
          cash_account_name: leg.cash_account_name,
          balance: leg.balance,
          currency_code: leg.currency_code,
          note: leg.note ?? "",
        });}
    }
  }
  for (const item of items.filter((i) => touched.has(i.asset_id))) {
    const positions = holdings.filter((h) => h.asset_id === item.asset_id);
    const accounts = cash.filter((c) => c.asset_id === item.asset_id);
    const balance = accounts.reduce(
      (sum, c) => sum + c.balance * fx(c.currency_code),
      0,
    );
    Object.assign(
      item,
      totals(
        positions.reduce((s, h) => s + h.total_purchase_amount, balance),
        positions.reduce((s, h) => s + h.total_valuation_amount, balance),
      ),
      { holding_count: positions.length + accounts.length },
    );
  }
  const header = {
    exchange_rate,
    ...totals(
      items.reduce((s, i) => s + i.total_purchase_amount, 0),
      items.reduce((s, i) => s + i.total_valuation_amount, 0),
    ),
  };
  return { header, items, holdings, cash };
}

type Rpc = {
  rpc(
    name: string,
    args: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: { message: string } | null }>;
};

export async function replaySnapshotBuys(
  client: Rpc,
  user: string,
  authorization: string,
) {
  const { data, error } = await client.rpc("pending_snapshot_buys", {
    p_user_id: user,
  });
  if (error) throw new Error(error.message);
  type Quote = { day: string; price: number };
  const cache = new Map<string, Promise<Quote[]>>();
  const compact = (ms: number) =>
    new Date(ms).toISOString().slice(0, 10).replaceAll("-", "");
  async function loadMonth(leg: Leg, date: string) {
    const coin = leg.asset_type === "코인";
    const month = new Date(date.slice(0, 7) + "-01T00:00:00Z");
    const day = 86400000;
    const from = month.getTime() - 14 * day;
    month.setUTCMonth(month.getUTCMonth() + 1);
    const latest = Math.floor(Date.now() / day) * day - (coin ? day : 0);
    const through = Math.min(month.getTime() - day, latest);
    const body = coin
      ? {
        mode: "coin_daily_closes",
        quote: leg.currency_code,
        from: String(from),
        through: String(through),
      }
      : {
        mode: "daily_closes",
        exchange: leg.currency_code === "USD" ? leg.exchange : undefined,
        from: compact(from),
        through: compact(through),
      };
    const response = await fetch(
      Deno.env.get("SUPABASE_URL") + "/functions/v1/update-holding-prices",
      {
        method: "POST",
        headers: {
          Authorization: authorization,
          apikey: Deno.env.get("SUPABASE_ANON_KEY")!,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ ...body, symbol: leg.holding_symbol }),
      },
    );
    if (!response.ok) throw new Error("Historical quote request failed");
    const json = await response.json();
    const rows: Quote[] = coin
      ? json.closes.map((r: { timestamp: number; close: number }) => ({
        day: compact(r.timestamp),
        price: Number(r.close),
      }))
      : json.output2.map((r: Record<string, string>) => ({
        day: r.xymd ?? r.stck_bsop_date,
        price: Number(r.clos ?? r.stck_clpr),
      }));
    return rows.filter((r) =>
      r.day >= compact(from) && r.day <= compact(through) && r.price > 0
    )
      .sort((a, b) => b.day.localeCompare(a.day));
  }
  for (const job of data as ReplayJob[]) {
    try {
      const result = await rebuildBuySnapshot(job, async (leg, date) => {
        const key = JSON.stringify([
          leg.asset_type,
          leg.currency_code,
          leg.exchange,
          leg.holding_symbol,
          date.slice(0, 7),
        ]);
        if (!cache.has(key)) cache.set(key, loadMonth(leg, date));
        const rows = await cache.get(key)!;
        const target = date.replaceAll("-", "");
        return rows.find((row) => row.day <= target)?.price ?? 0;
      });
      const { error } = await client.rpc("apply_snapshot_buys", {
        p_user_id: user,
        p_id: job.snapshot_id,
        p_revision: job.revision,
        p_original: job.original,
        p_legs: job.legs,
        p_header: result.header,
        p_items: result.items,
        p_holdings: result.holdings,
        p_cash: result.cash,
      });
      if (error) throw new Error(error.message);
    } catch (error) {
      // No partial cash/position updates. The next sync retries this day.
      console.warn(
        "Snapshot buy replay deferred",
        job.snapshot_date,
        String(error),
      );
    }
  }
}
