// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @notice Subset of Uniswap Permit2 (SignatureTransfer).
/// @dev Permit2 is deployed at 0x000000000022D473030F116dDEE9F6B43aC78BA3 on every network.
interface ISignatureTransfer {
    struct TokenPermissions {
        address token;
        uint256 amount; // maximum amount that can be transferred with this signature
    }

    struct PermitTransferFrom {
        TokenPermissions permitted;
        uint256 nonce; // single-use nonce (unordered)
        uint256 deadline;
    }

    struct SignatureTransferDetails {
        address to;
        uint256 requestedAmount;
    }

    /// @notice Transfers tokens from `owner` using their signature. The signed `spender` is `msg.sender`.
    function permitTransferFrom(
        PermitTransferFrom memory permit,
        SignatureTransferDetails calldata transferDetails,
        address owner,
        bytes calldata signature
    ) external;
}
