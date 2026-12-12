import assert from "node:assert/strict";
import { parseQuoteRequest } from "./quote_request.ts";
Deno.test("only explicit reads and trusted refresh requests are dispatched", async () => {
  for (const cron of [false, true]) {
    for (const body of ["{", "[]", "null", '{"mode":"typo"}']) {
      const parsed = await parseQuoteRequest(
        new Request("http://localhost", { method: "POST", body }),
        cron,
      );
      assert.ok(parsed instanceof Response && parsed.status === 400);
    }
    const result = await parseQuoteRequest(
      new Request("http://localhost", { method: "POST", body: "{}" }),
      cron,
    );
    if (cron) assert.deepEqual(result, { mode: "refresh" });
    else assert.ok(result instanceof Response && result.status === 400);
  }
  const get = await parseQuoteRequest(new Request("http://localhost"), true);
  assert.ok(get instanceof Response && get.status === 405);
});
