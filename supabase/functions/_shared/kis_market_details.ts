type MarketDetailMode =
  | "daily_closes"
  | "fund_nav"
  | "fund_details"
  | "stock_details";

type QuoteEndpoint = { path: string; trId: string };
type QuoteEndpoints = {
  domestic: QuoteEndpoint;
  overseas: QuoteEndpoint;
  fund: QuoteEndpoint;
  componentScreenCode: string;
};

type KisRead = (
  path: string,
  trId: string,
  query: Record<string, string>,
  allowNoDailyData?: boolean,
) => Promise<Record<string, unknown>>;

export function isMarketDetailMode(value: unknown): value is MarketDetailMode {
  return value === "daily_closes" || value === "fund_nav" ||
    value === "fund_details" || value === "stock_details";
}

function marketDate(value: unknown): Date | null {
  if (typeof value !== "string" || !/^\d{8}$/.test(value)) return null;
  const iso = `${value.slice(0, 4)}-${value.slice(4, 6)}-${value.slice(6, 8)}`;
  const date = new Date(iso);
  return !Number.isNaN(date.valueOf()) &&
      date.toISOString().slice(0, 10) === iso
    ? date
    : null;
}

function selectFields(value: unknown, fields: string[]) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return {};
  }
  const record = value as Record<string, unknown>;
  return Object.fromEntries(
    fields.flatMap((field) =>
      typeof record[field] === "string" || typeof record[field] === "number"
        ? [[field, record[field]]]
        : []
    ),
  );
}

const sessionFields = ["open", "high", "low", "tvol", "tamt"];

function isPositive(value: string | number | undefined) {
  const number = Number(value?.toString().replaceAll(",", ""));
  return Number.isFinite(number) && number > 0;
}

async function readLatestOverseasSession(
  kisRead: KisRead,
  query: Record<string, string>,
) {
  const daily = await kisRead(
    "/uapi/overseas-price/v1/quotations/dailyprice",
    "HHDFS76240000",
    { ...query, GUBN: "0", BYMD: "", MODP: "0" },
    true,
  );
  if (!Array.isArray(daily.output2)) return undefined;

  let latest: ReturnType<typeof selectFields> | undefined;
  for (const row of daily.output2) {
    const session = selectFields(row, ["xymd", ...sessionFields]);
    if (
      !marketDate(session.xymd) ||
      !sessionFields.some((key) => isPositive(session[key]))
    ) {
      continue;
    }
    if (!latest || String(session.xymd) > String(latest.xymd)) latest = session;
  }
  return latest;
}

export async function readDailyCloseRows(
  kisRead: KisRead,
  symbol: string,
  exchange: string,
  from: string,
  through: string,
) {
  const overseas = exchange !== "";
  const quote = await kisRead(
    overseas
      ? "/uapi/overseas-price/v1/quotations/dailyprice"
      : "/uapi/domestic-stock/v1/quotations/inquire-daily-itemchartprice",
    overseas ? "HHDFS76240000" : "FHKST03010100",
    overseas
      ? {
        AUTH: "",
        EXCD: exchange,
        SYMB: symbol,
        GUBN: "0",
        BYMD: through,
        MODP: "0",
      }
      : {
        FID_COND_MRKT_DIV_CODE: "J",
        FID_INPUT_ISCD: symbol,
        FID_INPUT_DATE_1: from,
        FID_INPUT_DATE_2: through,
        FID_PERIOD_DIV_CODE: "D",
        FID_ORG_ADJ_PRC: "1",
      },
    true,
  );
  if (!Array.isArray(quote.output2)) {
    throw new Error("Unexpected KIS daily close response");
  }
  const fields = overseas
    ? ["xymd", "clos"]
    : ["stck_bsop_date", "stck_clpr"];
  return quote.output2.map((row) => selectFields(row, fields));
}

