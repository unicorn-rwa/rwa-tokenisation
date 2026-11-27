// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseTest, console2} from "../BaseTest.t.sol";
import {FundingHandler} from "./handlers/FundingHandler.sol";
import {PropertyFunding} from "../../src/PropertyFunding.sol";
import {PropertyToken} from "../../src/PropertyToken.sol";

/**
 * @title PropertyFundingStateMachineInvariant
 * @notice State-machine integrity invariants (guide Lens 4). Reuses FundingHandler, which records
 *         every observed transition and flags any that isn't a legal edge.
 */
contract PropertyFundingStateMachineInvariant is BaseTest {
    FundingHandler internal handler;
    PropertyFunding internal funding;

    function setUp() public override {
        super.setUp();
        PropertyToken token;
        (funding, token, ) = _createProject();

        address[] memory actors = new address[](3);
        actors[0] = alice;
        actors[1] = bob;
        actors[2] = dave;

        handler = new FundingHandler(funding, usdc, multisig, actors);
        targetContract(address(handler));
    }

    // ── Lens 4: only legal transitions ever occur ────────────────────────────
    function invariant_onlyLegalTransitions() public view {
        assertFalse(handler.ghost_illegalTransition(), "an illegal state transition occurred");
    }

    // ── Lens 4: REFUNDED is unreachable (documents + guards audit finding F-2) ─
    /// No code path sets REFUNDED. This invariant turns that into a standing regression guard:
    /// if someone later wires it up, this fails and tells you the state machine changed.
    function invariant_refundedNeverReached() public view {
        assertFalse(handler.ever_REFUNDED(), "REFUNDED was reached - state machine changed");
    }

    // ── Lens 2: finality — a non-zero realized ROI means we're in COMPLETED ────
    function invariant_finalRoiImpliesCompleted() public view {
        if (funding.finalROIBps() > 0) {
            assertTrue(funding.state() == PropertyFunding.State.COMPLETED, "finalROIBps set outside COMPLETED");
        }
    }

    // ── Lens 2/4: the post-funding states are only reachable via FUNDED ───────
    function invariant_fundedAtSetForPostFundedStates() public view {
        PropertyFunding.State s = funding.state();
        if (
            s == PropertyFunding.State.FUNDED || s == PropertyFunding.State.WITHDRAWN
                || s == PropertyFunding.State.ACTIVE || s == PropertyFunding.State.COMPLETED
        ) {
            assertTrue(funding.fundedAt() != 0, "post-funded state with fundedAt == 0");
        }
    }

    function invariant_callSummary() public view {
        console2.log("illegalTransition", handler.ghost_illegalTransition() ? 1 : 0);
        console2.log("FUNDED   ", handler.ever_FUNDED() ? 1 : 0);
        console2.log("WITHDRAWN", handler.ever_WITHDRAWN() ? 1 : 0);
        console2.log("ACTIVE   ", handler.ever_ACTIVE() ? 1 : 0);
        console2.log("COMPLETED", handler.ever_COMPLETED() ? 1 : 0);
        console2.log("REFUNDING", handler.ever_REFUNDING() ? 1 : 0);
        console2.log("REFUNDED ", handler.ever_REFUNDED() ? 1 : 0);
    }
}
