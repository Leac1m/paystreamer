#[test_only]
module subscriptions::account_tests {
    use subscriptions::account::{Self, AccountStatus, PolicySet, AccountCap};
    use subscriptions::subscription::{Self, Subscription};
    use subscriptions::platform;
    use std::type_name;
    use std::string;
    use sui::object;
    use sui::test_scenario as ts;
    use sui::clock;
    use sui::vec_map;

    public struct TEST_USDC has drop {}
    public struct TEST_WAL has drop {}



    #[allow(unused_function)]
    fun make_sub(
        platform_id: object::ID,
        status: u8,
        _scenario: &mut ts::Scenario,
    ): Subscription {
        let now = 0;
        subscription::new_for_testing(
            platform_id,
            0,
            100,
            86_400_000,
            status,
            86_400_000,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            now,
            now,
        )
    }

    #[test]
    fun test_create_account_with_registered_coin_succeeds() {
        let mut sc = ts::begin(@0xA);
        let clock = clock::create_for_testing(ts::ctx(&mut sc));

        let (account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            &clock,
            ts::ctx(&mut sc),
        );

        assert!(account::account_cap_id(&cap) == object::id(&account), 0);
        assert!(account::version(&account) == 2, 2);
        assert!(account::nonce(&account) == 0, 3);
        assert!(account::subscription_count(&account) == 0, 4);
        assert!(account::is_active(account::status(&account)), 5);

        let tn = account::account_type(&account);
        let expected = type_name::with_original_ids<TEST_USDC>();
        assert!(tn == expected, 6);

        account::destroy_account_cap_for_testing(cap);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    fun test_update_policies_replaces_wholesale() {
        let mut sc = ts::begin(@0xA);
        let clock = clock::create_for_testing(ts::ctx(&mut sc));

        let (mut account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            &clock,
            ts::ctx(&mut sc),
        );

        let initial = account::policies(&account);
        assert!(account::policy_per_tx_max(initial) == 0, 0);
        assert!(account::policy_monthly_max(initial) == 0, 1);
        assert!(account::policy_min_balance(initial) == 0, 2);
        assert!(account::policy_frequency_min_ms(initial) == 0, 3);

        let new_set = account::new_policy_set(
            1_000,
            30_000,
            500,
            60_000,
        );
        account::update_policies<TEST_USDC>(&cap, &mut account, new_set, &clock);

        let p = account::policies(&account);
        assert!(account::policy_per_tx_max(p) == 1_000, 4);
        assert!(account::policy_monthly_max(p) == 30_000, 5);
        assert!(account::policy_min_balance(p) == 500, 6);
        assert!(account::policy_frequency_min_ms(p) == 60_000, 7);

        account::destroy_account_cap_for_testing(cap);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        sc.end();
    }



    #[test]
    fun test_close_account_flips_status() {
        let mut sc = ts::begin(@0xA);
        let clock = clock::create_for_testing(ts::ctx(&mut sc));

        let (mut account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            &clock,
            ts::ctx(&mut sc),
        );

        account::close_account<TEST_USDC>(&cap, &mut account);
        assert!(account::is_closed(account::status(&account)), 0);

        account::destroy_account_cap_for_testing(cap);
        account::destroy_account_for_testing(account);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    fun test_share_account_shares_and_transfers_cap() {
        let mut sc = ts::begin(@0xA);
        let clock = clock::create_for_testing(ts::ctx(&mut sc));

        let (account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            &clock,
            ts::ctx(&mut sc),
        );
        let account_id = object::id(&account);

        account::share_account<TEST_USDC>(account, cap, ts::ctx(&mut sc));

        ts::next_tx(&mut sc, @0xA);
        let shared_account = ts::take_shared_by_id<account::SubscriptionAccount<TEST_USDC>>(
            &sc, account_id,
        );
        let cap_in_inventory = ts::take_from_address<AccountCap>(&sc, @0xA);
        let cap_account_id = account::account_cap_id(&cap_in_inventory);
        assert!(cap_account_id == account_id, 0);

        account::destroy_account_cap_for_testing(cap_in_inventory);
        account::destroy_account_for_testing(shared_account);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    fun test_subscription_v1_constructor_and_accessors() {
        let mut sc = ts::begin(@0xA);
        let platform_id = object::id_from_address(@0xCAFEBABE);
        let now: u64 = 1_700_000_000_000;
        let sub = subscription::new_for_testing(
            platform_id,
            3,
            5_000_000,
            2_592_000_000,
            0,
            7_776_000_000,
            1_700_000_000_000,
            1_699_900_000_000,
            50_000_000,
            10,
            1_699_950_000_000,
            2,
            5,
            7,
            now - 30 * 86_400_000,
            now,
        );
        assert!(subscription::platform_id(&sub) == platform_id, 0);
        assert!(subscription::tier_index(&sub) == 3, 1);
        assert!(subscription::tier_amount(&sub) == 5_000_000, 2);
        assert!(subscription::tier_frequency_ms(&sub) == 2_592_000_000, 3);
        assert!(subscription::schedule_frequency_ms(&sub) == 7_776_000_000, 4);
        assert!(subscription::next_billing_time(&sub) == 1_700_000_000_000, 5);
        assert!(subscription::last_billing_time(&sub) == 1_699_900_000_000, 6);
        assert!(subscription::total_paid(&sub) == 50_000_000, 7);
        assert!(subscription::payment_count(&sub) == 10, 8);
        assert!(subscription::last_attempt_time(&sub) == 1_699_950_000_000, 9);
        assert!(subscription::attempt_count(&sub) == 2, 10);
        assert!(subscription::max_attempts(&sub) == 5, 11);
        assert!(subscription::nonce(&sub) == 7, 12);
        assert!(subscription::is_active(&sub), 13);
        assert!(!subscription::is_paused(&sub), 14);
        assert!(!subscription::is_cancelled(&sub), 15);
        let _ = now;
        let _ = sub;
        sc.end();
    }

    #[test]
    fun test_account_status_helpers() {
        let active: AccountStatus = account::account_status_active();
        let paused: AccountStatus = account::account_status_paused();
        let closed: AccountStatus = account::account_status_closed();
        assert!(account::status_variant(&active) == 0, 0);
        assert!(account::status_variant(&paused) == 1, 1);
        assert!(account::status_variant(&closed) == 2, 2);
        assert!(account::is_active(&active), 3);
        assert!(account::is_paused(&paused), 4);
        assert!(account::is_closed(&closed), 5);
    }

    #[test]
    fun test_policy_set_helpers() {
        let empty: PolicySet = account::empty_policy_set();
        assert!(account::policy_per_tx_max(&empty) == 0, 0);
        assert!(account::policy_monthly_max(&empty) == 0, 1);
        assert!(account::policy_min_balance(&empty) == 0, 2);
        assert!(account::policy_frequency_min_ms(&empty) == 0, 3);

        let p: PolicySet = account::new_policy_set(10, 20, 30, 40);
        assert!(account::policy_per_tx_max(&p) == 10, 4);
        assert!(account::policy_monthly_max(&p) == 20, 5);
        assert!(account::policy_min_balance(&p) == 30, 6);
        assert!(account::policy_frequency_min_ms(&p) == 40, 7);
    }

    // === MEDIUM-01: tier-validated subscriptions ===
    //
    // `create_subscription` no longer accepts caller-supplied
    // `tier_amount`/`tier_frequency_ms` — it derives them from a live
    // `Platform` tier lookup (`validated_tier`), which must reject a
    // missing tier, a deactivated tier, and a tier denominated in the
    // wrong coin type.

    #[test]
    #[expected_failure(abort_code = 0x0100B)] // ETierNotFound
    fun test_create_subscription_tier_not_found_fails() {
        let mut sc = ts::begin(@0xA);
        let clock = clock::create_for_testing(ts::ctx(&mut sc));

        // No tiers created on `plat` — any tier_index is out of range.
        let plat = platform::new_platform_for_testing(&clock, ts::ctx(&mut sc));

        let (mut account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            &clock,
            ts::ctx(&mut sc),
        );

        account::create_subscription<TEST_USDC>(&cap, &mut account, &plat, 0, 3, &clock);

        account::destroy_account_cap_for_testing(cap);
        account::destroy_account_for_testing(account);
        platform::destroy_for_testing(plat);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x0100C)] // ETierInactive
    fun test_create_subscription_inactive_tier_fails() {
        let mut sc = ts::begin(@0xA);
        let clock = clock::create_for_testing(ts::ctx(&mut sc));

        let mut plat = platform::new_platform_for_testing(&clock, ts::ctx(&mut sc));
        platform::create_tier(
            &mut plat,
            string::utf8(b"Tier0"),
            100,
            86_400_000,
            type_name::with_original_ids<TEST_USDC>(),
            ts::ctx(&mut sc),
        );
        platform::deactivate_tier_by_index(&mut plat, 0, ts::ctx(&mut sc));

        let (mut account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            &clock,
            ts::ctx(&mut sc),
        );

        account::create_subscription<TEST_USDC>(&cap, &mut account, &plat, 0, 3, &clock);

        account::destroy_account_cap_for_testing(cap);
        account::destroy_account_for_testing(account);
        platform::destroy_for_testing(plat);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    #[expected_failure(abort_code = 0x0100D)] // EWrongDenomination
    fun test_create_subscription_wrong_denomination_fails() {
        let mut sc = ts::begin(@0xA);
        let clock = clock::create_for_testing(ts::ctx(&mut sc));

        // Tier denominated in TEST_WAL, but the account below is a
        // SubscriptionAccount<TEST_USDC>.
        let mut plat = platform::new_platform_for_testing(&clock, ts::ctx(&mut sc));
        platform::create_tier(
            &mut plat,
            string::utf8(b"Tier0"),
            100,
            86_400_000,
            type_name::with_original_ids<TEST_WAL>(),
            ts::ctx(&mut sc),
        );

        let (mut account, cap) = account::create_account<TEST_USDC>(
            account::empty_policy_set(),
            &clock,
            ts::ctx(&mut sc),
        );

        account::create_subscription<TEST_USDC>(&cap, &mut account, &plat, 0, 3, &clock);

        account::destroy_account_cap_for_testing(cap);
        account::destroy_account_for_testing(account);
        platform::destroy_for_testing(plat);
        clock::destroy_for_testing(clock);
        sc.end();
    }
}
