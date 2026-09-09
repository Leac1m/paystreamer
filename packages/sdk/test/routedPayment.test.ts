import { describe, it, expect, vi } from 'vitest';
import { Transaction } from '@mysten/sui/transactions';
import { buildProcessRoutedPaymentTx } from '../src/core/transactions';

describe('buildProcessRoutedPaymentTx', () => {
  const baseParams = {
    packageId: '0xPKG',
    registryId: '0xREGISTRY',
    clockId: '0x6',
    fundingCoinType: '0xPKG::usdc::USDC',
    platformCoinType: '0xPKG::pusd::PUSD',
    accountId: '0xACCOUNT',
    platformId: '0xPLATFORM',
    platformInitVersion: 1,
    schedulerId: '0xSCHEDULER',
    schedulerInitVersion: 1,
    maxSpend: 100_000_000n,
  };

  it('withdraws into an escrowed potato, extracts via extract_for_swap, and settles with no caller-supplied change argument', () => {
    // The withdrawn value now stays in a package-controlled `RoutingPotato`
    // escrow instead of being handed to the caller as a free coin — this is
    // the fix for the fund-theft finding (a caller could previously lie
    // about how much "change" was left over). `performSwap` gets helper
    // functions instead of a raw coin.
    const tx = new Transaction();
    const moveCallSpy = vi.spyOn(tx, 'moveCall');

    let capturedExtractedCoin: any;
    const performSwap = vi.fn().mockImplementation((extractForSwap: (amount: bigint) => any, refundToPotato: (coin: any) => void) => {
      capturedExtractedCoin = extractForSwap(baseParams.maxSpend);
      refundToPotato(tx.pure.u64(0));
      return { platformCoin: tx.pure.u64(0) };
    });

    buildProcessRoutedPaymentTx({ tx, ...baseParams, performSwap });

    expect(performSwap).toHaveBeenCalledTimes(1);
    expect(capturedExtractedCoin).toBeDefined();

    const targets = moveCallSpy.mock.calls.map((call) => (call[0] as any).target);
    expect(targets).toEqual([
      '0xPKG::scheduler::withdraw_for_route',
      '0xPKG::scheduler::extract_for_swap',
      '0xPKG::scheduler::refund_to_potato',
      '0xPKG::scheduler::process_routed_payment',
    ]);

    const withdrawCall = moveCallSpy.mock.calls.find((c) => (c[0] as any).target === '0xPKG::scheduler::withdraw_for_route')![0] as any;
    expect(withdrawCall.typeArguments).toEqual([baseParams.fundingCoinType, baseParams.platformCoinType]);
    // arguments: [schedulerRef, platformRef, account, clock, maxSpend] — no limiters argument anymore.
    expect(withdrawCall.arguments).toHaveLength(5);

    const extractCall = moveCallSpy.mock.calls.find((c) => (c[0] as any).target === '0xPKG::scheduler::extract_for_swap')![0] as any;
    // arguments: [schedulerRef, potato, amount]
    expect(extractCall.arguments).toHaveLength(3);

    const refundCall = moveCallSpy.mock.calls.find((c) => (c[0] as any).target === '0xPKG::scheduler::refund_to_potato')![0] as any;
    // arguments: [schedulerRef, potato, refundCoin]
    expect(refundCall.arguments).toHaveLength(3);

    const settleCall = moveCallSpy.mock.calls.find((c) => (c[0] as any).target === '0xPKG::scheduler::process_routed_payment')![0] as any;
    expect(settleCall.typeArguments).toEqual([baseParams.fundingCoinType, baseParams.platformCoinType]);
    // arguments: [registry, schedulerRef, potato, platformRef, account, platformCoin, clock] — no
    // fundingChange argument anymore; unspent escrow auto-refunds on-chain.
    expect(settleCall.arguments).toHaveLength(7);

    // The same potato flows through withdraw -> extract -> refund -> settle.
    const withdrawPotato = moveCallSpy.mock.results[0].value;
    expect(extractCall.arguments[1]).toBe(withdrawPotato);
    expect(refundCall.arguments[1]).toBe(withdrawPotato);
    expect(settleCall.arguments[2]).toBe(withdrawPotato);
  });
});
