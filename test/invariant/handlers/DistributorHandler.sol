// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ROIDistributor} from "../../../src/ROIDistributor.sol";
import {PropertyFunding} from "../../../src/PropertyFunding.sol";
import {MockUSDC} from "../../mocks/MockUSDC.sol";

/**
 * @title DistributorHandler
 * @notice Adversarial driver for one ROIDistributor serving a COMPLETED project with two real
 *         investors (a, b). The handler is ALLOWED to commit inflated distribution trees — amounts
 *         far above each wallet's true entitlement — to prove the on-chain claim cap (I-3) contains
 *         them: an over-cap claim simply reverts and is ignored, so no theft is possible.
 *
 *         Two-leaf sorted Merkle tree ⇒ each wallet's proof is just the sibling leaf, so the handler
 *         can always build a valid proof for whatever it committed. All USDC flows are ghost-tracked
 *         for the conservation and anti-theft invariants.
 */
contract DistributorHandler is Test {
    ROIDistributor public immutable roi;
    PropertyFunding public immutable funding;
    MockUSDC public immutable usdc;
    address public immutable treasury; // spvTreasury: ADMIN_ROLE + recovery recipient
    address public immutable a; // investor alice (real principal)
    address public immutable b; // investor bob   (real principal)

    // committed tree state (mirrors what's live on-chain so claims can build proofs)
    bool public committed;
    uint256 public amtA;
    uint256 public amtB;

    // ghost accounting
    uint256 public ghost_sumDeposited;
    uint256 public ghost_sumClaimed;
    uint256 public ghost_sumWithdrawn;
    uint256 public ghost_sumRecovered;
    mapping(address => uint256) public ghost_claimCount;

    // coverage
    mapping(bytes32 => uint256) public calls;
    bool public ever_enabled;
    bool public ever_claimed;

    constructor(
        ROIDistributor _roi,
        PropertyFunding _funding,
        MockUSDC _usdc,
        address _treasury,
        address _a,
        address _b
    ) {
        roi = _roi;
        funding = _funding;
        usdc = _usdc;
        treasury = _treasury;
        a = _a;
        b = _b;
    }

    modifier count(bytes32 k) {
        calls[k]++;
        _;
        if (roi.claimsEnabled()) ever_enabled = true;
    }

    function _leaf(address w, uint256 amt) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(w, amt));
    }

    function _sorted(uint256 _amtA, uint256 _amtB)
        internal
        view
        returns (ROIDistributor.Claimant[] memory c)
    {
        c = new ROIDistributor.Claimant[](2);
        if (a < b) {
            c[0] = ROIDistributor.Claimant({wallet: a, amount: _amtA});
            c[1] = ROIDistributor.Claimant({wallet: b, amount: _amtB});
        } else {
            c[0] = ROIDistributor.Claimant({wallet: b, amount: _amtB});
            c[1] = ROIDistributor.Claimant({wallet: a, amount: _amtA});
        }
    }

    // ── commit an (optionally inflated) tree ──────────────────────────────────
    function commit(uint256 seedA, uint256 seedB) external count("commit") {
        // Range spans valid (<= cap) AND inflated (> cap, up to ~2x principal) amounts, so the
        // cap-revert path is exercised as well as the happy path. Min 1 (zero amounts are rejected).
        uint256 pa = funding.investments(a);
        uint256 pb = funding.investments(b);
        if (pa == 0 || pb == 0) return; // no real principals yet (composed run before investing)
        uint256 _amtA = bound(seedA, 1, pa * 2);
        uint256 _amtB = bound(seedB, 1, pb * 2);
        vm.prank(treasury);
        try roi.commitDistribution(_sorted(_amtA, _amtB)) {
            committed = true;
            amtA = _amtA;
            amtB = _amtB;
        } catch {}
    }

    // ── deposit USDC toward the committed total ───────────────────────────────
    function deposit(uint256 seed) external count("deposit") {
        ROIDistributor.Distribution memory d = roi.getDistribution();
        if (d.totalRequired == 0) return;
        uint256 remaining = d.totalRequired - d.totalDeposited;
        if (remaining == 0) return; // already fully funded
        // Half the time deposit the full remaining (enables claims in one shot — important for the
        // composed capstone run); otherwise a partial amount (exercises multi-deposit / withdraw).
        uint256 amount = (seed % 2 == 0) ? remaining : bound(seed, 1, remaining);
        usdc.mint(treasury, amount);
        vm.startPrank(treasury);
        usdc.approve(address(roi), amount);
        try roi.depositFunds(amount) { ghost_sumDeposited += amount; } catch {}
        vm.stopPrank();
    }

    // ── an investor claims (proof = sibling leaf) ─────────────────────────────
    function claim(uint256 whichSeed) external count("claim") {
        if (!committed) return;
        bool pickA = bound(whichSeed, 0, 1) == 0;
        address who = pickA ? a : b;
        uint256 amount = pickA ? amtA : amtB;
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = pickA ? _leaf(b, amtB) : _leaf(a, amtA); // sibling leaf
        vm.prank(who);
        try roi.claim(amount, proof) {
            ghost_sumClaimed += amount;
            ghost_claimCount[who]++;
            ever_claimed = true;
        } catch {}
    }

    // ── error recovery: pull a partial deposit back before claims open ────────
    function withdrawDeposit() external count("withdrawDeposit") {
        uint256 dep = roi.getDistribution().totalDeposited;
        vm.prank(treasury);
        try roi.withdrawDeposit() { ghost_sumWithdrawn += dep; } catch {}
    }

    function cancelCommitment() external count("cancelCommitment") {
        vm.prank(treasury);
        try roi.cancelCommitment() {
            committed = false;
            amtA = 0;
            amtB = 0;
        } catch {}
    }

    // ── sweep unclaimed funds after the recovery delay ────────────────────────
    function recover(uint256 warpSeed) external count("recover") {
        uint256 unlocksAt = roi.recoveryUnlocksAt();
        if (unlocksAt != 0 && block.timestamp < unlocksAt) {
            // jump to/after the unlock so this path is actually reachable
            vm.warp(unlocksAt + bound(warpSeed, 0, 10 days));
        }
        uint256 bal = usdc.balanceOf(address(roi));
        vm.prank(treasury);
        try roi.recoverFunds() { ghost_sumRecovered += bal; } catch {}
    }

    function warp(uint256 secs) external count("warp") {
        secs = bound(secs, 1 hours, 30 days);
        vm.warp(block.timestamp + secs);
    }
}
