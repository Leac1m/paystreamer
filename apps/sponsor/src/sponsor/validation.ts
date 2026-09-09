import { Transaction } from '@mysten/sui/transactions';
import { PACKAGE_ID, PUSD_PACKAGE_ID } from '../lib/config.js';

// ALLOWED_TARGETS: List of Move function targets that the sponsor will accept.
// Built from the configured PACKAGE_ID/PUSD_PACKAGE_ID rather than hardcoded
// literals, so it can't silently drift out of sync with whatever package is
// actually deployed the way it previously did (a stale package ID here meant
// every real transaction was rejected, even though PACKAGE_ID itself was
// configured correctly via env var). Function names match what
// @paystreamer/sdk's transaction builders (packages/sdk/src/core/transactions.ts)
// actually call — verified against that file directly, not assumed.
export const ALLOWED_TARGETS = [
  // Move stdlib — buildCreateTierTx (packages/sdk/src/core/transactions.ts)
  // calls this directly to construct the TypeName argument create_tier
  // needs for a tier's denomination. Not a PayStreamer contract call, so
  // it isn't built from PACKAGE_ID — it's the same fixed address (0x1)
  // on every network. Must be the fully-padded 32-byte form: verified
  // live that command.MoveCall.package normalizes "0x1" to
  // "0x000...0001" — a bare "0x1" here silently never matches.
  "0x0000000000000000000000000000000000000000000000000000000000000001::type_name::get",

  // pusd module
  `${PUSD_PACKAGE_ID}::pusd::mint`,

  // account module
  `${PACKAGE_ID}::account::empty_policy_set`,
  `${PACKAGE_ID}::account::create_account`,
  `${PACKAGE_ID}::account::share_account`,
  `${PACKAGE_ID}::account::deposit`,
  `${PACKAGE_ID}::account::withdraw`,
  `${PACKAGE_ID}::account::create_subscription`,
  `${PACKAGE_ID}::account::pause_subscription`,
  `${PACKAGE_ID}::account::resume_subscription`,
  `${PACKAGE_ID}::account::cancel_subscription`,

  // scheduler module
  `${PACKAGE_ID}::scheduler::process_due_payment`,
  `${PACKAGE_ID}::scheduler::withdraw_for_route`,
  `${PACKAGE_ID}::scheduler::extract_for_swap`,
  `${PACKAGE_ID}::scheduler::refund_to_potato`,
  `${PACKAGE_ID}::scheduler::process_routed_payment`,

  // platform module
  `${PACKAGE_ID}::platform::create_platform`,
  `${PACKAGE_ID}::platform::register_platform`,
  `${PACKAGE_ID}::platform::create_tier`,
  `${PACKAGE_ID}::platform::deactivate_tier_by_index`,
  `${PACKAGE_ID}::platform::propose_treasury_change`,
  `${PACKAGE_ID}::platform::accept_treasury_change`,
  `${PACKAGE_ID}::platform::cancel_treasury_change`,
];

// PTB command kinds the sponsor will ever build/sign for. `Publish` and
// `Upgrade` are never legitimate here and are rejected by omission.
// `SplitCoins`/`MergeCoins`/`TransferObjects`/`MakeMoveVec` are legitimate
// (e.g. `buildCreateAccountTx`'s SUI-deposit path does
// `tx.splitCoins(tx.gas, ...)` then feeds the result into an allowlisted
// `deposit` moveCall) but are taint-tracked below so a value derived from
// `GasCoin` can never reach `TransferObjects`.
const ALLOWED_COMMAND_KINDS = new Set([
  'MoveCall',
  'SplitCoins',
  'MergeCoins',
  'TransferObjects',
  'MakeMoveVec',
]);

type PtbArgument = { $kind?: string; Input?: number; Result?: number; NestedResult?: [number, number] };

/** A stable string key identifying one PTB argument/value reference. */
function argumentKey(arg: PtbArgument): string {
  switch (arg.$kind) {
    case 'GasCoin':
      return 'GasCoin';
    case 'Input':
      return `Input:${arg.Input}`;
    case 'Result':
      return `Result:${arg.Result}`;
    case 'NestedResult':
      return `NestedResult:${arg.NestedResult?.[0]}.${arg.NestedResult?.[1]}`;
    default:
      // Unrecognized argument shape — treat conservatively as its own
      // unique, never-matching key rather than throwing, so a genuinely
      // novel argument kind can't silently bypass taint tracking by
      // colliding with a real key.
      return `Unknown:${JSON.stringify(arg)}`;
  }
}

