// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {TruekaErrors} from "./TruekaErrors.sol";

/// @title EmergencyGuardian
/// @notice Limited, temporary and renounceable emergency powers for the pilot phase:
///         - pause payments for at most `MAX_PAUSE_DURATION` (the pause lifts by itself), with a cooldown
///           of `PAUSE_COOLDOWN` before a new pause can start;
///         - change the treasury through a public `TREASURY_TIMELOCK`;
///         - renounce the role forever, which makes the contract fully immutable.
/// @dev The guardian can stop, never steal: it cannot move user funds, change the fee, the router, WETH or Permit2,
///      block a specific address or upgrade code. The role cannot be transferred: the guardian is meant to be a
///      Safe multisig whose signers are rotated inside the Safe. Deploying with `guardian = address(0)` starts the
///      contract with no guardian at all.
abstract contract EmergencyGuardian is TruekaErrors {
    /// @notice Maximum duration of a pause; it lifts automatically afterwards.
    uint64 public constant MAX_PAUSE_DURATION = 7 days;
    /// @notice Minimum time between the end of a pause and the start of the next one.
    uint64 public constant PAUSE_COOLDOWN = 3 days;
    /// @notice Delay between proposing and applying a treasury change.
    uint64 public constant TREASURY_TIMELOCK = 48 hours;

    // Storage is packed: [guardian | pausedUntil] [treasury | nextPauseAllowedAt]
    // [pendingTreasury | treasuryChangeReadyAt]. Timestamps fit in uint64 for billions of years.

    /// @notice Emergency guardian (a Safe multisig); `address(0)` when there is none or after renouncing.
    address public guardian;
    /// @notice Payments are paused while `block.timestamp < pausedUntil`.
    uint64 public pausedUntil;
    /// @notice Fee recipient (intended to be a Safe multisig, different from the guardian).
    address public treasury;
    /// @notice Earliest timestamp at which a new pause can start.
    uint64 public nextPauseAllowedAt;
    /// @notice Treasury proposed by the guardian; `address(0)` when there is no pending change.
    address public pendingTreasury;
    /// @notice Timestamp from which `acceptTreasury` can apply `pendingTreasury`.
    uint64 public treasuryChangeReadyAt;

    event Paused(uint64 until);
    event Unpaused();
    event TreasuryProposed(address indexed newTreasury, uint64 readyAt);
    event TreasuryChanged(address indexed oldTreasury, address indexed newTreasury);
    event TreasuryProposalCancelled(address indexed cancelledTreasury);
    event GuardianRenounced();

    modifier onlyGuardian() {
        if (msg.sender != guardian) revert NotGuardian();
        _;
    }

    modifier whenNotPaused() {
        if (isPaused()) revert ContractPaused();
        _;
    }

    /// @param treasury_ Initial fee recipient (required).
    /// @param guardian_ Emergency guardian; `address(0)` to deploy without one.
    // `guardian_ = address(0)` is valid on purpose: it deploys the contract without a guardian.
    // forge-lint: disable-next-line(missing-zero-check)
    constructor(address treasury_, address guardian_) {
        if (treasury_ == address(0)) revert ZeroAddress();
        treasury = treasury_;
        // aderyn-ignore-next-line(state-no-address-check)
        guardian = guardian_;
    }

    /// @dev Current timestamp as uint64 (checked cast).
    function _now() private view returns (uint64) {
        return SafeCast.toUint64(block.timestamp);
    }

    /// @notice True while payments are paused.
    function isPaused() public view returns (bool) {
        // Pause windows are measured in days; a few seconds of sequencer drift are irrelevant.
        // slither-disable-start timestamp
        // forge-lint: disable-next-line(block-timestamp)
        return block.timestamp < pausedUntil;
        // slither-disable-end timestamp
    }

    /// @notice Pauses all payments for `MAX_PAUSE_DURATION`. Cancelling requests and views keep working.
    function pause() external onlyGuardian {
        // slither-disable-start timestamp
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < nextPauseAllowedAt) revert PauseCooldownActive();
        // slither-disable-end timestamp
        uint64 until = _now() + MAX_PAUSE_DURATION;
        pausedUntil = until;
        nextPauseAllowedAt = until + PAUSE_COOLDOWN;
        emit Paused(until);
    }

    /// @notice Ends the current pause early; the cooldown starts now.
    function unpause() external onlyGuardian {
        if (!isPaused()) revert NotPaused();
        pausedUntil = _now();
        nextPauseAllowedAt = _now() + PAUSE_COOLDOWN;
        emit Unpaused();
    }

    /// @notice Proposes a new treasury, applicable after `TREASURY_TIMELOCK`. Replaces any previous proposal.
    function proposeTreasury(address newTreasury) external onlyGuardian {
        if (newTreasury == address(0)) revert ZeroAddress();
        uint64 readyAt = _now() + TREASURY_TIMELOCK;
        pendingTreasury = newTreasury;
        treasuryChangeReadyAt = readyAt;
        emit TreasuryProposed(newTreasury, readyAt);
    }

    /// @notice Applies the pending treasury once the timelock has elapsed. Callable by anyone.
    function acceptTreasury() external {
        address newTreasury = pendingTreasury;
        if (newTreasury == address(0)) revert NoPendingTreasury();
        // slither-disable-start timestamp
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < treasuryChangeReadyAt) revert TreasuryTimelockActive();
        // slither-disable-end timestamp

        address oldTreasury = treasury;
        treasury = newTreasury;
        delete pendingTreasury;
        delete treasuryChangeReadyAt;
        emit TreasuryChanged(oldTreasury, newTreasury);
    }

    /// @notice Cancels the pending treasury change.
    function cancelTreasury() external onlyGuardian {
        address cancelled = pendingTreasury;
        if (cancelled == address(0)) revert NoPendingTreasury();
        delete pendingTreasury;
        delete treasuryChangeReadyAt;
        emit TreasuryProposalCancelled(cancelled);
    }

    /// @notice Renounces the guardian role forever: ends any active pause, cancels any pending treasury change
    ///         and leaves the contract fully immutable.
    function renounceGuardian() external onlyGuardian {
        delete guardian;
        delete pausedUntil;
        address cancelled = pendingTreasury;
        if (cancelled != address(0)) {
            delete pendingTreasury;
            delete treasuryChangeReadyAt;
            emit TreasuryProposalCancelled(cancelled);
        }
        emit GuardianRenounced();
    }
}
