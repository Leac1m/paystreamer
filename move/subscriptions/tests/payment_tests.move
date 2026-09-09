#[test_only]
module subscriptions::payment_tests {
    use subscriptions::account;
    use subscriptions::registry;


    use subscriptions::payment;
    use subscriptions::platform;

    use sui::coin;
    use std::string;
    use std::type_name;
    use sui::object;
    use sui::test_scenario as ts;
    use sui::test_scenario;
    use sui::clock;

    public struct TEST_USDC has drop {}


    fun fresh_clock(scenario: &mut ts::Scenario): clock::Clock {
        let mut c = clock::create_for_testing(ts::ctx(scenario));
        clock::set_for_testing(&mut c, 1_000);
        c
    }

    /// Creates a platform with a single tier (`tier_index = 0`) at
    /// `tier_amount`/`frequency_ms`, then a `SubscriptionAccount<TEST_USDC>`
    /// subscribed to it. `account::create_subscription` now derives the
    /// tier's amount/frequency from a live `&Platform`, so tier setup must
    /// happen before the platform is shared (`register_platform` consumes
    /// it by value).
    fun setup_account_with_subscription(
        clock: &clock::Clock,
        scenario: &mut ts::Scenario,
        tier_amount: u64,
        frequency_ms: u64,
    ): (object::ID, object::ID) {
        let (mut platform, receipt) = platform::create_platform(
            string::utf8(b"TestPlatform"),
            string::utf8(b"d"),
            string::utf8(b"Test"),
            std::option::none(),
            clock,
            ts::ctx(scenario),
        );
        platform::create_tier(
            &mut platform,
            string::utf8(b"Tier0"),
            tier_amount,
            frequency_ms,
            type_name::with_original_ids<TEST_USDC>(),
            ts::ctx(scenario),
        );
        let platform_id = sui::object::id(&platform);

        let (mut account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            clock,
            ts::ctx(scenario),
        );

        account::create_subscription<TEST_USDC>(
            &cap,
            &mut account,
            &platform,
            0,
            3,
            clock);

        let account_id = object::id(&account);
        account::share_account<TEST_USDC>(account, cap, ts::ctx(scenario));
        platform::register_platform(platform, receipt);
        (account_id, platform_id)
    }