/**
 * Validates the full PTB command graph, not just `MoveCall` targets.
 *
 * Once the sponsor calls `setGasOwner`/`setGasPayment` (see
 * `prepareTransaction` in service.ts), `GasCoin` in this PTB refers to the
 * SPONSOR's own coin, not the caller's. The previous version of this
 * function only rejected disallowed `MoveCall` targets — a PTB built
 * entirely from `SplitCoins(GasCoin)` + `TransferObjects`, with no
 * `MoveCall` at all, passed validation untouched and let any caller drain
 * the sponsor's gas coin directly. This version rejects any command kind
 * outside a fixed allowlist, and taint-tracks every value that traces back
 * to `GasCoin` through `SplitCoins`/`MergeCoins`/`MakeMoveVec`, rejecting
 * the transaction if a tainted value ever reaches `TransferObjects`.
 * Legitimate flows that split `GasCoin` (e.g. a SUI-denominated deposit)
 * always feed the split coin into an allowlisted `deposit` moveCall, never
 * straight to `TransferObjects`, so this doesn't affect them.
 *
 * @param transaction The Transaction object to validate
 * @throws Error if any command kind is disallowed, any Move call target is
 *   not in ALLOWED_TARGETS, or a gas-derived value reaches `TransferObjects`.
 */
export function validateMoveCalls(transaction: Transaction): void {
  // getData() is the public, documented snapshot API. The previous version
  // reached into `(transaction as any)._transaction?.kind?.commands`, an
  // internal field that doesn't exist on this SDK version's Transaction
  // class — it always hit the "could not extract commands" warning branch
  // and returned without validating anything, silently sponsoring calls to
  // *any* Move function regardless of ALLOWED_TARGETS.
  const commands = transaction.getData().commands;

  const tainted = new Set<string>(['GasCoin']);

  for (let i = 0; i < commands.length; i++) {
    const command: any = commands[i];
    const kind = command.$kind;

    if (!kind || !ALLOWED_COMMAND_KINDS.has(kind)) {
      throw new Error(`PTB command kind "${kind}" is not allowed`);
    }

    if (kind === 'MoveCall' && command.MoveCall) {
      const { package: pkg, module, function: fn } = command.MoveCall;
      const target = `${pkg}::${module}::${fn}`;

      if (!ALLOWED_TARGETS.includes(target)) {
        throw new Error(`Move call target "${target}" is not in ALLOWED_TARGETS`);
      }
      // A MoveCall consumes its arguments into an opaque Move value —
      // none of our allowlisted functions return something derived from
      // gas, so taint doesn't propagate through a MoveCall's results.
    } else if (kind === 'SplitCoins' && command.SplitCoins) {
      const { coin, amounts } = command.SplitCoins;
      if (tainted.has(argumentKey(coin))) {
        // Every output of splitting a tainted coin is itself tainted.
        // Addressed as NestedResult[i, j] (j = index into `amounts`) when
        // used elsewhere in the PTB; also mark the bare Result form some
        // SDK call sites use for a single-output split.
        (amounts ?? []).forEach((_: unknown, j: number) => tainted.add(`NestedResult:${i}.${j}`));
        tainted.add(`Result:${i}`);
      }
    } else if (kind === 'MergeCoins' && command.MergeCoins) {
      const { destination, sources } = command.MergeCoins;
      const incomingTaint =
        tainted.has(argumentKey(destination)) ||
        (sources ?? []).some((s: PtbArgument) => tainted.has(argumentKey(s)));
      if (incomingTaint) {
        // MergeCoins has no output argument — it mutates `destination` in
        // place, so mark the destination reference itself tainted (gas
        // value has flowed into whatever object that reference names).
        tainted.add(argumentKey(destination));
      }
    } else if (kind === 'MakeMoveVec' && command.MakeMoveVec) {
      const elements = command.MakeMoveVec.elements ?? command.MakeMoveVec.objects ?? [];
      if (elements.some((e: PtbArgument) => tainted.has(argumentKey(e)))) {
        tainted.add(`Result:${i}`);
      }
    } else if (kind === 'TransferObjects' && command.TransferObjects) {
      const { objects } = command.TransferObjects;
      for (const obj of objects ?? []) {
        if (tainted.has(argumentKey(obj))) {
          throw new Error('PTB transfers a value derived from GasCoin — rejected');
        }
      }
    }
  }
}

/**
 * Validates the transaction bytes directly
 * @param transactionBytes Base64 encoded transaction bytes
 */
export function validateTransactionBytes(transactionBytes: Uint8Array): void {
  if (!transactionBytes || transactionBytes.length === 0) {
    throw new Error('Transaction bytes are empty');
  }
}
