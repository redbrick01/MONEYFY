import assert from "node:assert/strict";
import { createClient } from "npm:@supabase/supabase-js@2";
import { createSlotBatcher, shareKeyFetch } from "./quote_concurrency.ts";

Deno.test("SDK verifies each ES256 JWT with one concurrent signing key download", async () => {
  const base = "https://local.test";
  const key = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const jwk = await crypto.subtle.exportKey("jwk", key.publicKey);
  const encode = (bytes: Uint8Array) =>
    btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll(
      "/",
      "_",
    ).replaceAll("=", "");
  const stringify = (v: unknown) =>
    encode(new TextEncoder().encode(JSON.stringify(v)));
  const sign = async (sub: string) => {
    const text = stringify({ alg: "ES256", kid: "test", typ: "JWT" }) + "." +
      stringify({ sub, exp: Math.floor(Date.now() / 1000) + 60 });
    const sig = await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      key.privateKey,
      new TextEncoder().encode(text),
    );
    return text + "." + encode(new Uint8Array(sig));
  };
  let calls = 0;
  const client = createClient(base, "test-key", {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
    global: {
      fetch: shareKeyFetch(base, async (input) => {
        assert.equal(String(input), base + "/auth/v1/.well-known/jwks.json");
        calls++;
        await new Promise((r) => setTimeout(r, 20));
        return Response.json({
          keys: [{ ...jwk, kid: "test", alg: "ES256", use: "sig" }],
        });
      }),
    },
  });
  const tokens = await Promise.all(["a", "b", "c", "d"].map(sign));
  const result = await Promise.all(
    tokens.map((token) => client.auth.getClaims(token)),
  );
  assert.deepEqual(result.map((r) => r.data?.claims.sub), ["a", "b", "c", "d"]);
  assert.equal(calls, 1);
  const invalid = tokens[0].split(".");
  invalid[2] = tokens[1].split(".")[2];
  const rejected = await client.auth.getClaims(invalid.join("."));
  assert.ok(rejected.error);
  assert.equal(calls, 1);
});

Deno.test("failed key downloads clear; other requests stay isolated", async () => {
  let n = 0;
  const load = shareKeyFetch("https://local.test", async () => {
    if (++n === 1) throw new Error("offline");
    return Response.json({ n });
  });
  const key = "https://local.test/auth/v1/.well-known/jwks.json";
  await assert.rejects(load(key));
  assert.equal((await (await load(key)).json()).n, 2);
  await Promise.all([load(key + "/other"), load(key + "/other")]);
  assert.equal(n, 4);
});

const session = { userId: "a", sessionId: "s", expires: 1000 };
const grant = {
  active: true,
  slot: 100,
  check_ms: 1,
  reserve_ms: 1,
  sql_ms: 2,
  tx_at_ms: 0,
  stmt_at_ms: 1,
  entered_at_ms: 2,
  return_at_ms: 4,
};
Deno.test("one RPC per four matching requests; separate sessions and expiry stay separate", async () => {
  const collect = createSlotBatcher();
  const sizes: number[] = [];
  const reserve = (n: number) => {
    sizes.push(n);
    return Promise.resolve({
      ...grant,
      slots: Array.from({ length: n }, (_, i) => 100 + i * 425),
    });
  };
  const results = await Promise.all([
    ...Array.from(
      { length: 5 },
      () => collect(session, false, 25, false, reserve),
    ),
    collect({ ...session, sessionId: "other" }, false, 25, false, reserve),
    collect({ ...session, expires: 2000 }, false, 25, false, reserve),
    collect({ ...session, userId: "b" }, false, 25, false, reserve),
    collect(session, true, 25, false, reserve),
    collect(session, false, 25, true, reserve),
    collect(session, false, 50, false, reserve),
  ]);
  assert.deepEqual(sizes.sort(), [1, 1, 1, 1, 1, 1, 1, 4]);
  assert.deepEqual(results.slice(0, 4).map((r) => r.slot), [
    100,
    525,
    950,
    1375,
  ]);
});
Deno.test("failed, duplicate and denied reservations never supply a usable slot", async () => {
  const collect = createSlotBatcher();
  for (
    const load of [
      () => Promise.reject(new Error("offline")),
      () => Promise.resolve({ ...grant, slots: [100, 100] }),
    ]
  ) {
    const results = await Promise.allSettled(
      [1, 2].map(() => collect(session, false, 25, false, load)),
    );
    assert.ok(results.every((r) => r.status === "rejected"));
  }
  const denied = await Promise.all(
    [1, 2].map(() =>
      collect(
        session,
        false,
        25,
        false,
        () => Promise.resolve({ ...grant, active: false, slot: null }),
      )
    ),
  );
  assert.ok(denied.every((r) => !r.active && r.slot === null));
});
