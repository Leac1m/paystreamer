/// `subscriptions::scheduler` — the permissionless payment scheduler.
///
/// This module provides the entry points for external callers (schedulers)
/// to trigger due payments. 
///
/// ## Authority model
///
/// Scheduling functions are **permissionless**: any caller can submit a PTB
/// calling `process_due_payment` or the routed payment flow.
/// The functions rely on the underlying `payment` module to enforce
/// subscription schedules, policies, and circuit breakers.
///
/// Schedulers are incentivized with a 1% protocol fee for successful executions.
#[allow(lint(share_owned))]
module subscriptions::scheduler {
    use sui::object;
    use sui::transfer;
    use sui::event;
    use sui::tx_context::TxContext;
    use sui::clock::Clock;
    use subscriptions::account::{Self, SubscriptionAccount};
    use subscriptions::platform::{Self, Platform};
    use subscriptions::payment::{Self, RoutingPotato};
    use sui::coin::Coin;

    // === Events ===
    //
    // All events carry a `v: u16 = 2` field for indexer discrimination
    // changes.

    /// Emitted on every successful `process_due_payment`. The
    /// `account_id` and `platform_id` are the canonical handles; the
    /// `submitted_by` field is the gas-paying address (any caller
    /// pair this event with the `PaymentProcessed` event emitted
    /// by `payment.move` for the full state transition.
    public struct DuePaymentSubmitted has copy, drop {
        account_id: object::ID,
        platform_id: object::ID,
        submitted_by: address,
        v: u16,
    }

    // === PaymentScheduler ===

    /// The shared on-chain scheduler. Mints exactly once at
    /// `init`; thereafter every due payment is submitted through it.
    /// The object is `key`-only — its `id` is the canonical handle
    /// off-chain indexers observe.
    public struct PaymentScheduler has key {
        id: object::UID,
        /// Timestamp (ms) of the most recent successful
        /// `process_due_payment`. Useful for off-chain indexers
        /// that want to detect a stalled scheduler.
        last_processed_at: u64,
        /// Schema version (currently `2`).
        version: u16,
    }

    /// One-time witness required by the Sui VM's `init` signature
    /// (per E02003). The VM requires the first parameter of `init`
    /// to be a struct named after the module with the OTW shape
    /// (upper-case of the module name, no fields, `drop`). We do
    /// not use the witness for anything beyond satisfying the
    /// signature; the actual scheduler is built by value.
    public struct SCHEDULER has drop {}

    // === init ===

    /// One-time init. The Sui VM injects the `SCHEDULER` one-time
    /// witness exactly once at first publish; that witness is the
    /// signal that this is the genuine init call. We use it to
    /// satisfy the framework's strict `init` signature
    /// (E02003 forbids parameters other than the OTW + `&mut
    /// TxContext`).
    ///
    /// The scheduler is shared so any PTB can take `&mut` on it.
    fun init(_otw: SCHEDULER, ctx: &mut TxContext) {
        let scheduler = PaymentScheduler {
            id: object::new(ctx),
            last_processed_at: 0,
            version: 2,
        };
        transfer::share_object(scheduler);
    }

    // === process_due_payment (permissionless entry point) ===

    /// Permissionless entry point. Anyone can call this; the
    /// function is gated by the downstream checks in
    /// `payment::process_due_payment` (schedule, amount,
    /// per-platform rate limiters, per-account policy eval).
    ///
    ///  1. Delegate to `payment::process_due_payment` (which runs the
    ///     address-balance payment flow).
    ///  2. Stamp `last_processed_at = clock.timestamp_ms()`.
    ///  3. Emit `DuePaymentSubmitted` with the post-state ids and
    ///     the gas-paying sender.
    ///
    /// #### Aborts
    /// - Any abort from `payment::process_due_payment` (e.g.
    ///   `ENotDue`, `EPolicyViolation`, `EZeroAmount`).
    public fun process_due_payment<T>(
        registry: &subscriptions::registry::Registry,
        scheduler: &mut PaymentScheduler,
        platform: &mut Platform,
        account: &mut SubscriptionAccount<T>,
        clock: &Clock,
        ctx: &mut TxContext,
    ) {
        let account_id = object::id(account);
        let platform_id = object::id(platform);

        // Delegate to payment.move. The actual payment transfer
        // happens inside that function using the address-balance model.
        payment::process_due_payment(
            registry,
            platform,
            account,
            clock,
            ctx,
        );

        scheduler.last_processed_at = clock.timestamp_ms();
        event::emit(DuePaymentSubmitted {
            account_id,
            platform_id,
            submitted_by: ctx.sender(),
            v: 2,
        });
    }
    // === Routed Payments ===

