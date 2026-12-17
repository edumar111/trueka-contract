// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title TruekaErrors
/// @notice All custom errors of the Trueka protocol, declared in a single place and shared by every module.
abstract contract TruekaErrors {
    /// @notice A required address is zero.
    error ZeroAddress();
    /// @notice A required amount is zero.
    error ZeroAmount();
    /// @notice The swap route is malformed (too short, fee count mismatch, same token in and out, or not WETH-based).
    error InvalidPath();
    /// @notice The payer's deadline has passed.
    error Expired();
    /// @notice The merchant's payment request has expired.
    error RequestExpired();
    /// @notice The payment request signature does not belong to the recipient.
    error InvalidSignature();
    /// @notice The single-use payment request has already been paid.
    error AlreadyPaid();
    /// @notice The merchant cancelled the payment request.
    error RequestCancelled();
    /// @notice The route does not end in the token requested by the merchant.
    error TokenMismatch();
    /// @notice The ETH refund to the payer failed.
    error EthTransferFailed();
    /// @notice ETH was sent by an address other than WETH.
    error UnexpectedEth();
    /// @notice The Permit2 permit is for a different token than the one being paid with.
    error PermitTokenMismatch();
    /// @notice The caller is not the emergency guardian (or the guardian has been renounced).
    error NotGuardian();
    /// @notice Payments are paused by the emergency guardian.
    error ContractPaused();
    /// @notice The contract is not paused.
    error NotPaused();
    /// @notice A new pause cannot start yet (cooldown after the previous pause).
    error PauseCooldownActive();
    /// @notice There is no pending treasury change.
    error NoPendingTreasury();
    /// @notice The treasury change timelock has not elapsed yet.
    error TreasuryTimelockActive();
}
