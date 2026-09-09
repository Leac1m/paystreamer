import { describe, it, expect } from 'vitest';
import { registerPrepared, consumePrepared } from '../sponsor/preparedTransactions.js';

const USER_A = '0x' + 'a'.repeat(64);
const USER_B = '0x' + 'b'.repeat(64);

describe('prepared transaction binding (HIGH-01 fix)', () => {
  it('accepts a token when bytes and userAddress match exactly what was registered', () => {
    const token = registerPrepared('dGVzdF9ieXRlcw==', USER_A);
    const result = consumePrepared(token, 'dGVzdF9ieXRlcw==', USER_A);
    expect(result.ok).toBe(true);
  });

  it('rejects execute bytes that were never returned by /prepare — closes the "skip /prepare entirely" gap', () => {
    // Before this fix, /execute accepted arbitrary bytes with no relation
    // to anything /prepare produced — an attacker didn't even need a
    // valid token, since none was checked at all.
    const token = registerPrepared('dGVzdF9ieXRlcw==', USER_A);
    const result = consumePrepared(token, 'c29tZXRoaW5nX2Vsc2U=', USER_A);
    expect(result.ok).toBe(false);
  });

  it('rejects an unknown token', () => {
    const result = consumePrepared('not-a-real-token', 'dGVzdF9ieXRlcw==', USER_A);
    expect(result.ok).toBe(false);
  });

  it('rejects a token issued for a different userAddress', () => {
    const token = registerPrepared('dGVzdF9ieXRlcw==', USER_A);
    const result = consumePrepared(token, 'dGVzdF9ieXRlcw==', USER_B);
    expect(result.ok).toBe(false);
  });

  it('is single-use: a second consume of the same token fails (replay protection)', () => {
    const token = registerPrepared('dGVzdF9ieXRlcw==', USER_A);
    const first = consumePrepared(token, 'dGVzdF9ieXRlcw==', USER_A);
    const second = consumePrepared(token, 'dGVzdF9ieXRlcw==', USER_A);
    expect(first.ok).toBe(true);
    expect(second.ok).toBe(false);
  });
});
