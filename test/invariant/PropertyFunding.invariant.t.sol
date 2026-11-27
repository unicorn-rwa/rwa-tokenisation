// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseTest, console2} from "../BaseTest.t.sol";
import {FundingHandler} from "./handlers/FundingHandler.sol";
import {PropertyFunding} from "../../src/PropertyFunding.sol";
import {PropertyToken} from "../../src/PropertyToken.sol";

/**
 * @title PropertyFundingInvariant
 * @notice Solvency, conservation and accounting invariants for one PropertyFunding project.
 *         Lenses (see edu/invariant-testing-guide.md §9): Solvency (2), Conservation (1),
 *         Monotonicity (3), relational token↔cash coupling (1).
 */
contract PropertyFundingInvariant is BaseTest {
    FundingHandler internal handler;
    PropertyFunding internal funding;
    PropertyToken internal token;

    function setUp() public override {
        super.setUp();
        (funding, token, ) = _createProject();

        address[] memory actors = new address[](3);
        actors[0] = alice; // US accredited (cap $25k)
        actors[1] = bob; // UA Reg S (no cap)
        actors[2] = dave; // US non-accredited (cap $2.5k)

        handler = new FundingHandler(funding, usdc, multisig, actors);
        targetContract(address(handler)); // fuzz ONLY the handler
    }

    // ── Lens 2: Solvency ──────────────────────────────────────────────────────

    /// While the raise is live or awaiting withdrawal, every tracked dollar is still held —
    /// so withdrawFunds() (sends totalRaised) and full refunds are always covered.
    function invariant_liveRaiseSolvency() public view {
        PropertyFunding.State s = funding.state();
        if (s == PropertyFunding.State.FUNDRAISING || s == PropertyFunding.State.FUNDED) {
            assertGe(usdc.balanceOf(address(funding)), funding.totalRaised(), "live raise underfunded");
        }
    }

    /// Every unclaimed refund stays fully backed, regardless of claim order.
    function invariant_refundSolvency() public view {
        PropertyFunding.State s = funding.state();
        if (s == PropertyFunding.State.REFUNDING || s == PropertyFunding.State.REFUNDED) {
            uint256 owed = funding.totalRaised() - funding.totalRefunded();
            assertGe(usdc.balanceOf(address(funding)), owed, "refund liability underfunded");
        }
    }

    // ── Lens 3: Monotonicity ──────────────────────────────────────────────────
    function invariant_refundNeverExceedsRaised() public view {
        assertLe(funding.totalRefunded(), funding.totalRaised(), "refunded > raised");
    }

    // ── Lens 1: Conservation (funding-local USDC balance sheet) ───────────────
    /// Inflows (invested + stray) minus outflows (refunded + withdrawn + swept) == held.
    /// If any path leaks a wei, double-counts, or pays more than owed, this breaks.
    function invariant_usdcConservation() public view {
        uint256 inflow = handler.ghost_sumInvested() + handler.ghost_sumStrayMinted();
        uint256 outflow =
            handler.ghost_sumRefunded() + handler.ghost_sumWithdrawn() + handler.ghost_sumSwept();
        assertEq(usdc.balanceOf(address(funding)), inflow - outflow, "USDC not conserved");
    }

    // ── Lens 6: relational — receipt tokens track recorded investment ─────────
    /// tokenBalance == investments * 1e12 up to completion; <= after (ROI claims burn tokens
    /// on the distributor without touching the investments mapping — not exercised here).
    function invariant_tokenMatchesInvestment() public view {
        uint256 factor = funding.DECIMALS_FACTOR();
        bool completed = funding.state() == PropertyFunding.State.COMPLETED;
        address[3] memory a = [alice, bob, dave];
        for (uint256 i; i < a.length; i++) {
            uint256 lhs = token.balanceOf(a[i]);
            uint256 rhs = funding.investments(a[i]) * factor;
            if (completed) assertLe(lhs, rhs, "token > investment after completion");
            else assertEq(lhs, rhs, "token != investment");
        }
    }

    // Reachability of all five deep states (FUNDED/WITHDRAWN/ACTIVE/COMPLETED/REFUNDING) was
    // confirmed during development with temporary probe invariants (each asserted a state was
    // never reached; all five failed ⇒ all five reached). Removed to keep the suite clean.

    // ── Coverage: prove the fuzzer actually reached the deep states ───────────
    function invariant_callSummary() public view {
        console2.log("--- call counts ---");
        console2.log("invest       ", handler.calls("invest"));
        console2.log("claimRefund  ", handler.calls("claimRefund"));
        console2.log("triggerRefund", handler.calls("triggerRefund"));
        console2.log("withdrawFunds", handler.calls("withdrawFunds"));
        console2.log("setActive    ", handler.calls("setActive"));
        console2.log("setCompleted ", handler.calls("setCompleted"));
        console2.log("sweepStray   ", handler.calls("sweepStray"));
        console2.log("--- states reached (1=yes) ---");
        console2.log("FUNDED   ", handler.ever_FUNDED() ? 1 : 0);
        console2.log("WITHDRAWN", handler.ever_WITHDRAWN() ? 1 : 0);
        console2.log("ACTIVE   ", handler.ever_ACTIVE() ? 1 : 0);
        console2.log("COMPLETED", handler.ever_COMPLETED() ? 1 : 0);
        console2.log("REFUNDING", handler.ever_REFUNDING() ? 1 : 0);
    }
}
