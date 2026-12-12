import assert from "node:assert/strict";
import {
  kisProviderErrorCode,
  kisTokenExpiresAt,
  shouldRefreshKisToken,
} from "./kis_auth_response.ts";

Deno.test("refreshes KIS credentials for the expiry code on HTTP 500 and 200", () => {
  const code = kisProviderErrorCode("EGW00123");
  assert.equal(shouldRefreshKisToken(500, code), true);
  assert.equal(shouldRefreshKisToken(200, code), true);
  assert.equal(shouldRefreshKisToken(401, ""), true);
  assert.equal(shouldRefreshKisToken(500, "EGW00201"), false);
  assert.equal(shouldRefreshKisToken(500, ""), false);
});

Deno.test("uses the original KIS token expiration in Seoul time", () => {
  const now = Date.parse("2026-11-27T02:00:00Z");
  assert.equal(
    kisTokenExpiresAt({
      access_token_token_expired: "2026-11-27 10:55:00",
      expires_in: 86400,
    }, now).toISOString(),
    "2026-11-27T01:55:00.000Z",
  );
  assert.equal(
    kisTokenExpiresAt({ expires_in: 3600 }, now).toISOString(),
    "2026-11-27T03:00:00.000Z",
  );
});
