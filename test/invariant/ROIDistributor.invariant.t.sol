// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseTest, console2} from "../BaseTest.t.sol";
import {DistributorHandler} from "./handlers/DistributorHandler.sol";
import {PropertyFunding} from "../../src/PropertyFunding.sol";
import {PropertyToken} from "../../src/PropertyToken.sol";
import {ROIDistributor} from "../../src/ROIDistributor.sol";

/**
 * @title ROIDistributorInvariant
 * @notice Payout-safety / anti-theft invariants (edu/invariant-testing-guide.md Lens 6 & 7).
 *         The handler commits adversarial (inflated) trees; these invariants prove no sequence
 *         lets a wallet extract more than its on-chain entitlement, and USDC is conserved.
 */
contract ROIDistributorInvariant is BaseTest {
    DistributorHandler internal handler;
    PropertyFunding internal funding;
    PropertyToken internal token;
    ROIDistributor internal roi;

    uint256 internal constant ALICE_PRINCIPAL = 25_000e6; // alice's Reg D cap
    uint256 internal constant BOB_PRINCIPAL = 180_000e6; // Reg S, no cap
    uint256 internal constant FINAL_ROI_BPS = 1_500; // 15% realized

    function setUp() public override {
        super.setUp();
        (funding, token, roi) = _createProject();

        // Drive the project to COMPLETED with two real investors, so claims have genuine
        // on-chain principals for the cap to bite against.
        _fundInvestor(alice, address(funding), ALICE_PRINCIPAL);
        vm.prank(alice);
        funding.invest(ALICE_PRINCIPAL);
        _fundInvestor(bob, address(funding), BOB_PRINCIPAL);
        vm.prank(bob);
        funding.invest(BOB_PRINCIPAL); // 205k >= 200k goal → FUNDED

        vm.startPrank(multisig);
        funding.withdrawFunds(); // → WITHDRAWN
        funding.setActive(); // → ACTIVE
        funding.setCompleted(FINAL_ROI_BPS); // → COMPLETED
        vm.stopPrank();

        handler = new DistributorHandler(roi, funding, usdc, spvTreasury, alice, bob);
        targetContract(address(handler));
    }

    function _capSum() internal view returns (uint256) {
        uint256 bps = roi.BPS_DENOMINATOR();
        uint256 buf = roi.CLAIM_CAP_BUFFER_BPS();
        uint256 roiBps = funding.finalROIBps();
        uint256 capA = funding.investments(alice) * (bps + roiBps + buf) / bps;
        uint256 capB = funding.investments(bob) * (bps + roiBps + buf) / bps;
        return capA + capB;
    }

    // ── Lens 7: anti-theft — total paid out never exceeds true entitlements ───
    /// Even with an adversarially inflated committed tree, the sum of all claims is bounded by
    /// each wallet's principal*(1+finalROI+buffer). This is the core "funds can't be stolen".
    function invariant_noOverCapTheft() public view {
        assertLe(handler.ghost_sumClaimed(), _capSum(), "claims exceeded entitlement cap");
    }

    // ── Lens 2: can't pay out more than committed or funded ───────────────────
    function invariant_claimedWithinRequiredAndDeposited() public view {
        ROIDistributor.Distribution memory d = roi.getDistribution();
        assertLe(d.totalClaimed, d.totalDeposited, "claimed > deposited");
        if (d.totalRequired > 0) assertLe(d.totalClaimed, d.totalRequired, "claimed > required");
    }

    // ── Lens 1: USDC conservation inside the distributor ──────────────────────
    function invariant_usdcConservation() public view {
        uint256 inflow = handler.ghost_sumDeposited();
        uint256 outflow =
            handler.ghost_sumClaimed() + handler.ghost_sumWithdrawn() + handler.ghost_sumRecovered();
        assertEq(usdc.balanceOf(address(roi)), inflow - outflow, "distributor USDC not conserved");
    }

    /// The contract's own tally must equal our independent one.
    function invariant_contractClaimedMatchesGhost() public view {
        assertEq(roi.getDistribution().totalClaimed, handler.ghost_sumClaimed(), "claimed tally drift");
    }

    // ── Lens 3: no double claim ───────────────────────────────────────────────
    function invariant_noDoubleClaim() public view {
        assertLe(handler.ghost_claimCount(alice), 1, "alice claimed twice");
        assertLe(handler.ghost_claimCount(bob), 1, "bob claimed twice");
    }

    // ── Lens 4: phase coupling — recovery clock iff claims enabled ────────────
    function invariant_recoveryClockConsistency() public view {
        assertEq(roi.recoveryUnlocksAt() != 0, roi.claimsEnabled(), "recovery clock vs claims-enabled mismatch");
    }

    // ── Lens 3: once claims open they never close (no rug via cancel) ─────────
    function invariant_enableIsMonotonic() public view {
        if (handler.ever_enabled()) assertTrue(roi.claimsEnabled(), "claims disabled after enabling");
    }

    // Reachability of claims-enabled AND successful claims was confirmed during development with
    // temporary probe invariants (both failed ⇒ both reached), so the cap invariant is exercised
    // against real successful claims, not a trivially-empty set.

    function invariant_callSummary() public view {
        console2.log("commit        ", handler.calls("commit"));
        console2.log("deposit       ", handler.calls("deposit"));
        console2.log("claim         ", handler.calls("claim"));
        console2.log("withdrawDeposit", handler.calls("withdrawDeposit"));
        console2.log("cancel        ", handler.calls("cancelCommitment"));
        console2.log("recover       ", handler.calls("recover"));
        console2.log("ever_enabled  ", handler.ever_enabled() ? 1 : 0);
        console2.log("ever_claimed  ", handler.ever_claimed() ? 1 : 0);
    }
}