    #[test]
    fun test_process_due_payment_succeeds() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();
        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            1,
        );
        // Tier frequency is 1ms — advance the clock so it's actually due
        // (`platform::create_tier` no longer allows frequency_ms == 0).
        clock::set_for_testing(&mut clock, now + 1);

        ts::next_tx(&mut sc, owner);

        let mut registry = ts::take_shared<registry::Registry>(&sc);

        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        let cap = ts::take_from_address<account::AccountCap>(&sc, owner);
        let coin = coin::mint_for_testing<TEST_USDC>(100, ts::ctx(&mut sc));
        account::deposit(&mut account, coin, ts::ctx(&mut sc));
        ts::return_to_address(owner, cap);

        payment::process_due_payment<TEST_USDC>(
            &registry,
            &mut p,
            &mut account,
            &clock,
            ts::ctx(&mut sc),
        );

        assert!(account::nonce(&account) == 1, 0);
        assert!(account::subscription_total_paid(&account, platform_id) == 100, 2);
        assert!(account::subscription_payment_count(&account, platform_id) == 1, 3);

        ts::return_shared(p);
        account::destroy_account_for_testing(account);


        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x09001)]
    fun test_process_due_payment_not_due_fails() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let clock = fresh_clock(&mut sc);
        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            86_400_000,
        );

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);

        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        payment::process_due_payment<TEST_USDC>(
            &registry,
            &mut p,
            &mut account,
            &clock,
            ts::ctx(&mut sc),
        );

        ts::return_shared(p);
        account::destroy_account_for_testing(account);

        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    fun test_process_due_payment_emits_payment_processed() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();
        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            1,
        );
        clock::set_for_testing(&mut clock, now + 1);

        let _setup_effects = ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);

        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        let cap = ts::take_from_address<account::AccountCap>(&sc, owner);
        let coin = coin::mint_for_testing<TEST_USDC>(100, ts::ctx(&mut sc));
        account::deposit(&mut account, coin, ts::ctx(&mut sc));
        ts::return_to_address(owner, cap);

        payment::process_due_payment<TEST_USDC>(
            &registry,
            &mut p,
            &mut account,
            &clock,
            ts::ctx(&mut sc),
        );

        assert!(account::nonce(&account) == 1, 1);

        let payment_effects = ts::next_tx(&mut sc, owner);
        let event_count = test_scenario::num_user_events(&payment_effects);
        assert!(event_count >= 1, 2);

        ts::return_shared(p);
        account::destroy_account_for_testing(account);


        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    public struct TEST_WAL has drop {}

    #[test]
    fun test_process_routed_payment_succeeds() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();

        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100, // tier_amount (needs 100 WAL)
            1,
        );
        clock::set_for_testing(&mut clock, now + 1);

        let _setup_effects = ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);

        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        let cap = ts::take_from_address<account::AccountCap>(&sc, owner);
        // Deposit 200 USDC into the account
        let coin_usdc = coin::mint_for_testing<TEST_USDC>(200, ts::ctx(&mut sc));
        account::deposit(&mut account, coin_usdc, ts::ctx(&mut sc));
        ts::return_to_address(owner, cap);

        // Max spend allowed is 150 USDC (assuming policies pass because they are unlimited)
        let mut potato = payment::withdraw_for_route<TEST_USDC, TEST_WAL>(
            &p,
            &mut account,
            &clock,
            150,
            ts::ctx(&mut sc),
        );

        // Pull exactly the 100 USDC that will be "spent" on the swap — the
        // remaining 50 stays in the potato's escrow and auto-refunds to the
        // account at settlement (no caller-supplied "change" coin anymore).
        let swap_input = payment::extract_for_swap<TEST_USDC, TEST_WAL>(
            &mut potato, 100, ts::ctx(&mut sc),
        );
        // The swap consumes the 100 USDC — we just burn it for the test.
        swap_input.burn_for_testing();

        // "Swap" 100 USDC for 100 WAL.
        let swap_payment = coin::mint_for_testing<TEST_WAL>(100, ts::ctx(&mut sc));

        payment::process_routed_payment<TEST_USDC, TEST_WAL>(
            potato,
            &registry,
            &mut p,
            &mut account,
            swap_payment,
            &clock,
            ts::ctx(&mut sc),
        );

        // Verify nonce bumped
        assert!(account::nonce(&account) == 1, 2);
        // Verify the untouched 50 USDC left in escrow auto-refunded to the
        // account: 200 - 150 (withdrawn) + 50 (auto-refund) = 100 USDC.
        assert!(account::balance(&account) == 100, 3);

        ts::return_shared(p);

        // Empty the account balance before destruction
        let remaining_coin = account::internal_withdraw<TEST_USDC>(&mut account, 100, ts::ctx(&mut sc));
        remaining_coin.burn_for_testing();

        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x09006)] // EZeroAmount, reused as the exact-payment-required check
    fun test_process_routed_payment_wrong_amount_fails() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();

        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100, // tier_amount (needs 100 WAL)
            1,
        );
        clock::set_for_testing(&mut clock, now + 1);

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);
        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        let cap = ts::take_from_address<account::AccountCap>(&sc, owner);
        let coin_usdc = coin::mint_for_testing<TEST_USDC>(200, ts::ctx(&mut sc));
        account::deposit(&mut account, coin_usdc, ts::ctx(&mut sc));
        ts::return_to_address(owner, cap);

        let potato = payment::withdraw_for_route<TEST_USDC, TEST_WAL>(
            &p,
            &mut account,
            &clock,
            150,
            ts::ctx(&mut sc),
        );

        // Tier needs exactly 100 WAL — provide 99 and expect the exact-payment abort.
        let swap_payment = coin::mint_for_testing<TEST_WAL>(99, ts::ctx(&mut sc));

        payment::process_routed_payment<TEST_USDC, TEST_WAL>(
            potato,
            &registry,
            &mut p,
            &mut account,
            swap_payment,
            &clock,
            ts::ctx(&mut sc),
        );

        ts::return_shared(p);
        account::destroy_account_for_testing(account);

        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x09007)] // EInvalidPotato
    fun test_process_routed_payment_wrong_account_fails() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();

        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            1,
        );
        // A second, unrelated account/platform — the potato below is scoped
        // to the first account_id/platform_id and must not settle against it.
        let (other_account_id, _other_platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            1,
        );
        clock::set_for_testing(&mut clock, now + 1);

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);
        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut other_account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, other_account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        let cap = ts::take_from_address<account::AccountCap>(&sc, owner);
        let coin_usdc = coin::mint_for_testing<TEST_USDC>(200, ts::ctx(&mut sc));
        account::deposit(&mut account, coin_usdc, ts::ctx(&mut sc));
        ts::return_to_address(owner, cap);

        let potato = payment::withdraw_for_route<TEST_USDC, TEST_WAL>(
            &p,
            &mut account,
            &clock,
            150,
            ts::ctx(&mut sc),
        );

        let swap_payment = coin::mint_for_testing<TEST_WAL>(100, ts::ctx(&mut sc));

        // Settling against `other_account` (not the account the potato was
        // minted for) must abort with EInvalidPotato.
        payment::process_routed_payment<TEST_USDC, TEST_WAL>(
            potato,
            &registry,
            &mut p,
            &mut other_account,
            swap_payment,
            &clock,
            ts::ctx(&mut sc),
        );

        ts::return_shared(p);
        account::destroy_account_for_testing(account);
        account::destroy_account_for_testing(other_account);

        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    fun test_process_due_payment_insufficient_balance() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();
        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            1,
        );
        clock::set_for_testing(&mut clock, now + 1);

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);

        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        // Intentionally DO NOT deposit funds, so balance is 0.

        // Call process_due_payment 3 times to trigger the auto-pause
        payment::process_due_payment<TEST_USDC>(
            &registry,
            &mut p,
            &mut account,
            &clock,
            ts::ctx(&mut sc),
        );

        // Assert attempt count is 1
        assert!(account::subscription_status(&account, platform_id) == 0, 1); // Still active

        payment::process_due_payment<TEST_USDC>(
            &registry,
            &mut p,
            &mut account,
            &clock,
            ts::ctx(&mut sc),
        );

        payment::process_due_payment<TEST_USDC>(
            &registry,
            &mut p,
            &mut account,
            &clock,
            ts::ctx(&mut sc),
        );

        // After 3 failures, status should be paused (1)
        assert!(account::subscription_status(&account, platform_id) == 1, 2);
        // has_active_subscription should return false!
        assert!(!account::has_active_subscription(&account, platform_id), 3);

        ts::return_shared(p);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    // === Regression: fund-theft / double-settlement / paused-account fixes ===

    #[test]
    #[expected_failure(abort_code = 0x09008)] // ESameCoinType
    fun test_withdraw_for_route_same_coin_type_fails() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let clock = fresh_clock(&mut sc);
        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            1,
        );

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);
        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        // Same-currency routing must be rejected — this check runs before
        // even the can_bill/policy checks, so the account need not be due.
        let potato = payment::withdraw_for_route<TEST_USDC, TEST_USDC>(
            &p,
            &mut account,
            &clock,
            50,
            ts::ctx(&mut sc),
        );

        // Unreachable at runtime (the call above always aborts first), but
        // `RoutingPotato` has no `drop`, so it must still be consumed for
        // this function to typecheck — settle it through the one function
        // that takes a `RoutingPotato` by value.
        payment::process_routed_payment<TEST_USDC, TEST_USDC>(
            potato,
            &registry,
            &mut p,
            &mut account,
            coin::mint_for_testing<TEST_USDC>(100, ts::ctx(&mut sc)),
            &clock,
            ts::ctx(&mut sc),
        );

        ts::return_shared(p);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x09009)] // EStaleNonce
    fun test_process_routed_payment_stale_nonce_fails() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();
        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100, // tier_amount (100 WAL)
            1,
        );
        clock::set_for_testing(&mut clock, now + 1);

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);
        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        let cap = ts::take_from_address<account::AccountCap>(&sc, owner);
        let coin_usdc = coin::mint_for_testing<TEST_USDC>(300, ts::ctx(&mut sc));
        account::deposit(&mut account, coin_usdc, ts::ctx(&mut sc));
        ts::return_to_address(owner, cap);

        // Open two potatoes for the same due subscription before either settles.
        let mut potato1 = payment::withdraw_for_route<TEST_USDC, TEST_WAL>(
            &p, &mut account, &clock, 100, ts::ctx(&mut sc),
        );
        let potato2 = payment::withdraw_for_route<TEST_USDC, TEST_WAL>(
            &p, &mut account, &clock, 100, ts::ctx(&mut sc),
        );

        // Settle the first — this bumps the subscription's nonce via
        // `record_payment`, invalidating every other open potato for the
        // same billing cycle.
        let swap_input1 = payment::extract_for_swap<TEST_USDC, TEST_WAL>(
            &mut potato1, 100, ts::ctx(&mut sc),
        );
        swap_input1.burn_for_testing();
        let swap_payment1 = coin::mint_for_testing<TEST_WAL>(100, ts::ctx(&mut sc));
        payment::process_routed_payment<TEST_USDC, TEST_WAL>(
            potato1, &registry, &mut p, &mut account, swap_payment1, &clock, ts::ctx(&mut sc),
        );
        assert!(account::subscription_nonce(&account, platform_id) == 1, 0);

        // The second potato captured the pre-settlement nonce — settling it
        // now must abort with EStaleNonce.
        let swap_payment2 = coin::mint_for_testing<TEST_WAL>(100, ts::ctx(&mut sc));
        payment::process_routed_payment<TEST_USDC, TEST_WAL>(
            potato2, &registry, &mut p, &mut account, swap_payment2, &clock, ts::ctx(&mut sc),
        );

        ts::return_shared(p);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x09001)] // ENotDue: can_bill is false for a paused account.
    fun test_process_due_payment_on_paused_account_fails() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();
        let (account_id, platform_id) = setup_account_with_subscription(
            &clock,
            &mut sc,
            100,
            1,
        );
        clock::set_for_testing(&mut clock, now + 1);

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);
        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p = ts::take_shared_by_id<platform::Platform>(&mut sc, platform_id);

        let cap = ts::take_from_address<account::AccountCap>(&sc, owner);
        let coin = coin::mint_for_testing<TEST_USDC>(100, ts::ctx(&mut sc));
        account::deposit(&mut account, coin, ts::ctx(&mut sc));

        // Pause the account via its cap. The subscription itself is still
        // active and due, but `can_bill` must now return false because the
        // account itself is paused — closing the gap where a permissionless
        // caller could keep billing a paused account's still-"due" subs.
        account::pause_account<TEST_USDC>(&cap, &mut account);
        ts::return_to_address(owner, cap);

        payment::process_due_payment<TEST_USDC>(
            &registry,
            &mut p,
            &mut account,
            &clock,
            ts::ctx(&mut sc),
        );

        ts::return_shared(p);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x09005)] // EPolicyViolation: persisted monthly limiter must remember prior consumption.
    fun test_persisted_monthly_limiter_blocks_second_platform() {
        let owner = @0xA;
        let mut sc = ts::begin(owner);
        registry::init_for_testing(ts::ctx(&mut sc));
        let mut clock = fresh_clock(&mut sc);
        let now = clock.timestamp_ms();

        // Two platforms, each with a tier billing 60, against the same
        // account with monthly_max = 100. Individually 60 <= 100 looks fine
        // to a *fresh* limiter, but the persisted per-account limiter must
        // remember the first 60 was already consumed this window.
        let (mut platform1, receipt1) = platform::create_platform(
            string::utf8(b"Platform1"),
            string::utf8(b"d"),
            string::utf8(b"Test"),
            std::option::none(),
            &clock,
            ts::ctx(&mut sc),
        );
        platform::create_tier(
            &mut platform1,
            string::utf8(b"Tier0"),
            60,
            1,
            type_name::with_original_ids<TEST_USDC>(),
            ts::ctx(&mut sc),
        );
        let platform1_id = sui::object::id(&platform1);

        let (mut platform2, receipt2) = platform::create_platform(
            string::utf8(b"Platform2"),
            string::utf8(b"d"),
            string::utf8(b"Test"),
            std::option::none(),
            &clock,
            ts::ctx(&mut sc),
        );
        platform::create_tier(
            &mut platform2,
            string::utf8(b"Tier0"),
            60,
            1,
            type_name::with_original_ids<TEST_USDC>(),
            ts::ctx(&mut sc),
        );
        let platform2_id = sui::object::id(&platform2);

        let (mut account, cap) = account::create_account<TEST_USDC>(
            account::new_policy_set(0, 100, 0, 0), // monthly_max = 100
            &clock,
            ts::ctx(&mut sc),
        );
        account::create_subscription<TEST_USDC>(&cap, &mut account, &platform1, 0, 3, &clock);
        account::create_subscription<TEST_USDC>(&cap, &mut account, &platform2, 0, 3, &clock);

        let coin = coin::mint_for_testing<TEST_USDC>(200, ts::ctx(&mut sc));
        account::deposit(&mut account, coin, ts::ctx(&mut sc));

        let account_id = object::id(&account);
        account::share_account<TEST_USDC>(account, cap, ts::ctx(&mut sc));
        platform::register_platform(platform1, receipt1);
        platform::register_platform(platform2, receipt2);

        clock::set_for_testing(&mut clock, now + 1);

        ts::next_tx(&mut sc, owner);

        let registry = ts::take_shared<registry::Registry>(&sc);
        let mut account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let mut p1 = ts::take_shared_by_id<platform::Platform>(&sc, platform1_id);
        let mut p2 = ts::take_shared_by_id<platform::Platform>(&sc, platform2_id);

        // First platform's charge succeeds and consumes 60 of the 100
        // monthly cap.
        payment::process_due_payment<TEST_USDC>(
            &registry, &mut p1, &mut account, &clock, ts::ctx(&mut sc),
        );
        assert!(account::subscription_total_paid(&account, platform1_id) == 60, 0);

        // Second platform's charge (also 60, individually within any
        // single per-tx/monthly cap) must fail because the *persisted*
        // limiter still remembers the first 60 consumed this window.
        payment::process_due_payment<TEST_USDC>(
            &registry, &mut p2, &mut account, &clock, ts::ctx(&mut sc),
        );

        ts::return_shared(p1);
        ts::return_shared(p2);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        ts::return_shared(registry);
        sc.end();
    }
}
