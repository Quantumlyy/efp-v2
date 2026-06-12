// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPDelegatedGraphV210} from "@efp/v2/V210/EFPDelegatedGraphV210.sol";
import {EFPDelegationRegistryV210} from "@efp/v2/V210/EFPDelegationRegistryV210.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPDelegationV210Test
/// @notice Unit tests for {EFPDelegationRegistryV210} + {EFPDelegatedGraphV210}: role scoping,
///         revocation, and the gasless prior-approval flow (user signs once, relayer submits,
///         operator acts thereafter).
contract EFPDelegationV210Test is Test {
    EFPDelegationRegistryV210 internal delegation;
    EFPDelegatedGraphV210 internal graph;

    address internal user;
    uint256 internal userKey;
    address internal operatorApp = address(0x0A99); // the app acting on the user's behalf
    address internal relayer = address(0x4E1A); // pays gas for the approval transaction
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);

    // Local mirrors (also asserted against both contracts' constants).
    uint256 internal constant ROLE_FOLLOW = 1 << 0;
    uint256 internal constant ROLE_UNFOLLOW = 1 << 1;
    uint256 internal constant ROLE_FLAGS = 1 << 2;

    function setUp() public {
        delegation = new EFPDelegationRegistryV210();
        graph = new EFPDelegatedGraphV210(address(delegation));
        (user, userKey) = makeAddrAndKey("user");
    }

    /// @dev Builds the EIP-712 signature for a GrantRoles approval.
    function _signGrant(uint256 key, address account, address operator, uint256 roles, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        return _signTyped(key, delegation.GRANT_ROLES_TYPEHASH(), account, operator, roles, nonce, deadline);
    }

    /// @dev Builds the EIP-712 signature for a RevokeRoles message.
    function _signRevoke(uint256 key, address account, address operator, uint256 roles, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        return _signTyped(key, delegation.REVOKE_ROLES_TYPEHASH(), account, operator, roles, nonce, deadline);
    }

    function _signTyped(
        uint256 key,
        bytes32 typehash,
        address account,
        address operator,
        uint256 roles,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes memory) {
        bytes32 structHash = keccak256(abi.encode(typehash, account, operator, roles, nonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", delegation.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function test_RoleConstants_MatchAcrossContracts() public view {
        assertEq(delegation.ROLE_FOLLOW(), ROLE_FOLLOW);
        assertEq(delegation.ROLE_UNFOLLOW(), ROLE_UNFOLLOW);
        assertEq(delegation.ROLE_FLAGS(), ROLE_FLAGS);
        assertEq(graph.ROLE_FOLLOW(), ROLE_FOLLOW);
        assertEq(graph.ROLE_UNFOLLOW(), ROLE_UNFOLLOW);
        assertEq(graph.ROLE_FLAGS(), ROLE_FLAGS);
    }

    function test_SelfActions_NeedNoRoles() public {
        vm.startPrank(user);
        graph.follow(bob);
        assertTrue(graph.isFollowing(user, bob));
        graph.unfollow(bob);
        vm.stopPrank();
        assertFalse(graph.isFollowing(user, bob));
    }

    function test_RevertWhen_OperatorHasNoRole() public {
        vm.prank(operatorApp);
        vm.expectRevert(bytes("EFPDelegatedGraphV210: not authorized"));
        graph.followFor(user, bob);
    }

    function test_GrantRoles_ScopesActionsPerRole() public {
        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_FOLLOW);

        // FOLLOW role lets the operator create edges for the user...
        vm.prank(operatorApp);
        graph.followFor(user, bob);
        assertTrue(graph.isFollowing(user, bob));

        // ...but not remove them: roles are scoped per action.
        vm.prank(operatorApp);
        vm.expectRevert(bytes("EFPDelegatedGraphV210: not authorized"));
        graph.unfollowFor(user, bob);

        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_UNFOLLOW);
        vm.prank(operatorApp);
        graph.unfollowFor(user, bob);
        assertFalse(graph.isFollowing(user, bob));
    }

    function test_RevokeRoles_DisablesActions() public {
        vm.startPrank(user);
        delegation.grantRoles(operatorApp, ROLE_FOLLOW | ROLE_UNFOLLOW);
        delegation.revokeRoles(operatorApp, ROLE_FOLLOW);
        vm.stopPrank();

        assertEq(delegation.rolesOf(user, operatorApp), ROLE_UNFOLLOW);

        vm.prank(operatorApp);
        vm.expectRevert(bytes("EFPDelegatedGraphV210: not authorized"));
        graph.followFor(user, bob);
    }

    function test_FlagsRole_GatesPolicyActions() public {
        vm.prank(operatorApp);
        vm.expectRevert(bytes("EFPDelegatedGraphV210: not authorized"));
        graph.setBlockedFor(user, bob, true);

        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_FLAGS);

        vm.startPrank(operatorApp);
        graph.setBlockedFor(user, bob, true);
        graph.setMutedFor(user, carol, true);
        vm.stopPrank();

        assertTrue(graph.isBlocked(user, bob));
        assertTrue(graph.isMuted(user, carol));
    }

    function test_RolesUpdated_EmitsFullBitmap() public {
        vm.expectEmit(true, true, false, true);
        emit EFPDelegationRegistryV210.RolesUpdated(user, operatorApp, ROLE_FOLLOW | ROLE_FLAGS);
        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_FOLLOW | ROLE_FLAGS);
    }

    function test_GaslessApprovalFlow_EndToEnd() public {
        // The user never sends a transaction: they only sign the one-time approval
        // (ethcomments "gasless transaction with prior approval" flow).
        uint256 roles = ROLE_FOLLOW | ROLE_UNFOLLOW;
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _signGrant(userKey, user, operatorApp, roles, 0, deadline);

        // A relayer (or the app itself) pays gas to land the approval.
        vm.prank(relayer);
        delegation.grantRolesBySig(user, operatorApp, roles, deadline, sig);

        assertEq(delegation.rolesOf(user, operatorApp), roles);
        assertEq(delegation.nonces(user), 1);

        // From here on the app acts for the user, paying gas itself.
        vm.prank(operatorApp);
        graph.followFor(user, bob);
        assertTrue(graph.isFollowing(user, bob));
        assertEq(graph.followingCount(user), 1);
        assertEq(graph.followerCount(bob), 1);

        vm.prank(operatorApp);
        graph.unfollowFor(user, bob);
        assertFalse(graph.isFollowing(user, bob));
    }

    function test_RevertWhen_ApprovalSigReplayed() public {
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _signGrant(userKey, user, operatorApp, ROLE_FOLLOW, 0, deadline);

        vm.prank(relayer);
        delegation.grantRolesBySig(user, operatorApp, ROLE_FOLLOW, deadline, sig);

        // The nonce moved on; the same signature can never apply twice.
        vm.prank(relayer);
        vm.expectRevert(bytes("EFPDelegationRegistryV210: invalid signature"));
        delegation.grantRolesBySig(user, operatorApp, ROLE_FOLLOW, deadline, sig);
    }

    function test_RevertWhen_ApprovalSigExpired() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signGrant(userKey, user, operatorApp, ROLE_FOLLOW, 0, deadline);

        vm.warp(deadline + 1);
        vm.prank(relayer);
        vm.expectRevert(bytes("EFPDelegationRegistryV210: signature expired"));
        delegation.grantRolesBySig(user, operatorApp, ROLE_FOLLOW, deadline, sig);
    }

    function test_RevertWhen_ApprovalSigFromWrongSigner() public {
        (, uint256 malloryKey) = makeAddrAndKey("mallory");
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _signGrant(malloryKey, user, operatorApp, ROLE_FOLLOW, 0, deadline);

        vm.prank(relayer);
        vm.expectRevert(bytes("EFPDelegationRegistryV210: invalid signature"));
        delegation.grantRolesBySig(user, operatorApp, ROLE_FOLLOW, deadline, sig);
    }

    function test_InvalidateNonce_CancelsOutstandingSignedApproval() public {
        uint256 deadline = block.timestamp + 30 days;
        bytes memory sig = _signGrant(userKey, user, operatorApp, ROLE_FOLLOW, 0, deadline);

        // The user regrets the signed-but-unsubmitted approval and cancels it onchain.
        vm.prank(user);
        delegation.invalidateNonce();
        assertEq(delegation.nonces(user), 1);

        vm.prank(relayer);
        vm.expectRevert(bytes("EFPDelegationRegistryV210: invalid signature"));
        delegation.grantRolesBySig(user, operatorApp, ROLE_FOLLOW, deadline, sig);
    }

    function test_RevokeRolesBySig_GaslessRevocation() public {
        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_FOLLOW | ROLE_UNFOLLOW);

        // An ETH-less user can revoke through any relayer — same signed-approval machinery.
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _signRevoke(userKey, user, operatorApp, ROLE_FOLLOW, 0, deadline);
        vm.prank(relayer);
        delegation.revokeRolesBySig(user, operatorApp, ROLE_FOLLOW, deadline, sig);

        assertEq(delegation.rolesOf(user, operatorApp), ROLE_UNFOLLOW);
        assertEq(delegation.nonces(user), 1);
    }

    function test_RevertWhen_RelayerTampersWithSignedParams() public {
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _signGrant(userKey, user, operatorApp, ROLE_FOLLOW, 0, deadline);

        // Widening the role bitmap behind a valid signature must fail...
        vm.prank(relayer);
        vm.expectRevert(bytes("EFPDelegationRegistryV210: invalid signature"));
        delegation.grantRolesBySig(user, operatorApp, ROLE_FOLLOW | ROLE_FLAGS, deadline, sig);

        // ...as must redirecting the grant to a different operator.
        vm.prank(relayer);
        vm.expectRevert(bytes("EFPDelegationRegistryV210: invalid signature"));
        delegation.grantRolesBySig(user, relayer, ROLE_FOLLOW, deadline, sig);

        // Failed submissions roll back the nonce, so the genuine approval still lands.
        vm.prank(relayer);
        delegation.grantRolesBySig(user, operatorApp, ROLE_FOLLOW, deadline, sig);
        assertEq(delegation.rolesOf(user, operatorApp), ROLE_FOLLOW);
    }

    function test_HasRoles_ZeroBitmapOnlyAuthorizesSelf() public view {
        assertTrue(delegation.hasRoles(user, user, 0));
        // Hardened: an empty role request must not authorize arbitrary operators.
        assertFalse(delegation.hasRoles(user, operatorApp, 0));
    }

    function test_HasRoles_RequiresEveryRequestedBit() public {
        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_FOLLOW);

        assertTrue(delegation.hasRoles(user, operatorApp, ROLE_FOLLOW));
        assertFalse(delegation.hasRoles(user, operatorApp, ROLE_FOLLOW | ROLE_UNFOLLOW));
    }

    function test_BatchFor_UnderDelegation() public {
        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_FOLLOW | ROLE_UNFOLLOW);

        address[] memory targets = new address[](2);
        targets[0] = bob;
        targets[1] = carol;

        vm.prank(operatorApp);
        graph.batchFollowFor(user, targets);
        assertEq(graph.followingCount(user), 2);
        assertTrue(graph.isFollowing(user, carol));

        vm.prank(operatorApp);
        graph.batchUnfollowFor(user, targets);
        assertEq(graph.followingCount(user), 0);
    }

    function test_Events_CarryTheOperator() public {
        vm.prank(user);
        delegation.grantRoles(operatorApp, ROLE_FOLLOW);

        vm.expectEmit(true, true, false, true);
        emit EFPDelegatedGraphV210.Follow(user, bob, operatorApp);
        vm.prank(operatorApp);
        graph.followFor(user, bob);
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(user);
        graph.follow(bob);
        vm.expectRevert(bytes("EFPDelegatedGraphV210: already following"));
        graph.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(user);
        vm.expectRevert(bytes("EFPDelegatedGraphV210: self edge"));
        graph.follow(user);
        vm.expectRevert(bytes("EFPDelegatedGraphV210: zero target"));
        graph.follow(address(0));
        vm.stopPrank();
    }

    /// @dev Self-path round trip for any distinct pair.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        graph.follow(to);
        assertTrue(graph.isFollowing(from, to));
        graph.unfollow(to);
        vm.stopPrank();

        assertFalse(graph.isFollowing(from, to));
        assertEq(graph.followerCount(to), 0);
        assertEq(graph.followingCount(from), 0);
    }
}

/// @title EFPDelegatedGraphV210GasBench
/// @notice Shared concept gas scenarios routed through the delegated `*For` surface (with the
///         account as its own operator), so every write pays the external `hasRoles` staticcall —
///         the honest cost of the delegation architecture relative to V201's raw numbers.
contract EFPDelegatedGraphV210GasBench is ConceptGasBench {
    EFPDelegationRegistryV210 internal delegation;
    EFPDelegatedGraphV210 internal graph;

    function setUp() public {
        delegation = new EFPDelegationRegistryV210();
        graph = new EFPDelegatedGraphV210(address(delegation));
        _seedGraph();
    }

    function _gasFollow(address from, address to) internal override {
        vm.prank(from);
        graph.followFor(from, to);
    }

    function _gasUnfollow(address from, address to) internal override {
        vm.prank(from);
        graph.unfollowFor(from, to);
    }

    function _gasBatchFollow(address from, address[] memory targets) internal override {
        vm.prank(from);
        graph.batchFollowFor(from, targets);
    }
}
