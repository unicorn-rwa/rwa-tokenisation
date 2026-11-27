// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console2} from "forge-std/Test.sol";
import {KYCRegistry} from "../../src/KYCRegistry.sol";
import {RegistryHandler} from "./handlers/RegistryHandler.sol";

/**
 * @title KYCRegistryInvariant
 * @notice Attestation-correctness invariants (edu/invariant-testing-guide.md Lens 1/3/6).
 *         Uses a fresh registry (not BaseTest's seeded one) so state is fully handler-driven.
 */
contract KYCRegistryInvariant is Test {
    KYCRegistry internal reg;
    RegistryHandler internal handler;

    address internal admin = makeAddr("kyc_admin");
    address internal attester = makeAddr("kyc_attester");
    address[] internal wallets;

    function setUp() public {
        reg = new KYCRegistry(admin, attester);

        wallets.push(makeAddr("kw0"));
        wallets.push(makeAddr("kw1"));
        wallets.push(makeAddr("kw2"));
        wallets.push(makeAddr("kw3"));

        handler = new RegistryHandler(reg, admin, attester, wallets);
        targetContract(address(handler));
    }

    // ── Lens 1: investor types are mutually exclusive ─────────────────────────
    /// If this ever broke, invest()'s per-track caps ($2.5k/$25k vs uncapped) would break.
    function invariant_typesMutuallyExclusive() public view {
        for (uint256 i; i < wallets.length; i++) {
            address w = wallets[i];
            uint256 n = (reg.isAccredited(w) ? 1 : 0) + (reg.isNonAccreditedUS(w) ? 1 : 0)
                + (reg.isRegSEligible(w) ? 1 : 0);
            assertLe(n, 1, "wallet has >1 investor type");
        }
    }

    // ── Lens 6: expiry never beats the max-duration ceiling (L-2 blast radius) ─
    function invariant_expiryCeiling() public view {
        for (uint256 i; i < wallets.length; i++) {
            address w = wallets[i];
            assertLe(reg.getAttestation(w).expiresAt, handler.ghost_writeCeiling(w), "expiry beat its write-time ceiling");
        }
    }

    // ── Lens 4: eligibility implies a currently-valid attestation ─────────────
    function invariant_eligibilityImpliesVerified() public view {
        for (uint256 i; i < wallets.length; i++) {
            address w = wallets[i];
            if (reg.isEligibleInvestor(w)) assertTrue(reg.isVerified(w), "eligible but not verified");
        }
    }

    // ── Lens 3: a revoked attestation can't be silently reactivated ───────────
    /// While revoked (and not re-issued via the admin-gated issue path), the wallet never verifies.
    /// Proves updateExpiry (attester-only) can't resurrect a revoked attestation.
    function invariant_revokeIsSticky() public view {
        for (uint256 i; i < wallets.length; i++) {
            address w = wallets[i];
            if (handler.ghost_revoked(w)) assertFalse(reg.isVerified(w), "revoked wallet verified");
        }
    }

    function invariant_callSummary() public view {
        console2.log("issue       ", handler.calls("issue"));
        console2.log("revoke      ", handler.calls("revoke"));
        console2.log("updateExpiry", handler.calls("updateExpiry"));
        console2.log("ever_issued ", handler.ever_issued() ? 1 : 0);
        console2.log("ever_revoked", handler.ever_revoked() ? 1 : 0);
        console2.log("ever_updated", handler.ever_updated() ? 1 : 0);
    }
}
