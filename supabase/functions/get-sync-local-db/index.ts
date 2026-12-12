import { createClient } from "npm:@supabase/supabase-js@2";
import { authenticateUser } from "../_shared/auth.ts";
import { loadSyncRows } from "../_shared/sync_rows.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ??
  "";

function jsonResponse(body: Record<string, unknown>, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function parseNumber(value: unknown, fallback = 0) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string") {
    const parsed = Number(value);
    return Number.isFinite(parsed) ? parsed : fallback;
  }
  return fallback;
}


Deno.serve(async (req) => {
  try {
    const auth = await authenticateUser(
      req.headers.get("Authorization"),
      SUPABASE_URL,
      SUPABASE_ANON_KEY,
    );
    if (!auth.userId) {
      return jsonResponse(
        {
          ok: false,
          step: "auth_verify",
          reason: auth.reason,
        },
        auth.reason === "missing_auth_env" ? 500 : 401,
      );
    }

    if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) {
      return jsonResponse(
        {
          ok: false,
          step: "env_check",
          supabase_url_exists: !!SUPABASE_URL,
          anon_key_exists: !!SUPABASE_ANON_KEY,
          service_role_exists: !!SUPABASE_SERVICE_ROLE_KEY,
        },
        500,
      );
    }

    const userId = auth.userId;
    const supabase = createClient<any>(
      SUPABASE_URL,
      SUPABASE_SERVICE_ROLE_KEY,
      {
        auth: { persistSession: false, autoRefreshToken: false },
      },
    );


    const [
      assetsResult,
      holdingsResult,
      cashAccountsResult,
    ] = await Promise.all([
      loadSyncRows(supabase, "assets", userId, () => supabase
        .from("assets")
        .select(
          "id, client_id, last_modified_at, deleted_at, closed_at, asset_type, title, alias, currency_code, value, change, icon_code_point, quantity_label, quantity_value, average_label, average_value, note, sort_order",
          { count: "exact" },
        )
        .eq("user_id", userId)
        .order("sort_order", { ascending: true })
        .order("id", { ascending: true })),
      loadSyncRows(supabase, "holdings", userId, () => supabase
        .from("holdings_with_quote_checks")
        .select(
          "id, client_id, last_modified_at, asset_id, instrument_asset_type, currency_code, market_updated_at:quote_checked_at, exchange_code, name, symbol, quantity, average_price, average_price_source, average_price_krw, average_purchase_fx_rate, cost_basis_krw, current_price, note, sort_order",
          { count: "exact" },
        )
        .eq("user_id", userId)
        .is("deleted_at", null)
        .order("sort_order", { ascending: true })
        .order("id", { ascending: true })),
      loadSyncRows(supabase, "cash_accounts", userId, () => supabase
        .from("cash_accounts")
        .select(
          "id, client_id, last_modified_at, asset_id, currency_code, name, base_balance, balance, note, sort_order",
          { count: "exact" },
        )
        .eq("user_id", userId)
        .is("deleted_at", null)
        .order("sort_order", { ascending: true })
        .order("id", { ascending: true })),
    ]);

    // Keep the two ledger scans from competing with the three portfolio reads.
    const [transactionEventsResult, transactionLinesResult] = await Promise.all([
      loadSyncRows(supabase, "transaction_events", userId, () => supabase
        .from("transaction_events")
        .select(
          "id, client_id, last_modified_at, occurred_at, kind, related_move_client_id, title, memo, source, flow_category, legacy_source_table, legacy_source_id, sort_order",
          { count: "exact" },
        )
        .eq("user_id", userId)
        .is("deleted_at", null)
        .order("occurred_at", { ascending: true })
        .order("sort_order", { ascending: true })
        .order("id", { ascending: true })),
      loadSyncRows(supabase, "transaction_lines", userId, () => supabase
        .from("transaction_lines")
        .select(
          "id, client_id, last_modified_at, event_id, asset_id, holding_id, cash_account_id, legacy_source_table, legacy_source_id, action, currency_code, quantity_delta, cash_delta, unit_price, gross_amount, fee_amount, tax_amount, cost_basis_delta, cost_basis_source_delta, realized_pnl, realized_pnl_source, fx_rate, sort_order",
          { count: "exact" },
        )
        .eq("user_id", userId)
        .is("deleted_at", null)
        .order("event_id", { ascending: true })
        .order("sort_order", { ascending: true })
        .order("id", { ascending: true })),
    ]);

    const assetRows = (assetsResult.data ?? []).map((row) => ({
      client_id: typeof row.client_id === "string" ? row.client_id : "",
      last_modified_at: row.last_modified_at == null
        ? null
        : String(row.last_modified_at),
      deleted_at: row.deleted_at == null ? null : String(row.deleted_at),
      closed_at: row.closed_at == null ? null : String(row.closed_at),
      asset_type: String(row.asset_type ?? "주식"),
      title: String(row.title ?? ""),
      alias: String(row.alias ?? ""),
      currency_code: String(row.currency_code ?? "KRW"),
      value: String(row.value ?? ""),
      change: String(row.change ?? ""),
      icon_code_point: parseNumber(row.icon_code_point),
      quantity_label: String(row.quantity_label ?? ""),
      quantity_value: String(row.quantity_value ?? ""),
      average_label: String(row.average_label ?? ""),
      average_value: String(row.average_value ?? ""),
      note: String(row.note ?? ""),
      sort_order: parseNumber(row.sort_order),
    }));

    const assetClientByServerId = new Map<number, string>();
    for (const [index, row] of (assetsResult.data ?? []).entries()) {
      const id = parseNumber(row.id, -1);
      const clientId = assetRows[index]?.client_id;
      if (id >= 0 && clientId) {
        assetClientByServerId.set(id, clientId);
      }
    }

    const holdingRows = (holdingsResult.data ?? []).map((row) => ({
      client_id: typeof row.client_id === "string" ? row.client_id : "",
      last_modified_at: row.last_modified_at == null
        ? null
        : String(row.last_modified_at),
      asset_client_id:
        assetClientByServerId.get(parseNumber(row.asset_id, -1)) ?? null,
      instrument_asset_type: row.instrument_asset_type ?? null,
      currency_code: String(row.currency_code ?? "KRW"),
      market_updated_at: row.market_updated_at == null
        ? null
        : String(row.market_updated_at),
      exchange_code: String(row.exchange_code ?? ""),
      name: String(row.name ?? ""),
      symbol: String(row.symbol ?? ""),
      quantity: parseNumber(row.quantity),
      average_price: parseNumber(row.average_price),
      average_price_source: parseNumber(row.average_price_source),
      average_price_krw: parseNumber(row.average_price_krw),
      average_purchase_fx_rate: parseNumber(row.average_purchase_fx_rate, 1),
      cost_basis_krw: parseNumber(row.cost_basis_krw),
      current_price: parseNumber(row.current_price),
      note: String(row.note ?? ""),
      sort_order: parseNumber(row.sort_order),
    }));

    const holdingClientByServerId = new Map<number, string>();
    for (const [index, row] of (holdingsResult.data ?? []).entries()) {
      const id = parseNumber(row.id, -1);
      const clientId = holdingRows[index]?.client_id;
      if (id >= 0 && clientId) {
        holdingClientByServerId.set(id, clientId);
      }
    }

    const cashAccountRows = (cashAccountsResult.data ?? []).map((row) => ({
      client_id: typeof row.client_id === "string" ? row.client_id : "",
      last_modified_at: row.last_modified_at == null
        ? null
        : String(row.last_modified_at),
      asset_client_id:
        assetClientByServerId.get(parseNumber(row.asset_id, -1)) ?? null,
      currency_code: String(row.currency_code ?? "KRW"),
      name: String(row.name ?? ""),
      base_balance: parseNumber(row.base_balance),
      balance: parseNumber(row.balance),
      note: String(row.note ?? ""),
      sort_order: parseNumber(row.sort_order),
    }));

    const cashAccountClientByServerId = new Map<number, string>();
    for (const [index, row] of (cashAccountsResult.data ?? []).entries()) {
      const id = parseNumber(row.id, -1);
      const clientId = cashAccountRows[index]?.client_id;
      if (id >= 0 && clientId) {
        cashAccountClientByServerId.set(id, clientId);
      }
    }

    const transactionEventRows = (transactionEventsResult.data ?? []).map((
      row,
    ) => ({
      client_id: typeof row.client_id === "string" ? row.client_id : "",
      last_modified_at: row.last_modified_at == null
        ? null
        : String(row.last_modified_at),
      occurred_at: String(row.occurred_at ?? ""),
      kind: String(row.kind ?? ""),
      related_move_client_id: row.related_move_client_id ?? null,
      title: String(row.title ?? ""),
      memo: String(row.memo ?? ""),
      source: String(row.source ?? "manual"),
      flow_category: String(row.flow_category ?? "internal"),
      legacy_source_table: row.legacy_source_table == null
        ? null
        : String(row.legacy_source_table),
      legacy_source_id: row.legacy_source_id == null
        ? null
        : parseNumber(row.legacy_source_id),
      sort_order: parseNumber(row.sort_order),
    }));

    const transactionEventClientByServerId = new Map<number, string>();
    for (const [index, row] of (transactionEventsResult.data ?? []).entries()) {
      const id = parseNumber(row.id, -1);
      const clientId = transactionEventRows[index]?.client_id;
      if (id >= 0 && clientId) {
        transactionEventClientByServerId.set(id, clientId);
      }
    }

    const transactionLineRows = (transactionLinesResult.data ?? []).map((
      row,
    ) => ({
      client_id: typeof row.client_id === "string" ? row.client_id : "",
      last_modified_at: row.last_modified_at == null
        ? null
        : String(row.last_modified_at),
      event_client_id:
        transactionEventClientByServerId.get(parseNumber(row.event_id, -1)) ??
          null,
      asset_client_id:
        assetClientByServerId.get(parseNumber(row.asset_id, -1)) ?? null,
      holding_client_id:
        holdingClientByServerId.get(parseNumber(row.holding_id, -1)) ?? null,
      cash_account_client_id:
        cashAccountClientByServerId.get(parseNumber(row.cash_account_id, -1)) ??
          null,
      legacy_source_table: row.legacy_source_table == null
        ? null
        : String(row.legacy_source_table),
      legacy_source_id: row.legacy_source_id == null
        ? null
        : parseNumber(row.legacy_source_id),
      action: String(row.action ?? ""),
      currency_code: String(row.currency_code ?? "KRW"),
      quantity_delta: parseNumber(row.quantity_delta),
      cash_delta: parseNumber(row.cash_delta),
      unit_price: parseNumber(row.unit_price),
      gross_amount: parseNumber(row.gross_amount),
      fee_amount: parseNumber(row.fee_amount),
      tax_amount: parseNumber(row.tax_amount),
      cost_basis_delta: parseNumber(row.cost_basis_delta),
      cost_basis_source_delta: parseNumber(row.cost_basis_source_delta),
      realized_pnl: parseNumber(row.realized_pnl),
      realized_pnl_source: String(row.realized_pnl_source ?? "auto"),
      fx_rate: row.fx_rate == null ? null : parseNumber(row.fx_rate),
      sort_order: parseNumber(row.sort_order),
    }));

    const referencedAssetClientIds = new Set(
      transactionLineRows.filter((row) => row.holding_client_id != null)
        .map((row) => row.asset_client_id),
    );

    return jsonResponse({
      ok: true,
      payload_version: 4,
      schema_mode: "ledger_only_delta",
      user_id: userId,
      assets: assetRows.filter((row) => row.deleted_at == null),
      historical_assets: assetRows.filter((row) =>
        row.deleted_at != null && referencedAssetClientIds.has(row.client_id)
      ),
      holdings: holdingRows,
      cash_accounts: cashAccountRows,
      transaction_events: transactionEventRows,
      transaction_lines: transactionLineRows,
    });
  } catch (error) {
    return jsonResponse(
      {
        ok: false,
        step: "catch",
        error: error instanceof Error ? error.message : String(error),
      },
      500,
    );
  }
});
