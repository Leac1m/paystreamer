import { describe, it, expect } from 'vitest';
import { Transaction } from '@mysten/sui/transactions';
import { validateMoveCalls, ALLOWED_TARGETS } from '../sponsor/validation.js';
import { PACKAGE_ID } from '../lib/config.js';

const ATTACKER_ADDRESS = '0x' + 'a'.repeat(64);
const DEPOSIT_TARGET = ALLOWED_TARGETS.find((t) => t.endsWith('::account::deposit'))!;

describe('validateMoveCalls', () => {
  it('accepts a PTB whose only command is an allowlisted MoveCall', () => {
    const tx = new Transaction();
    tx.moveCall({
      target: DEPOSIT_TARGET,
      typeArguments: ['0x2::sui::SUI'],
      arguments: [tx.object('0x' + '1'.repeat(64)), tx.object('0x' + '2'.repeat(64))],
    });

    expect(() => validateMoveCalls(tx)).not.toThrow();
  });

  it('rejects a MoveCall to a target outside ALLOWED_TARGETS', () => {
    const tx = new Transaction();
    tx.moveCall({
      target: `${PACKAGE_ID}::account::totally_not_a_real_function`,
      arguments: [],
    });

    expect(() => validateMoveCalls(tx)).toThrow(/not in ALLOWED_TARGETS/);
  });

  it('rejects the audit PoC: SplitCoins(GasCoin) + TransferObjects with no MoveCall at all', () => {
    // This is exactly the exploit HIGH-01 described: a PTB that never
    // touches a disallowed (or any) MoveCall, so the old target-only
    // check had nothing to reject, while still draining the sponsor's
    // gas coin straight to an attacker-controlled address.
    const tx = new Transaction();
    const [stolen] = tx.splitCoins(tx.gas, [tx.pure.u64(1_000_000_000n)]);
    tx.transferObjects([stolen], tx.pure.address(ATTACKER_ADDRESS));

    expect(() => validateMoveCalls(tx)).toThrow(/GasCoin/);
  });

  it('rejects transferring the raw GasCoin object directly', () => {
    const tx = new Transaction();
    tx.transferObjects([tx.gas], tx.pure.address(ATTACKER_ADDRESS));

    expect(() => validateMoveCalls(tx)).toThrow(/GasCoin/);
  });

  it('rejects a gas-derived coin laundered through MergeCoins before TransferObjects', () => {
    const tx = new Transaction();
    const [split] = tx.splitCoins(tx.gas, [tx.pure.u64(1_000_000n)]);
    const legitCoin = tx.object('0x' + '3'.repeat(64));
    tx.mergeCoins(legitCoin, [split]);
    tx.transferObjects([legitCoin], tx.pure.address(ATTACKER_ADDRESS));

    expect(() => validateMoveCalls(tx)).toThrow(/GasCoin/);
  });

  it('allows the legitimate SUI-deposit pattern: SplitCoins(GasCoin) feeding an allowlisted deposit call', () => {
    // Mirrors packages/sdk/src/core/transactions.ts's buildCreateAccountTx
    // SUI-denomination path — splitting the payer's own gas coin to fund
    // a deposit is legitimate; it just must never reach TransferObjects.
    const tx = new Transaction();
    const [splitCoin] = tx.splitCoins(tx.gas, [tx.pure.u64(1_000_000n)]);
    tx.moveCall({
      target: DEPOSIT_TARGET,
      typeArguments: ['0x2::sui::SUI'],
      arguments: [tx.object('0x' + '1'.repeat(64)), splitCoin],
    });

    expect(() => validateMoveCalls(tx)).not.toThrow();
  });

  it('rejects a disallowed command kind such as Publish', () => {
    const tx = new Transaction();
    // Hand-construct a Publish-kind command the way the real builder
    // would emit one, without needing real module bytecode — we only
    // need `$kind` to reach the validator's command-kind switch.
    (tx as any).getData = () => ({
      commands: [{ $kind: 'Publish', Publish: { modules: [], dependencies: [] } }],
    });

    expect(() => validateMoveCalls(tx)).toThrow(/not allowed/);
  });
});
