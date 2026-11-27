// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseTest, console2} from "../BaseTest.t.sol";
import {TokenHandler} from "./handlers/TokenHandler.sol";
import {PropertyFunding} from "../../src/PropertyFunding.sol";
import {PropertyToken} from "../../src/PropertyToken.sol";
import {ROIDistributor} from "../../src/ROIDistributor.sol";

/**
 * @title TokenRoleLockInvariant
 * @notice Frozen-privilege (H-4) and non-transferability invariants (guide Lens 5).
 *         After createProject the role set is sealed forever: no caller can gain mint/burn/admin,
 *         and receipt tokens can never move wallet→wallet — so balances are constant here.
 */
contract TokenRoleLockInvariant is BaseTest {
    TokenHandler internal handler;
    PropertyFunding internal funding;
    PropertyToken internal token;
    ROIDistributor internal roi;

    address internal attacker = makeAddr("attacker");
    bytes32 internal constant MINTER_ROLE = keccak256("MINTER_ROLE");
    bytes32 internal constant BURNER_ROLE = keccak256("BURNER_ROLE");
    bytes32 internal constant DEFAULT_ADMIN_ROLE = 0x00;

    uint256 internal aliceBal0;
    uint256 internal bobBal0;
    uint256 internal supply0;

    function setUp() public override {
        super.setUp();
        (funding, token, roi) = _createProject();

        // Give two holders real token balances so transfer attempts have something to move.
        _fundInvestor(alice, address(funding), 25_000e6);
        vm.prank(alice);
        funding.invest(25_000e6);
        _fundInvestor(bob, address(funding), 30_000e6);
        vm.prank(bob);
        funding.invest(30_000e6);

        aliceBal0 = token.balanceOf(alice);
        bobBal0 = token.balanceOf(bob);
        supply0 = token.totalSupply();

        address[] memory senders = new address[](4);
        senders[0] = address(factory);
        senders[1] = multisig; // spvAdmin
        senders[2] = spvTreasury;
        senders[3] = attacker;

        address[] memory targets = new address[](4);
        targets[0] = attacker;
        targets[1] = multisig;
        targets[2] = address(roi);
        targets[3] = address(funding);

        address[] memory holders = new address[](2);
        holders[0] = alice;
        holders[1] = bob;

        handler = new TokenHandler(token, senders, targets, holders);
        targetContract(address(handler));
    }

    // ── Lens 5: the role set is frozen — nobody can mutate it ─────────────────
    function invariant_roleSetFrozen() public view {
        assertFalse(handler.ghost_roleMutated(), "a role was granted/revoked after lock");
    }

    /// Spot-check the exact expected role assignments never change.
    function invariant_roleAssignmentsExact() public view {
        // MINTER: only funding
        assertTrue(token.hasRole(MINTER_ROLE, address(funding)), "funding lost MINTER");
        assertFalse(token.hasRole(MINTER_ROLE, address(roi)), "roi gained MINTER");
        assertFalse(token.hasRole(MINTER_ROLE, attacker), "attacker gained MINTER");
        assertFalse(token.hasRole(MINTER_ROLE, multisig), "spvAdmin gained MINTER");
        // BURNER: funding + roi only
        assertTrue(token.hasRole(BURNER_ROLE, address(funding)), "funding lost BURNER");
        assertTrue(token.hasRole(BURNER_ROLE, address(roi)), "roi lost BURNER");
        assertFalse(token.hasRole(BURNER_ROLE, attacker), "attacker gained BURNER");
        // DEFAULT_ADMIN: nobody (the lock)
        assertFalse(token.hasRole(DEFAULT_ADMIN_ROLE, address(factory)), "factory holds ADMIN");
        assertFalse(token.hasRole(DEFAULT_ADMIN_ROLE, multisig), "spvAdmin holds ADMIN");
        assertFalse(token.hasRole(DEFAULT_ADMIN_ROLE, attacker), "attacker holds ADMIN");
    }

    // ── Lens 5: tokens are non-transferable ───────────────────────────────────
    function invariant_nonTransferable() public view {
        assertFalse(handler.ghost_transferSucceeded(), "a wallet-to-wallet transfer succeeded");
    }

    /// No transfer and no unauthorized mint/burn ⇒ balances & supply are constant here.
    function invariant_balancesConstant() public view {
        assertEq(token.balanceOf(alice), aliceBal0, "alice balance changed");
        assertEq(token.balanceOf(bob), bobBal0, "bob balance changed");
        assertEq(token.totalSupply(), supply0, "total supply changed");
    }

    function invariant_callSummary() public view {
        console2.log("grantRole   ", handler.calls("grantRole"));
        console2.log("revokeRole  ", handler.calls("revokeRole"));
        console2.log("transfer    ", handler.calls("transfer"));
        console2.log("transferFrom", handler.calls("transferFrom"));
    }
}
