import { randomUUID } from 'crypto';

/**
 * Binds `/execute` to a specific `/prepare` call, closing the gap where
 * `/execute` used to accept arbitrary bytes with zero relation to anything
 * `/prepare` produced or validated — an attacker could skip `/prepare`
 * (and its `validateMoveCalls` check) entirely and hand crafted bytes
 * straight to `/execute` for the sponsor to sign. Every `/prepare` call now
 * records the exact bytes it returned under a single-use token; `/execute`
 * must present that token and the exact same bytes, for the same
 * `userAddress`, before the sponsor will sign anything.
 *
 * In-memory and single-instance: acceptable for the current deployment
 * (see CLAUDE.md — testnet, one sponsor process). A multi-instance
 * deployment would need this moved to a shared store (Redis, etc.).
 */

interface PreparedRecord {
  bytesBase64: string;
  userAddress: string;
  expiresAt: number;
  consumed: boolean;
}

const TTL_MS = 5 * 60 * 1000;

const records = new Map<string, PreparedRecord>();

function sweepExpired(now: number): void {
  for (const [token, record] of records) {
    if (record.expiresAt <= now || record.consumed) {
      records.delete(token);
    }
  }
}

/** Records a freshly prepared transaction and returns its single-use token. */
export function registerPrepared(bytesBase64: string, userAddress: string): string {
  const now = Date.now();
  sweepExpired(now);

  const token = randomUUID();
  records.set(token, {
    bytesBase64,
    userAddress,
    expiresAt: now + TTL_MS,
    consumed: false,
  });
  return token;
}

export type PreparedCheckResult =
  | { ok: true }
  | { ok: false; reason: string };

/**
 * Validates and consumes a prepared-transaction token. Returns `{ok: true}`
 * exactly once per token — a second call (replay) or any mismatch fails.
 */
export function consumePrepared(
  token: string | undefined,
  bytesBase64: string,
  userAddress: string,
): PreparedCheckResult {
  if (!token || typeof token !== 'string') {
    return { ok: false, reason: 'Missing or invalid "token" field' };
  }

  const record = records.get(token);
  if (!record) {
    return { ok: false, reason: 'Unknown or already-consumed preparation token' };
  }
  if (record.consumed) {
    return { ok: false, reason: 'Preparation token already used' };
  }
  if (Date.now() > record.expiresAt) {
    records.delete(token);
    return { ok: false, reason: 'Preparation token expired' };
  }
  if (record.userAddress !== userAddress) {
    return { ok: false, reason: 'Preparation token was issued for a different userAddress' };
  }
  if (record.bytesBase64 !== bytesBase64) {
    return { ok: false, reason: 'Transaction bytes do not match the prepared transaction' };
  }

  // Single-use: mark consumed immediately, before the caller attempts
  // execution, so a concurrent or retried request can't reuse it even if
  // the actual on-chain execution later fails.
  record.consumed = true;
  records.delete(token);
  return { ok: true };
}
