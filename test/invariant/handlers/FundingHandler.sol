// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {PropertyFunding} from "../../../src/PropertyFunding.sol";
import {PropertyToken} from "../../../src/PropertyToken.sol";
import {MockUSDC} from "../../mocks/MockUSDC.sol";

/**
 * @title FundingHandler
 * @notice Drives one PropertyFunding project through random, bounded action sequences for
 *         invariant testing. Every real call is wrapped in try/catch (fail_on_revert = false):
 *         guard reverts on inapplicable paths are expected and ignored; only successful calls
 *         update the ghost accounting. The ghosts are an INDEPENDENT tally of every USDC flow,
 *         so the test can check solvency and conservation without trusting the contract's own
 *         bookkeeping.
 *
 *         Actors are the pre-KYC'd investors from BaseTest (alice/bob/dave); admin actions are
 *         sent from the spvAdmin multisig so role checks pass. Reaching deep lifecycle states is
 *         recorded in the ever_* flags and asserted-for in the suite's coverage invariant.
 */
contract FundingHandler is Test {
    PropertyFunding public immutable funding;
    MockUSDC public immutable usdc;
    address public immutable multisig; // spvAdmin: ADMIN_ROLE + PAUSER_ROLE
    address[] public actors;

    // ── Ghost accounting: independent source of truth for every USDC flow ──────
    uint256 public ghost_sumInvested;
    uint256 public ghost_sumRefunded;
    uint256 public ghost_sumWithdrawn;
    uint256 public ghost_sumSwept;
    uint256 public ghost_sumStrayMinted; // USDC sent straight to the contract (not via invest)

    // ── Coverage: which deep states were actually reached (anti-hollow-test) ───
    mapping(bytes32 => uint256) public calls;
    bool public ever_FUNDED;
    bool public ever_WITHDRAWN;
    bool public ever_ACTIVE;
    bool public ever_COMPLETED;
    bool public ever_REFUNDING;
    bool public ever_REFUNDED; // never reached by design (F-2) — asserted in the state-machine suite

    // ── State-machine integrity: set if ANY observed transition is not a legal edge ───
    bool public ghost_illegalTransition;

    constructor(PropertyFunding _funding, MockUSDC _usdc, address _multisig, address[] memory _actors) {
        funding = _funding;
        usdc = _usdc;
        multisig = _multisig;
        actors = _actors;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[bound(seed, 0, actors.length - 1)];
    }

    modifier track(bytes32 key) {
        calls[key]++;
        PropertyFunding.State prev = funding.state();
        _;
        PropertyFunding.State s = funding.state();
        if (s == PropertyFunding.State.FUNDED) ever_FUNDED = true;
        else if (s == PropertyFunding.State.WITHDRAWN) ever_WITHDRAWN = true;
        else if (s == PropertyFunding.State.ACTIVE) ever_ACTIVE = true;
        else if (s == PropertyFunding.State.COMPLETED) ever_COMPLETED = true;
        else if (s == PropertyFunding.State.REFUNDING) ever_REFUNDING = true;
        else if (s == PropertyFunding.State.REFUNDED) ever_REFUNDED = true;
        if (prev != s && !_legalTransition(prev, s)) ghost_illegalTransition = true;
    }

    /// The only legal edges of the PropertyFunding state machine.
    function _legalTransition(PropertyFunding.State from, PropertyFunding.State to)
        internal
        pure
        returns (bool)
    {
        if (from == PropertyFunding.State.FUNDRAISING) {
            return to == PropertyFunding.State.FUNDED || to == PropertyFunding.State.REFUNDING;
        }
        if (from == PropertyFunding.State.FUNDED) {
            return to == PropertyFunding.State.WITHDRAWN || to == PropertyFunding.State.REFUNDING;
        }
        if (from == PropertyFunding.State.WITHDRAWN) return to == PropertyFunding.State.ACTIVE;
        if (from == PropertyFunding.State.ACTIVE) return to == PropertyFunding.State.COMPLETED;
        if (from == PropertyFunding.State.REFUNDING) return to == PropertyFunding.State.REFUNDED;
        return false; // COMPLETED / REFUNDED are terminal
    }

    // ── Investor actions ──────────────────────────────────────────────────────
    function invest(uint256 actorSeed, uint256 amount) external track("invest") {
        address actor = _actor(actorSeed);
        // Upper bound is the full goal so a single uncapped (Reg S / bob) ticket can cross it —
        // otherwise a 128-call sequence never accumulates enough to reach FUNDED and the whole
        // happy path (WITHDRAWN/ACTIVE/COMPLETED) is unreachable. Capped actors (alice/dave)
        // simply revert-and-are-ignored on amounts above their per-investor limit.
        amount = bound(amount, funding.minInvestment(), funding.fundingGoal());
        usdc.mint(actor, amount);
        vm.startPrank(actor);
        usdc.approve(address(funding), amount);
        try funding.invest(amount) { ghost_sumInvested += amount; } catch {}
        vm.stopPrank();
    }

    function claimRefund(uint256 actorSeed) external track("claimRefund") {
        address actor = _actor(actorSeed);
        uint256 owed = funding.investments(actor); // zeroed by claimRefund — capture first
        vm.prank(actor);
        try funding.claimRefund() { ghost_sumRefunded += owed; } catch {}
    }

    function triggerRefund(uint256 actorSeed) external track("triggerRefund") {
        vm.prank(_actor(actorSeed));
        try funding.triggerRefund() {} catch {}
    }

    // ── Admin state machine ───────────────────────────────────────────────────
    function withdrawFunds() external track("withdrawFunds") {
        uint256 amt = funding.totalRaised(); // amount that will be sent (not zeroed on withdraw)
        vm.prank(multisig);
        try funding.withdrawFunds() { ghost_sumWithdrawn += amt; } catch {}
    }

    function setActive() external track("setActive") {
        vm.prank(multisig);
        try funding.setActive() {} catch {}
    }

    function setCompleted(uint256 roiSeed) external track("setCompleted") {
        uint256 roi = bound(roiSeed, 0, funding.MAX_FINAL_ROI_BPS());
        vm.prank(multisig);
        try funding.setCompleted(roi) {} catch {}
    }

    function sweepStray(uint256 strayAmount) external track("sweepStray") {
        strayAmount = bound(strayAmount, 0, 10_000e6);
        if (strayAmount > 0) {
            usdc.mint(address(funding), strayAmount); // simulate a mistaken direct transfer
            ghost_sumStrayMinted += strayAmount;
        }
        address recipient = funding.withdrawalRecipient();
        uint256 beforeBal = usdc.balanceOf(recipient);
        vm.prank(multisig);
        try funding.sweepStrayUSDC() {
            ghost_sumSwept += usdc.balanceOf(recipient) - beforeBal;
        } catch {}
    }

    // ── Emergency ─────────────────────────────────────────────────────────────
    function pause() external track("pause") {
        vm.prank(multisig);
        try funding.pause() {} catch {}
    }

    function unpause() external track("unpause") {
        vm.prank(multisig);
        try funding.unpause() {} catch {}
    }

    // ── Time ──────────────────────────────────────────────────────────────────
    function warp(uint256 secs) external track("warp") {
        // Bounded so a single warp doesn't always blow past the 30-day deadline — lets the
        // fuzzer reach FUNDED before the window closes, while still crossing deadlines/timeouts.
        secs = bound(secs, 1 hours, 15 days);
        vm.warp(block.timestamp + secs);
    }
}
