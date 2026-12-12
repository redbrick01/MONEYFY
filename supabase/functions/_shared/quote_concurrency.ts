// Only the public signing-key document can be shared. The SDK still verifies
// every JWT independently and controls key rotation and cache lifetime.
export function shareKeyFetch(
  base: string,
  send: typeof fetch = fetch,
): typeof fetch {
  const endpoint = base + "/auth/v1/.well-known/jwks.json";
  let pending: Promise<Response> | undefined;
  return async (input, init) => {
    const request = input instanceof Request ? input : null;
    if (
      (request?.url ?? String(input)) !== endpoint ||
      ((init as RequestInit | undefined)?.method ?? request?.method ?? "GET")
          .toUpperCase() !== "GET"
    ) {
      return send(input, init);
    }
    pending ??= send(input, init).then(async (response) => {
      const body = response.body ? await response.arrayBuffer() : null;
      return new Response(body, {
        status: response.status,
        statusText: response.statusText,
        headers: response.headers,
      });
    }).finally(() => {
      pending = undefined;
    });
    return (await pending).clone();
  };
}

export type QuoteSession = {
  userId: string;
  sessionId: string;
  expires: number;
};
type Grant = {
  active: boolean;
  slot: number | null;
  slots?: number[];
  check_ms: number;
  reserve_ms: number;
  sql_ms: number;
  tx_at_ms: number;
  stmt_at_ms: number;
  entered_at_ms: number;
  return_at_ms: number;
  token?: string;
  expiry?: string;
};
type Waiter = {
  resolve: (grant: Grant) => void;
  reject: (reason: unknown) => void;
};

// Only overlap work for the same verified session, expiry and reservation
// requirements. Never reuse a completed grant or share a slot between calls.
export function createSlotBatcher() {
  const groups = new Map<string, Waiter[]>();
  return (
    session: QuoteSession,
    paper: boolean,
    lead: number,
    needToken: boolean,
    reserve: (count: number) => Promise<Grant>,
  ): Promise<Grant> => {
    const key = JSON.stringify([
      session.userId,
      session.sessionId,
      session.expires,
      paper,
      lead,
      needToken,
    ]);
    let group = groups.get(key);
    if (!group) {
      const rows: Waiter[] = [];
      groups.set(key, rows);
      group = rows;
      setTimeout(async () => {
        if (groups.get(key) === rows) groups.delete(key);
        try {
          const data = await reserve(rows.length);
          const slots = data.slots;
          if (rows.length > 1 && data.active && data.slot !== null) {
            if (
              !Array.isArray(slots) || slots.length !== rows.length ||
              !slots.every(Number.isSafeInteger) ||
              new Set(slots.filter((s) => s >= 0)).size !==
                slots.filter((s) => s >= 0).length
            ) {
              throw new Error("Invalid KIS slot batch");
            }
          }
          rows.forEach((row, i) =>
            row.resolve({ ...data, slot: slots?.[i] ?? data.slot })
          );
        } catch (error) {
          rows.forEach((row) => row.reject(error));
        }
      }, 12);
    }
    const rows = group;
    const result = new Promise<Grant>((resolve, reject) =>
      rows.push({ resolve, reject })
    );
    if (rows.length === 4) groups.delete(key);
    return result;
  };
}
