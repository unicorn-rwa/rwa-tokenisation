// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PropertyToken} from "../../../src/PropertyToken.sol";

/**
 * @title TokenHandler
 * @notice Hammers a factory-wired PropertyToken with grant/revoke attempts from every plausible
 *         caller (factory, spvAdmin, treasury, attacker) and with wallet→wallet transfer attempts.
 *         The H-4 lock means DEFAULT_ADMIN_ROLE has no holder, so every role mutation must revert;
 *         the non-transferable hook means every transfer must revert. Any success flips a ghost flag
 *         the invariants assert stays false.
 */
contract TokenHandler is Test {
    PropertyToken public immutable token;
    address[] public senders;
    address[] public targets;
    address[] public holders;

    bytes32 internal constant MINTER_ROLE = keccak256("MINTER_ROLE");
    bytes32 internal constant BURNER_ROLE = keccak256("BURNER_ROLE");
    bytes32 internal constant DEFAULT_ADMIN_ROLE = 0x00;

    bool public ghost_roleMutated; // any grant/revoke that SUCCEEDED
    bool public ghost_transferSucceeded; // any wallet→wallet transfer that SUCCEEDED

    mapping(bytes32 => uint256) public calls;

    constructor(PropertyToken _token, address[] memory _senders, address[] memory _targets, address[] memory _holders) {
        token = _token;
        senders = _senders;
        targets = _targets;
        holders = _holders;
    }

    modifier count(bytes32 k) {
        calls[k]++;
        _;
    }

    function _pick(address[] storage arr, uint256 s) internal view returns (address) {
        return arr[bound(s, 0, arr.length - 1)];
    }

    function _role(uint256 s) internal pure returns (bytes32) {
        uint256 i = bound(s, 0, 2);
        if (i == 0) return MINTER_ROLE;
        if (i == 1) return BURNER_ROLE;
        return DEFAULT_ADMIN_ROLE;
    }

    function grantRole(uint256 sSeed, uint256 tSeed, uint256 rSeed) external count("grantRole") {
        vm.prank(_pick(senders, sSeed));
        try token.grantRole(_role(rSeed), _pick(targets, tSeed)) { ghost_roleMutated = true; } catch {}
    }

    function revokeRole(uint256 sSeed, uint256 tSeed, uint256 rSeed) external count("revokeRole") {
        vm.prank(_pick(senders, sSeed));
        try token.revokeRole(_role(rSeed), _pick(targets, tSeed)) { ghost_roleMutated = true; } catch {}
    }

    function transfer(uint256 fSeed, uint256 tSeed, uint256 amtSeed) external count("transfer") {
        address from = _pick(holders, fSeed);
        address to = _pick(targets, tSeed);
        uint256 amt = bound(amtSeed, 1, token.balanceOf(from) + 1);
        vm.prank(from);
        try token.transfer(to, amt) {
            if (from != to) ghost_transferSucceeded = true;
        } catch {}
    }

    function transferFrom(uint256 fSeed, uint256 tSeed, uint256 amtSeed) external count("transferFrom") {
        address from = _pick(holders, fSeed);
        address spender = _pick(targets, tSeed);
        address to = _pick(targets, amtSeed);
        uint256 amt = bound(amtSeed, 1, token.balanceOf(from) + 1);
        vm.prank(from);
        token.approve(spender, amt); // approve is allowed; the _update hook is what blocks the move
        vm.prank(spender);
        try token.transferFrom(from, to, amt) {
            if (from != to) ghost_transferSucceeded = true;
        } catch {}
    }
}
