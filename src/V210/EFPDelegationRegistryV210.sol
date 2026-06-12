// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";

/**
 * @title EFPDelegationRegistryV210
 * @notice Concept V210 (part 1) — the approval registry behind EFP's delegation/RBAC layer.
 *         Accounts grant scoped roles to operators (apps, hot wallets, session keys, backends);
 *         graph contracts then accept `*For(account, ...)` calls from operators holding the
 *         matching role. This is the stateful-V2 answer to v1's Manager/User split.
 *
 * @dev Gasless onboarding follows the "gasless transaction with prior approval" flow
 *      (https://docs.ethcomments.xyz/post-comment-flows#3-gasless-transaction-with-prior-approval):
 *      the user signs ONE EIP-712 `GrantRoles` approval offchain; anyone (the app, a relayer)
 *      submits it and pays the gas; thereafter the operator acts for the user directly, paying
 *      gas itself. The user never needs ETH.
 *
 *      Escape hatches mirror that symmetry: `revokeRolesBySig` lets an ETH-less account revoke
 *      a misbehaving operator through any relayer, and `invalidateNonce` cancels a
 *      signed-but-unsubmitted approval the account has come to regret (plain `revokeRoles`
 *      cannot — an old signature would simply re-grant on submission).
 *
 *      Sequential nonces make every signed message single-use and strictly ordered: two
 *      messages signed at the same nonce are mutually exclusive (integrators should serialize
 *      approval signing), and a failed submission rolls the nonce back so queued approvals
 *      cannot be bricked. Verification is ECDSA-only; smart-contract wallets (ERC-1271) must
 *      use the direct, gas-paying entry points.
 */
contract EFPDelegationRegistryV210 is EIP712 {
    /// @notice Permits creating follow edges on behalf of the account.
    uint256 public constant ROLE_FOLLOW = 1 << 0;

    /// @notice Permits removing follow edges on behalf of the account.
    uint256 public constant ROLE_UNFOLLOW = 1 << 1;

    /// @notice Permits managing relationship flags (block/mute) on behalf of the account.
    uint256 public constant ROLE_FLAGS = 1 << 2;

    /// @notice EIP-712 type of the gasless approval message users sign.
    bytes32 public constant GRANT_ROLES_TYPEHASH =
        keccak256("GrantRoles(address account,address operator,uint256 roles,uint256 nonce,uint256 deadline)");

    /// @notice EIP-712 type of the gasless revocation message users sign.
    bytes32 public constant REVOKE_ROLES_TYPEHASH =
        keccak256("RevokeRoles(address account,address operator,uint256 roles,uint256 nonce,uint256 deadline)");

    /// @notice Role bitmap an account has granted to an operator.
    mapping(address account => mapping(address operator => uint256)) public rolesOf;

    /// @notice Sequential nonce per account, consumed by every `*BySig` call.
    mapping(address account => uint256) public nonces;

    /// @notice Emitted on every grant/revoke with the operator's resulting full bitmap.
    event RolesUpdated(address indexed account, address indexed operator, uint256 roles);

    /// @notice Emitted when an account burns its current nonce to cancel outstanding signatures.
    event NonceInvalidated(address indexed account, uint256 newNonce);

    constructor() EIP712("EFPDelegationRegistryV210", "1") {}

    /// @notice Adds `roles` to `operator`'s bitmap for `msg.sender` (bitwise OR).
    function grantRoles(address operator, uint256 roles) external {
        _updateRoles(msg.sender, operator, rolesOf[msg.sender][operator] | roles);
    }

    /// @notice Removes `roles` from `operator`'s bitmap for `msg.sender`.
    /// @dev Does NOT invalidate signed-but-unsubmitted approvals — use {invalidateNonce} too.
    function revokeRoles(address operator, uint256 roles) external {
        _updateRoles(msg.sender, operator, rolesOf[msg.sender][operator] & ~roles);
    }

    /**
     * @notice Burns `msg.sender`'s current nonce, cancelling every outstanding signed message
     *         (grant or revoke) that was issued against it.
     */
    function invalidateNonce() external {
        uint256 newNonce = ++nonces[msg.sender];
        emit NonceInvalidated(msg.sender, newNonce);
    }

    /**
     * @notice Applies a signed `GrantRoles` approval. Callable by anyone — the submitter pays
     *         the gas, which is what makes the flow gasless for `account`.
     * @param account The approving account (must be the EIP-712 signer).
     * @param operator The operator receiving `roles`.
     * @param roles Role bitmap to add (bitwise OR onto any existing grant).
     * @param deadline Timestamp after which the signed approval is no longer submittable.
     * @param signature 65-byte ECDSA signature over the typed `GrantRoles` data.
     */
    function grantRolesBySig(
        address account,
        address operator,
        uint256 roles,
        uint256 deadline,
        bytes calldata signature
    ) external {
        _verifySig(GRANT_ROLES_TYPEHASH, account, operator, roles, deadline, signature);
        _updateRoles(account, operator, rolesOf[account][operator] | roles);
    }

    /**
     * @notice Applies a signed `RevokeRoles` message — the gasless counterpart of
     *         {revokeRoles}, so an ETH-less account can cut off an operator via any relayer.
     */
    function revokeRolesBySig(
        address account,
        address operator,
        uint256 roles,
        uint256 deadline,
        bytes calldata signature
    ) external {
        _verifySig(REVOKE_ROLES_TYPEHASH, account, operator, roles, deadline, signature);
        _updateRoles(account, operator, rolesOf[account][operator] & ~roles);
    }

    /**
     * @notice Authorization check consumed by graph contracts.
     * @return True when `operator` is the account itself, or when `roles` is a nonzero bitmap
     *         every bit of which the operator holds. An empty bitmap authorizes nobody else —
     *         a consumer that computes roles dynamically must never default to "allowed".
     */
    function hasRoles(address account, address operator, uint256 roles) external view returns (bool) {
        if (operator == account) {
            return true;
        }
        return roles != 0 && (rolesOf[account][operator] & roles) == roles;
    }

    /// @return The EIP-712 domain separator (exposed for offchain signers and tests).
    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @dev Shared deadline + nonce + signer verification; the nonce increment is rolled back
    ///      on revert, so a failed submission never bricks a queued approval.
    function _verifySig(
        bytes32 typehash,
        address account,
        address operator,
        uint256 roles,
        uint256 deadline,
        bytes calldata signature
    ) internal {
        require(block.timestamp <= deadline, "EFPDelegationRegistryV210: signature expired");
        bytes32 structHash = keccak256(abi.encode(typehash, account, operator, roles, nonces[account]++, deadline));
        address signer = ECDSA.recover(_hashTypedDataV4(structHash), signature);
        require(signer == account, "EFPDelegationRegistryV210: invalid signature");
    }

    function _updateRoles(address account, address operator, uint256 newRoles) internal {
        rolesOf[account][operator] = newRoles;
        emit RolesUpdated(account, operator, newRoles);
    }
}
