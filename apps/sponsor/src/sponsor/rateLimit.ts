import { Request, Response, NextFunction } from 'express';

/**
 * Minimal in-memory fixed-window rate limiter, keyed by a caller-supplied
 * identity (userAddress when available, else IP). Defense-in-depth against
 * gas-griefing through otherwise-legitimate allowlisted calls — bounds how
 * often one address/IP can hit `/prepare` or `/execute`, independent of
 * whatever PTB-shape validation does. Deliberately dependency-free (no
 * `express-rate-limit`) to avoid requiring a new install in this
 * environment; a single-instance in-memory window is adequate for the
 * current deployment (see `preparedTransactions.ts` for the same tradeoff).
 */

const WINDOW_MS = 60 * 1000;
const MAX_REQUESTS_PER_WINDOW = 20;

const hits = new Map<string, { count: number; windowStart: number }>();

function keyFor(req: Request): string {
  const userAddress = typeof req.body?.userAddress === 'string' ? req.body.userAddress : undefined;
  return userAddress ?? req.ip ?? 'unknown';
}

export function rateLimit(req: Request, res: Response, next: NextFunction): void {
  const now = Date.now();
  const key = keyFor(req);
  const entry = hits.get(key);

  if (!entry || now - entry.windowStart >= WINDOW_MS) {
    hits.set(key, { count: 1, windowStart: now });
    next();
    return;
  }

  if (entry.count >= MAX_REQUESTS_PER_WINDOW) {
    res.status(429).json({
      error: 'Too many requests, please slow down',
      code: 'VALIDATION_ERROR',
    });
    return;
  }

  entry.count += 1;
  next();
}