export async function readMarketDetail(
  mode: MarketDetailMode,
  body: Record<string, unknown>,
  kisRead: KisRead,
  endpoints: QuoteEndpoints,
) {
  if (mode === "stock_details" && body.symbols !== undefined) {
    const symbols = body.symbols;
    if (
      !Array.isArray(symbols) || symbols.length < 2 || symbols.length > 30 ||
      symbols.some((code) => typeof code !== "string" || !/^[0-9A-Z]{6}$/.test(code)) ||
      new Set(symbols).size !== symbols.length || body.exchange
    ) {
      return Response.json({ ok: false, error: "invalid_instrument" }, { status: 400 });
    }
    const query: Record<string, string> = {};
    symbols.forEach((code, i) => {
      query[`FID_COND_MRKT_DIV_CODE_${i + 1}`] = "J";
      query[`FID_INPUT_ISCD_${i + 1}`] = code;
    });
    const result = await kisRead(
      "/uapi/domestic-stock/v1/quotations/intstock-multprice",
      "FHKST11300006",
      query,
    );
    const quotes: Record<string, unknown> = {};
    for (const row of Array.isArray(result.output) ? result.output : []) {
      const code = row?.inter_shrn_iscd;
      if (!symbols.includes(code) || !isPositive(row.inter2_prpr)) continue;
      quotes[code] = selectFields({
        stck_prpr: row.inter2_prpr,
        prdy_vrss: row.inter2_prdy_vrss,
        prdy_vrss_sign: row.prdy_vrss_sign,
        prdy_ctrt: row.prdy_ctrt,
        stck_prdy_clpr: row.inter2_prdy_clpr,
      }, ["stck_prpr", "prdy_vrss", "prdy_vrss_sign", "prdy_ctrt", "stck_prdy_clpr"]);
    }
    return Response.json({ ok: true, quotes });
  }
  const symbol = typeof body.symbol === "string"
    ? body.symbol.trim().toUpperCase()
    : "";
  let exchange = typeof body.exchange === "string"
    ? body.exchange.trim().toUpperCase()
    : "";
  const overseas = (mode === "daily_closes" || mode === "stock_details") &&
    exchange !== "";
  if (
    overseas
      ? !["NAS", "NYS", "AMS", "US"].includes(exchange) ||
        !/^[A-Z0-9][A-Z0-9./-]{0,14}$/.test(symbol)
      : !/^[A-Z0-9]{6}$/.test(symbol)
  ) {
    return Response.json({ ok: false, error: "invalid_instrument" }, {
      status: 400,
    });
  }

  // Legacy holdings contain the country instead of a KIS exchange.
  let verifiedQuote: Record<string, unknown> | undefined;
  async function resolveUs() {
    const exchanges = ["NAS", "NYS", "AMS"];
    const hint = typeof body.exchange_hint === "string" ? body.exchange_hint : "";
    if (exchanges.includes(hint)) exchanges.unshift(...exchanges.splice(exchanges.indexOf(hint), 1));
    for (const candidate of exchanges) {
      const quote = await kisRead(endpoints.overseas.path, endpoints.overseas.trId,
        { AUTH: "", EXCD: candidate, SYMB: symbol }, true);
      const output = selectFields(quote.output, ["rsym", "last", "base"]);
      if (output.rsym === `D${candidate}${symbol}` && (isPositive(output.last) || isPositive(output.base))) {
        exchange = candidate;
        verifiedQuote = quote;
        return true;
      }
    }
    return false;
  }
  if (mode === "daily_closes") {
    const from = marketDate(body.from);
    const through = marketDate(body.through);
    if (
      !from || !through || through < from ||
      // The chart offers a ten-year period and requests one KIS page at a time.
      through.valueOf() - from.valueOf() > 3_660 * 86_400_000 ||
      through.valueOf() > Date.now() + 86_400_000
    ) {
      return Response.json({ ok: false, error: "invalid_date_range" }, {
        status: 400,
      });
    }
    if (exchange === "US" && !await resolveUs()) {
      return Response.json({ ok: true, output2: [] });
    }
    const output2 = await readDailyCloseRows(
      kisRead, symbol, exchange, String(body.from), String(body.through),
    );
    return Response.json({
      ok: true,
      output2,
    });
  }

  const domesticQuery = { FID_COND_MRKT_DIV_CODE: "J", FID_INPUT_ISCD: symbol };
  if (mode === "stock_details") {
    if (exchange === "US" && !await resolveUs()) {
      return Response.json({ ok: true, output: {} });
    }
    const endpoint = overseas ? endpoints.overseas : endpoints.domestic;
    const overseasQuery = { AUTH: "", EXCD: exchange, SYMB: symbol };
    const quote = verifiedQuote ?? await kisRead(
      endpoint.path,
      endpoint.trId,
      overseas ? overseasQuery : domesticQuery,
    );
    const output = selectFields(
      quote.output,
      overseas
        ? [
            "rsym",
            "last",
            "base",
            ...sessionFields,
            "pvol",
            "pamt",
            "perx",
            "pbrx",
            "epsx",
            "bpsx",
            "h52p",
            "l52p",
          ]
        : [
            "stck_prpr",
            "rprs_mrkt_kor_name",
            "bstp_kor_isnm",
            "prdy_vrss",
            "prdy_vrss_sign",
            "prdy_ctrt",
            "stck_prdy_clpr",
            "stck_oprc",
            "stck_hgpr",
            "stck_lwpr",
            "acml_vol",
            "acml_tr_pbmn",
            "per",
            "pbr",
            "eps",
            "bps",
            "w52_hgpr",
            "w52_lwpr",
            "hts_frgn_ehrt",
          ],
    );
    let dailySession: Awaited<ReturnType<typeof readLatestOverseasSession>>;
    if (
      overseas && body.summary !== true && (isPositive(output.last) || isPositive(output.base)) &&
      !sessionFields.some((key) => isPositive(output[key]))
    ) {
      try {
        dailySession = await readLatestOverseasSession(kisRead, overseasQuery);
      } catch {
        console.warn("KIS overseas daily session unavailable");
      }
    }
    return Response.json({ ok: true, output, dailySession, ...(overseas && verifiedQuote ? { resolved_exchange: exchange } : {}) });
  }

  if (mode === "fund_nav") {
    const quote = await kisRead(
      endpoints.fund.path,
      endpoints.fund.trId,
      domesticQuery,
    );
    // ETF current-price data includes calendar-year extrema. The domestic quote
    // supplies the separate rolling 52-week range.
    const market = await kisRead(
      endpoints.domestic.path,
      endpoints.domestic.trId,
      domesticQuery,
    ).catch(() => null);
    return Response.json({
      ok: true,
      output: {
        ...selectFields(quote.output, [
          "stck_prpr",
          "nav",
          "nav_prdy_ctrt",
          "nav_prdy_vrss_sign",
          "trc_errt",
          "dprt",
          "etf_ntas_ttam",
          "frgn_hldn_qty_rate",
          "etf_dvdn_cycl",
          "etf_div_name",
          "stck_lstn_date",
          "crcd",
          "bstp_kor_isnm",
          "prdy_vrss",
          "prdy_vrss_sign",
          "prdy_ctrt",
          "stck_prdy_clpr",
          "stck_oprc",
          "stck_hgpr",
          "stck_lwpr",
          "acml_vol",
        ]),
        ...selectFields(market?.output, [
          "w52_hgpr",
          "w52_lwpr",
          "acml_tr_pbmn",
        ]),
      },
    });
  }

  const quote = await kisRead(
    "/uapi/etfetn/v1/quotations/inquire-component-stock-price",
    "FHKST121600C0",
    { ...domesticQuery, FID_COND_SCR_DIV_CODE: endpoints.componentScreenCode },
  );
  return Response.json({
    ok: true,
    output1: selectFields(quote.output1, [
      "etf_cnfg_issu_cnt",
      "etf_cnfg_issu_avls",
      "etf_ntas_ttam",
      "etf_cu_unit_scrt_cnt",
      "oprc_nav",
      "hprc_nav",
      "lprc_nav",
    ]),
    output2: Array.isArray(quote.output2)
      ? quote.output2.slice(0, 10).map((row) =>
        selectFields(row, [
          "stck_shrn_iscd",
          "hts_kor_isnm",
          "stck_prpr",
          "prdy_ctrt",
          "prdy_vrss_sign",
          "etf_cnfg_issu_rlim",
          "etf_vltn_amt",
        ])
      )
      : [],
  });
}
