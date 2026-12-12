import { collectQuotes, waitForKisSlot } from "./kis_quote_scheduler.ts";

Deno.test("two workers overlap upstream latency without bursting or losing rows", async () => {
  const rows = [0, 1, 2, 3, 4, 5];
  let nextSlot = 0, active = 0, peak = 0;
  const starts: number[] = [];
  const done: number[] = [];
  async function collect(row: number) {
    await waitForKisSlot(() => {
      const slot = Math.max(nextSlot, Date.now());
      nextSlot = slot + 425;
      return Promise.resolve(slot);
    });
    starts.push(Date.now());
    peak = Math.max(peak, ++active);
    await new Promise((resolve) => setTimeout(resolve, 700));
    active--;
    done.push(row);
  }
  const serial = performance.now();
  for (const row of rows) await collect(row);
  const before = performance.now() - serial;
  starts.length = done.length = 0;
  const parallel = performance.now();
  const count = await collectQuotes(rows, collect, Infinity);
  const after = performance.now() - parallel;
  if (count !== 6 || new Set(done).size !== 6 || peak !== 2) {
    throw Error("Worker coverage");
  }
  if (
    starts.some((t) => starts.filter((s) => s >= t && s < t + 1000).length > 3)
  ) throw Error("Burst");
  if (await collectQuotes(rows, collect, 0)) throw Error("Deadline ignored");
  console.log({
    serial_ms: Math.round(before),
    parallel_ms: Math.round(after),
    peak,
  });
});

Deno.test("full queues refuse without issuing an upstream call", async () => {
  try {
    await waitForKisSlot(() => Promise.resolve(-1));
  } catch (error) {
    if (error instanceof Error && error.message.includes("queue full")) return;
    throw error;
  }
  throw Error("Expected full queue");
});

Deno.test("multi-symbol prices match by symbol; omitted rows fall back individually", async () => {
  const { readDomesticBatch } = await import("./kis_quote_scheduler.ts");
  const symbols = Array.from(
    { length: 32 },
    (_, i) => String(i).padStart(6, "0"),
  );
  let calls = 0;
  const prices = await readDomesticBatch([...symbols, symbols[0]], (query) => {
    calls++;
    const codes = Object.entries(query).filter(([k]) =>
      k.startsWith("FID_INPUT_ISCD_")
    ).map(([, v]) => v);
    if (codes.length > 30) throw Error("Too many symbols");
    return Promise.resolve({
      output: [
        { inter_shrn_iscd: "foreign", inter2_prpr: "999" },
        ...codes.reverse().map((code) => ({
          inter_shrn_iscd: code,
          inter2_prpr: String(Number(code)),
        })),
      ],
    });
  });
  if (
    calls !== 2 || prices.size !== 31 || prices.get("000031") !== 31 ||
    prices.has("foreign")
  ) {
    throw Error("Unexpected multi-symbol quote mapping");
  }
});
