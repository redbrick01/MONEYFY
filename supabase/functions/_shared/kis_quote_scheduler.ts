// The database spaces starts across Edge isolates. Discard a delayed grant
// instead of sending a burst after a slow RPC or a suspended worker.
export class KisQueueBusy extends Error {}

export async function waitForKisSlot(
  reserve: (leadMs: number) => Promise<number>,
) {
  let leadMs = 25;
  let queuedMs = 0;
  for (let attempt = 0; attempt < 2; attempt++) {
    const start = performance.now();
    const slot = await reserve(leadMs);
    if (!Number.isSafeInteger(slot)) throw new Error("Invalid KIS slot");
    if (slot <= -100 && queuedMs - slot <= 4500) {
      queuedMs -= slot;
      await new Promise((resolve) => setTimeout(resolve, -slot));
      attempt--;
      continue;
    }
    if (slot < 0) throw new KisQueueBusy("KIS request queue full");
    const wait = slot - Date.now();
    if (wait > 5000) throw new Error("KIS scheduler clock mismatch");
    if (wait > 0) await new Promise((resolve) => setTimeout(resolve, wait));
    if (Date.now() - slot <= 180) return;
    leadMs = Math.ceil(performance.now() - start) + 100;
  }
  throw new Error("KIS request slot expired");
}

export async function collectQuotes<T>(
  rows: T[],
  collect: (row: T) => Promise<void>,
  deadline: number,
) {
  let next = 0;
  async function worker() {
    while (next < rows.length && performance.now() < deadline) {
      const row = rows[next++];
      await collect(row);
    }
  }
  await Promise.all([worker(), worker()]);
  return next;
}

// KIS domestic interest-list quotes return exchange-traded prices, up to 30 symbols.
export async function readDomesticBatch(
  symbols: string[],
  read: (query: Record<string, string>) => Promise<Record<string, unknown>>,
) {
  const prices = new Map<string, number>();
  const unique = [...new Set(symbols)];
  for (let i = 0; i < unique.length; i += 30) {
    const group = unique.slice(i, i + 30);
    if (group.length < 2) break;
    const query: Record<string, string> = {};
    group.forEach((symbol, index) => {
      query[`FID_COND_MRKT_DIV_CODE_${index + 1}`] = "J";
      query[`FID_INPUT_ISCD_${index + 1}`] = symbol;
    });
    try {
      const result = await read(query);
      if (!Array.isArray(result.output)) continue;
      for (const row of result.output) {
        const symbol = row?.inter_shrn_iscd;
        const price = Number(
          String(row?.inter2_prpr ?? "").replaceAll(",", ""),
        );
        if (group.includes(symbol) && Number.isFinite(price) && price > 0) {
          prices.set(symbol, price);
        }
      }
    } catch {
      // A missing or unsupported response falls back to the scheduled individual quote.
      break;
    }
  }
  return prices;
}
