// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KYCRegistry} from "../../../src/KYCRegistry.sol";

/**
 * @title RegistryHandler
 * @notice Drives a KYCRegistry through random issue / revoke / updateExpiry / restrict / warp
 *         sequences over a fixed wallet set. Expiries are deliberately fuzzed ABOVE the max-duration
 *         ceiling so the revert path is exercised; the ghost_writeCeiling records the ceiling that
 *         applied at each successful write, so the test can prove no write ever beats it.
 */
contract RegistryHandler is Test {
    KYCRegistry public immutable reg;
    address public immutable admin;
    address public immutable attester;
    address[] public wallets;

    // ghost: the max expiry that was permissible at the last successful write for this wallet
    mapping(address => uint64) public ghost_writeCeiling;
    // ghost: wallet is currently in a revoked state and has NOT been re-issued since
    mapping(address => bool) public ghost_revoked;

    mapping(bytes32 => uint256) public calls;
    bool public ever_issued;
    bool public ever_revoked;
    bool public ever_updated;

    constructor(KYCRegistry _reg, address _admin, address _attester, address[] memory _wallets) {
        reg = _reg;
        admin = _admin;
        attester = _attester;
        wallets = _wallets;
    }

    modifier count(bytes32 k) {
        calls[k]++;
        _;
    }

    function _wallet(uint256 s) internal view returns (address) {
        return wallets[bound(s, 0, wallets.length - 1)];
    }

    function _country(uint256 s) internal pure returns (bytes2) {
        uint256 i = bound(s, 0, 3);
        if (i == 0) return bytes2("US");
        if (i == 1) return bytes2("UA");
        if (i == 2) return bytes2("GB");
        return bytes2("FR");
    }

    function issue(uint256 wSeed, uint256 typeSeed, uint256 expSeed, uint256 cSeed, uint256 compSeed)
        external
        count("issue")
    {
        address w = _wallet(wSeed);
        uint256 t = bound(typeSeed, 0, 2); // exactly one investor type (contract requires it)
        uint64 maxDur = reg.MAX_ATTESTATION_DURATION();
        // span valid AND over-ceiling expiries so both the accept and revert paths run
        uint64 exp = uint64(bound(expSeed, block.timestamp + 1, block.timestamp + maxDur + 30 days));
        vm.prank(attester);
        try reg.issueAttestation(w, t == 0, t == 1, t == 2, _country(cSeed), exp, bytes32(0), compSeed % 2 == 0)
        {
            ghost_writeCeiling[w] = uint64(block.timestamp) + maxDur;
            ghost_revoked[w] = false; // re-issue reactivates
            ever_issued = true;
        } catch {}
    }

    function revoke(uint256 wSeed) external count("revoke") {
        address w = _wallet(wSeed);
        vm.prank(attester);
        try reg.revokeAttestation(w) {
            ghost_revoked[w] = true;
            ever_revoked = true;
        } catch {}
    }

    function updateExpiry(uint256 wSeed, uint256 expSeed) external count("updateExpiry") {
        address w = _wallet(wSeed);
        uint64 maxDur = reg.MAX_ATTESTATION_DURATION();
        uint64 exp = uint64(bound(expSeed, block.timestamp + 1, block.timestamp + maxDur + 30 days));
        vm.prank(attester);
        try reg.updateExpiry(w, exp) {
            ghost_writeCeiling[w] = uint64(block.timestamp) + maxDur;
            ever_updated = true;
        } catch {}
    }

    function restrictCountry(uint256 cSeed) external count("restrictCountry") {
        vm.prank(admin);
        try reg.restrictCountry(_country(cSeed)) {} catch {}
    }

    function allowCountry(uint256 cSeed) external count("allowCountry") {
        vm.prank(admin);
        try reg.allowCountry(_country(cSeed)) {} catch {}
    }

    function warp(uint256 secs) external count("warp") {
        secs = bound(secs, 1 hours, 120 days);
        vm.warp(block.timestamp + secs);
    }

    function walletsLength() external view returns (uint256) {
        return wallets.length;
    }
}