    /// Step 1 of a routed payment. The scheduler withdraws `max_spend` of
    /// `FundingCoin` into the returned potato's escrow, to perform an
    /// off-chain or DEX swap into `PlatformCoin` via `extract_for_swap`.
    public fun withdraw_for_route<FundingCoin, PlatformCoin>(
        _scheduler: &mut PaymentScheduler,
        platform: &mut Platform,
        account: &mut SubscriptionAccount<FundingCoin>,
        clock: &Clock,
        max_spend: u64,
        ctx: &mut TxContext,
    ): RoutingPotato<FundingCoin, PlatformCoin> {
        payment::withdraw_for_route(
            platform,
            account,
            clock,
            max_spend,
            ctx,
        )
    }

    /// Pulls `amount` of `FundingCoin` out of the potato's escrow as a
    /// spendable `Coin`, to feed to a DEX/swap step. See
    /// `payment::extract_for_swap`.
    public fun extract_for_swap<FundingCoin, PlatformCoin>(
        _scheduler: &mut PaymentScheduler,
        potato: &mut RoutingPotato<FundingCoin, PlatformCoin>,
        amount: u64,
        ctx: &mut TxContext,
    ): Coin<FundingCoin> {
        payment::extract_for_swap(potato, amount, ctx)
    }

    /// Returns unspent swap proceeds back into the potato's escrow. See
    /// `payment::refund_to_potato`.
    public fun refund_to_potato<FundingCoin, PlatformCoin>(
        _scheduler: &mut PaymentScheduler,
        potato: &mut RoutingPotato<FundingCoin, PlatformCoin>,
        refund: Coin<FundingCoin>,
    ) {
        payment::refund_to_potato(potato, refund)
    }

    /// Step 2 of a routed payment. The scheduler consumes the `RoutingPotato`
    /// and settles the payment by providing the `Coin<PlatformCoin>` — any
    /// `FundingCoin` value still in the potato's escrow (whatever wasn't
    /// pulled via `extract_for_swap`) is refunded to the account automatically.
    public fun process_routed_payment<FundingCoin, PlatformCoin>(
        registry: &subscriptions::registry::Registry,
        scheduler: &mut PaymentScheduler,
        potato: RoutingPotato<FundingCoin, PlatformCoin>,
        platform: &mut Platform,
        account: &mut SubscriptionAccount<FundingCoin>,
        coin: Coin<PlatformCoin>,
        clock: &Clock,
        ctx: &mut TxContext,
    ) {
        let account_id = object::id(account);
        let platform_id = object::id(platform);

        payment::process_routed_payment(
            potato,
            registry,
            platform,
            account,
            coin,
            clock,
            ctx,
        );

        scheduler.last_processed_at = clock.timestamp_ms();
        event::emit(DuePaymentSubmitted {
            account_id,
            platform_id,
            submitted_by: ctx.sender(),
            v: 2,
        });
    }

    // === Accessors (view) ===

    /// Timestamp (ms) of the most recent successful
    /// `process_due_payment`. `0` if no payment has ever been
    /// processed by this scheduler. Off-chain indexers use this to
    /// detect a stalled scheduler (e.g. a missing automated submitter).
    public fun last_processed_at(scheduler: &PaymentScheduler): u64 {
        scheduler.last_processed_at
    }

    /// Schema version. Currently `2`.
    public fun version(scheduler: &PaymentScheduler): u16 {
        scheduler.version
    }

    /// Test-only constructor. Mirrors `init` but returns the
    /// `PaymentScheduler` by value without going through the
    /// shared-object protocol.
    ///
    /// `PaymentScheduler` is `key`-only (no `drop`), so unit tests
    /// need an explicit way to construct one. The companion
    /// `destroy_for_testing` handles disposal.
    #[test_only]
    public fun new_scheduler_for_testing(ctx: &mut TxContext): PaymentScheduler {
        PaymentScheduler {
            id: object::new(ctx),
            last_processed_at: 0,
            version: 2,
        }
    }

    /// Test-only helper to share a `PaymentScheduler` produced by
    /// `new_scheduler_for_testing`. Required because Sui's
    /// E02009 rule restricts `share_object` to the module that
    /// declares the object. Tests share so subsequent txs can
    /// take the scheduler by ID.
    #[test_only]
    public fun share_for_testing(scheduler: PaymentScheduler) {
        transfer::share_object(scheduler);
    }

    /// Test-only destructor. `PaymentScheduler` has `key` but not
    /// `drop`, so unit tests need an explicit way to dispose of
    /// schedulers they constructed.
    #[test_only]
    public fun destroy_for_testing(scheduler: PaymentScheduler) {
        let PaymentScheduler {
            id,
            last_processed_at: _,
            version: _,
        } = scheduler;
        object::delete(id);
    }
}
