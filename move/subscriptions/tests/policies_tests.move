#[test_only]
module subscriptions::policies_tests {
    use subscriptions::policies::{Self, PolicyFailure};

    use sui::test_scenario as ts;
    use sui::clock;

    fun fresh_clock(scenario: &mut ts::Scenario): clock::Clock {
        let mut c = clock::create_for_testing(ts::ctx(scenario));
        clock::set_for_testing(&mut c, 1_000);
        c
    }

    #[test]
    fun test_evaluate_passes_when_no_policies_set() {
        let mut sc = ts::begin(@0xA);
        let clock = fresh_clock(&mut sc);

        let mut limiters = policies::empty_limiters(&clock);
        policies::ensure_initialized(0, 0, 0, &mut limiters, &clock);

        let (allowed, failures) = policies::evaluate(
            0, 0, 0, 0, 1_000_000_000, &mut limiters, 1, &clock,
        );
        assert!(allowed, 0);
        assert!(failures.length() == 0, 1);

        let (allowed2, failures2) = policies::evaluate(
            0, 0, 0, 0, 1_000_000_000, &mut limiters, 1_000_000_000, &clock,
        );
        assert!(allowed2, 2);
        assert!(failures2.length() == 0, 3);

        policies::destroy_limiters_for_testing(limiters);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    fun test_evaluate_blocks_per_tx() {
        let mut sc = ts::begin(@0xA);
        let clock = fresh_clock(&mut sc);

        let mut limiters = policies::empty_limiters(&clock);
        policies::ensure_initialized(100, 0, 0, &mut limiters, &clock);

        let (allowed, failures) = policies::evaluate(
            100, 0, 0, 0, 1_000_000, &mut limiters, 200, &clock,
        );
        assert!(!allowed, 0);
        assert!(failures.length() == 1, 1);
        let f: &PolicyFailure = &failures[0];
        assert!(policies::failure_code(f) == 0x07001, 2);
        assert!(policies::failure_amount_required(f) == 200, 3);
        assert!(policies::failure_amount_available(f) == 100, 4);

        let (allowed2, failures2) = policies::evaluate(
            100, 0, 0, 0, 1_000_000, &mut limiters, 100, &clock,
        );
        assert!(allowed2, 5);
        assert!(failures2.length() == 0, 6);

        policies::destroy_limiters_for_testing(limiters);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    fun test_evaluate_blocks_monthly_after_capacity() {
        let mut sc = ts::begin(@0xA);
        let clock = fresh_clock(&mut sc);

        let mut limiters = policies::empty_limiters(&clock);
        policies::ensure_initialized(0, 1_000, 0, &mut limiters, &clock);

        let (allowed1, failures1) = policies::evaluate(
            0, 1_000, 0, 0, 1_000_000, &mut limiters, 1_000, &clock,
        );
        assert!(allowed1, 0);
        assert!(failures1.length() == 0, 1);

        let (allowed2, failures2) = policies::evaluate(
            0, 1_000, 0, 0, 1_000_000, &mut limiters, 1, &clock,
        );
        assert!(!allowed2, 2);
        assert!(failures2.length() == 1, 3);
        let f: &PolicyFailure = &failures2[0];
        assert!(policies::failure_code(f) == 0x07002, 4);
        assert!(policies::failure_amount_required(f) == 1, 5);
        assert!(policies::failure_amount_available(f) == 0, 6);

        policies::destroy_limiters_for_testing(limiters);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    fun test_evaluate_blocks_frequency_during_cooldown() {
        let mut sc = ts::begin(@0xA);
        let mut clock = fresh_clock(&mut sc);

        let mut limiters = policies::empty_limiters(&clock);
        policies::ensure_initialized(0, 0, 1_000, &mut limiters, &clock);

        let (allowed1, failures1) = policies::evaluate(
            0, 0, 0, 1_000, 1_000_000, &mut limiters, 1, &clock,
        );
        assert!(allowed1, 0);
        assert!(failures1.length() == 0, 1);

        clock::set_for_testing(&mut clock, 1_500);

        let (allowed2, failures2) = policies::evaluate(
            0, 0, 0, 1_000, 1_000_000, &mut limiters, 1, &clock,
        );
        assert!(!allowed2, 2);
        assert!(failures2.length() == 1, 3);
        let f: &PolicyFailure = &failures2[0];
        assert!(policies::failure_code(f) == 0x07004, 4);
        assert!(policies::failure_amount_required(f) == 1, 5);
        assert!(policies::failure_amount_available(f) == 0, 6);

        clock::set_for_testing(&mut clock, 2_001);

        let (allowed3, failures3) = policies::evaluate(
            0, 0, 0, 1_000, 1_000_000, &mut limiters, 1, &clock,
        );
        assert!(allowed3, 7);
        assert!(failures3.length() == 0, 8);

        policies::destroy_limiters_for_testing(limiters);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    #[test]
    fun test_evaluate_failed_does_not_burn_tokens() {
        let mut sc = ts::begin(@0xA);
        let clock = fresh_clock(&mut sc);

        let mut limiters = policies::empty_limiters(&clock);
        policies::ensure_initialized(0, 1_000, 0, &mut limiters, &clock);

        let (allowed1, failures1) = policies::evaluate(
            0, 1_000, 0, 0, 1_000_000, &mut limiters, 1_500, &clock,
        );
        assert!(!allowed1, 0);
        assert!(failures1.length() == 1, 1);

        let (allowed2, failures2) = policies::evaluate(
            0, 1_000, 0, 0, 1_000_000, &mut limiters, 500, &clock,
        );
        assert!(allowed2, 2);
        assert!(failures2.length() == 0, 3);

        let (allowed3, failures3) = policies::evaluate(
            0, 1_000, 0, 0, 1_000_000, &mut limiters, 500, &clock,
        );
        assert!(allowed3, 4);
        assert!(failures3.length() == 0, 5);

        let (allowed4, failures4) = policies::evaluate(
            0, 1_000, 0, 0, 1_000_000, &mut limiters, 1, &clock,
        );
        assert!(!allowed4, 6);
        assert!(failures4.length() == 1, 7);
        let f: &PolicyFailure = &failures4[0];
        assert!(policies::failure_code(f) == 0x07002, 8);

        policies::destroy_limiters_for_testing(limiters);
        clock::destroy_for_testing(clock);
        sc.end();
    }

    // === MEDIUM-02: min_balance is now actually enforced ===

    #[test]
    fun test_evaluate_blocks_min_balance() {
        let mut sc = ts::begin(@0xA);
        let clock = fresh_clock(&mut sc);

        let mut limiters = policies::empty_limiters(&clock);
        policies::ensure_initialized(0, 0, 0, &mut limiters, &clock);

        // balance = 100, min_balance = 80 -> avail = 20. Requesting 50
        // would breach the floor.
        let (allowed, failures) = policies::evaluate(
            0,   // per_tx_max
            0,   // monthly_max
            80,  // min_balance
            0,   // frequency_min_ms
            100, // balance
            &mut limiters,
            50,  // amount
            &clock,
        );
        assert!(!allowed, 0);
        assert!(failures.length() == 1, 1);
        let f: &PolicyFailure = &failures[0];
        assert!(policies::failure_code(f) == 0x07003, 2);
        assert!(policies::failure_amount_required(f) == 50, 3);
        assert!(policies::failure_amount_available(f) == 20, 4);

        policies::destroy_limiters_for_testing(limiters);
        clock::destroy_for_testing(clock);
        sc.end();
    }
}
