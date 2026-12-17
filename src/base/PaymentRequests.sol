// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {TruekaErrors} from "./TruekaErrors.sol";

/// @title PaymentRequests
/// @notice Merchant-signed payment requests: EIP-712 typed data, signature validation, per-merchant status
///         (single-use requests and cancellation) and the related view functions.
/// @dev Holds no funds and makes no token transfers; settlement lives in `SwapSettlement`.
abstract contract PaymentRequests is EIP712, TruekaErrors {
    enum PaymentStatus {
        None,
        Paid,
        Cancelled
    }

    /// @notice Payment request signed by the merchant (`recipient`).
    struct PaymentRequest {
        address recipient; // who gets paid and signs
        address tokenOut; // token to receive
        uint256 amountOut; // exact gross amount
        bytes32 paymentRef; // order or product ID
        uint256 expiry; // expiration (timestamp)
        bool singleUse; // true = can be paid only once
    }

    bytes32 public constant PAYMENT_REQUEST_TYPEHASH = keccak256(
        "PaymentRequest(address recipient,address tokenOut,uint256 amountOut,bytes32 paymentRef,uint256 expiry,bool singleUse)"
    );

    /// @notice Status of each signed payment request, keyed by `paymentId(recipient, paymentRef)`.
    mapping(bytes32 paymentId => PaymentStatus) public paymentStatus;

    event PaymentRequestCancelled(bytes32 indexed paymentId, address indexed recipient, bytes32 indexed paymentRef);

    constructor() EIP712("Trueka", "1") {}

    /// @notice Cancels one of the caller's own requests: no signed request with that reference can be paid anymore.
    /// @dev Only affects `paymentId(msg.sender, paymentRef)`.
    function cancelPaymentRequest(bytes32 paymentRef) external {
        bytes32 id = paymentId(msg.sender, paymentRef);
        PaymentStatus status = paymentStatus[id];
        if (status == PaymentStatus.Paid) revert AlreadyPaid();
        if (status == PaymentStatus.Cancelled) revert RequestCancelled();

        paymentStatus[id] = PaymentStatus.Cancelled;
        emit PaymentRequestCancelled(id, msg.sender, paymentRef);
    }

    /// @notice Unique ID of a payment request, per merchant.
    function paymentId(address recipient, bytes32 paymentRef) public pure returns (bytes32) {
        return keccak256(abi.encode(recipient, paymentRef));
    }

    /// @notice True if the single-use request `paymentRef` of `recipient` has already been paid.
    function isPaid(address recipient, bytes32 paymentRef) external view returns (bool) {
        return paymentStatus[paymentId(recipient, paymentRef)] == PaymentStatus.Paid;
    }

    /// @notice EIP-712 digest the merchant must sign.
    function hashPaymentRequest(PaymentRequest calldata req) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    PAYMENT_REQUEST_TYPEHASH,
                    req.recipient,
                    req.tokenOut,
                    req.amountOut,
                    req.paymentRef,
                    req.expiry,
                    req.singleUse
                )
            )
        );
    }

    /// @notice EIP-712 domain separator (name "Trueka", version "1", chainId, this contract).
    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @dev Validates a signed request and, if it is single-use, marks it as paid.
    function _useRequest(PaymentRequest calldata req, bytes calldata signature) internal {
        if (req.recipient == address(0) || req.tokenOut == address(0)) revert ZeroAddress();
        if (req.amountOut == 0) revert ZeroAmount();
        // Expiry is set in minutes/days by the merchant; a few seconds of sequencer drift are irrelevant.
        // slither-disable-start timestamp
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > req.expiry) revert RequestExpired();
        // slither-disable-end timestamp

        bytes32 id = paymentId(req.recipient, req.paymentRef);
        PaymentStatus status = paymentStatus[id];
        if (status == PaymentStatus.Cancelled) revert RequestCancelled();
        if (req.singleUse) {
            if (status == PaymentStatus.Paid) revert AlreadyPaid();
            paymentStatus[id] = PaymentStatus.Paid;
        }

        if (!_isValidSignature(req.recipient, hashPaymentRequest(req), signature)) revert InvalidSignature();
    }

    /// @dev Accepts an ECDSA signature from `signer` itself and, if it does not match, falls back to ERC-1271.
    ///      ECDSA is tried first because `SignatureChecker.isValidSignatureNow` only uses ERC-1271 when the
    ///      address has code, which would reject an EOA with an EIP-7702 delegation whose delegate contract does
    ///      not implement ERC-1271, even when it signs with its own key. This is safe: no private key can be
    ///      obtained for a regular contract address, and in a 7702 account the key still owns the account.
    function _isValidSignature(address signer, bytes32 hash, bytes calldata signature) private view returns (bool) {
        // The third return value only details the error; `err` itself is checked.
        // slither-disable-start unused-return
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(hash, signature);
        // slither-disable-end unused-return
        if (err == ECDSA.RecoverError.NoError && recovered == signer) return true;
        return SignatureChecker.isValidERC1271SignatureNow(signer, hash, signature);
    }
}
