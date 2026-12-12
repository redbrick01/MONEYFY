export function kisProviderErrorCode(value: unknown): string {
  if (typeof value !== "string") return "";
  const code = value.trim().toUpperCase();
  return /^[A-Z0-9_]{1,24}$/.test(code) ? code : "";
}

export function shouldRefreshKisToken(status: number, providerCode: string) {
  return status === 401 || status === 403 || providerCode === "EGW00123";
}

export function kisTokenExpiresAt(
  response: Record<string, unknown>,
  now = Date.now(),
): Date {
  const expiresAt = response.access_token_token_expired;
  if (typeof expiresAt === "string" &&
      /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/.test(expiresAt)) {
    const date = new Date(`${expiresAt.replace(" ", "T")}+09:00`);
    if (Number.isFinite(date.getTime())) return date;
  }

  const expiresIn = Number(response.expires_in);
  const seconds = Number.isFinite(expiresIn) && expiresIn > 0
    ? expiresIn
    : 23 * 60 * 60;
  return new Date(now + seconds * 1000);
}
