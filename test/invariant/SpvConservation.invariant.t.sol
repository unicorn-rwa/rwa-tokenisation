// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseTest, console2} from "../BaseTest.t.sol";
import {FundingHandler} from "./handlers/FundingHandler.sol";
import {DistributorHandler} from "./handlers/DistributorHandler.sol";
import {PropertyFunding} from "../../src/PropertyFunding.sol";
import {PropertyToken} from "../../src/PropertyToken.sol";
import {ROIDistributor} from "../../src/ROIDistributor.sol";

/**
 * @title SpvConservationInvariant
 * @notice The capstone money net (guide §6, Lens 1): the funding contract and its distributor are
 *         driven together in ONE interleaved campaign, and USDC is proven conserved across BOTH.
 *         Every satoshi of USDC that enters the two-contract system (investments + ROI deposits +
 *         stray) minus everything that leaves (refunds + withdrawals + sweeps + claims + deposit
 *         withdrawals + recoveries) must equal what the two contracts currently hold. If any path
 *         anywhere creates, destroys, double-counts, or mis-routes USDC, this single check breaks.
 */
contract SpvConservationInvariant is BaseTest {
    FundingHandler internal fundingH;
    DistributorHandler internal distH;

    PropertyFunding internal funding;
    PropertyToken internal token;
    ROIDistributor internal roi;

    function setUp() public override {
        super.setUp();
        (funding, token, roi) = _createProject();

        address[] memory actors = new address[](3);
        actors[0] = alice;
        actors[1] = bob;
        actors[2] = dave;

        fundingH = new FundingHandler(funding, usdc, multisig, actors);
        distH = new DistributorHandler(roi, funding, usdc, spvTreasury, alice, bob);

        // Both handlers drive the same two contracts in one intertwined sequence.
        targetContract(address(fundingH));
        targetContract(address(distH));
    }

    // ── Lens 1: USDC conserved across the whole SPV (funding + distributor) ───
    // Deeper sequences so the long cross-contract chain (fund → complete → commit → deposit →
    // claim) is actually traversed within a single run, exercising conservation through claims.
    /// forge-config: test.invariant.depth = 500
    function invariant_systemUsdcConservation() public view {
        uint256 inflow = fundingH.ghost_sumInvested() + fundingH.ghost_sumStrayMinted()
            + distH.ghost_sumDeposited();

        uint256 outflow = fundingH.ghost_sumRefunded() + fundingH.ghost_sumWithdrawn()
            + fundingH.ghost_sumSwept() + distH.ghost_sumClaimed() + distH.ghost_sumWithdrawn()
            + distH.ghost_sumRecovered();

        uint256 held = usdc.balanceOf(address(funding)) + usdc.balanceOf(address(roi));

        assertEq(held, inflow - outflow, "system USDC not conserved");
    }

    // ── Lens 4: funding/distributor stay in agreement about completion ────────
    /// The distributor can only ever hold committed funds once the project is COMPLETED
    /// (commit/deposit both require it). So a non-empty distribution implies COMPLETED.
    function invariant_distributionImpliesCompleted() public view {
        if (roi.getDistribution().totalRequired > 0) {
            assertTrue(funding.state() == PropertyFunding.State.COMPLETED, "distribution committed before COMPLETED");
        }
    }

    // Reachability of the full cross-contract chain (COMPLETED + a successful distributor claim)
    // was confirmed with temporary probe invariants at depth 500 — both FAILED (i.e. both states
    // ARE reached across the campaign), proving conservation is checked while claims flow, not just
    // during funding. Probes removed after confirmation; re-add them if the handlers change.

    function invariant_callSummary() public view {
        console2.log("--- funding ---");
        console2.log("ever_COMPLETED", fundingH.ever_COMPLETED() ? 1 : 0);
        console2.log("ever_REFUNDING", fundingH.ever_REFUNDING() ? 1 : 0);
        console2.log("--- distributor ---");
        console2.log("commit        ", distH.calls("commit"));
        console2.log("deposit       ", distH.calls("deposit"));
        console2.log("claim         ", distH.calls("claim"));
        console2.log("ever_enabled  ", distH.ever_enabled() ? 1 : 0);
        console2.log("ever_claimed  ", distH.ever_claimed() ? 1 : 0);
    }
}
