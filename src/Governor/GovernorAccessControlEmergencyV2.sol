// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {GovernorAccessControlV2} from "./GovernorAccessControlV2.sol";
import {AmountCap, AmountCapLib} from "evk/EVault/shared/types/AmountCap.sol";
import {IGovernance} from "evk/EVault/IEVault.sol";
import "evk/EVault/shared/Constants.sol";

/// @title GovernorAccessControlEmergencyV2
/// @custom:security-contact security@euler.xyz
/// @author Euler Labs (https://www.eulerlabs.com/)
/// @notice A limited governor contract that allows whitelisted callers to call specific functions on target contracts.
/// It special cases setting LTVs, setting hook config and setting caps to enable custom emergency flows.
contract GovernorAccessControlEmergencyV2 is GovernorAccessControlV2 {
    using AmountCapLib for AmountCap;

    /// @notice Role identifier for emergency borrow LTV adjustments
    bytes32 public constant LTV_EMERGENCY_ROLE = keccak256("LTV_EMERGENCY_ROLE");

    /// @notice Role identifier for emergency vault operations disabling
    bytes32 public constant HOOK_EMERGENCY_ROLE = keccak256("HOOK_EMERGENCY_ROLE");

    /// @notice Role identifier for emergency supply and borrow caps adjustments
    bytes32 public constant CAPS_EMERGENCY_ROLE = keccak256("CAPS_EMERGENCY_ROLE");

    /// @notice Constructor
    /// @param evc The address of the EVC.
    /// @param admin The address to be granted the DEFAULT_ADMIN_ROLE.
    constructor(address evc, address admin) GovernorAccessControlV2(evc, admin) {}

    /// @dev Emergency process allows authorized users to lower borrow LTV without changing liquidation LTV. As with all
    /// changes to borrow LTV, this takes effect immediately. The current ramp state for liquidation LTV (if any) is
    /// preserved, overriding passed rampDuration parameter if necessary. The passed liquidationLTV parameter is ignored
    /// and the current liquidation LTV is used instead.
    /// @dev The vault restarts the ramp from the current liquidation LTV rounded down, so every call during a ramp can
    /// lower the liquidation LTV by up to 1 bps. For that reason, while the ramp is in progress the emergency process
    /// only allows to lower the borrow LTV to zero, which cannot be repeated.
    /// @dev The emergency process only applies to the callers that have neither the wildcard nor the selector role.
    /// The parameters passed by the callers that have one of these roles are never overridden.
    function setLTV(address collateral, uint16 borrowLTV, uint16 liquidationLTV, uint32 rampDuration)
        external
        virtual
        onlyEVCAccountOwner
    {
        IGovernance vault = IGovernance(_targetContract());
        (uint16 currentBorrowLTV, uint16 currentLiquidationLTV,, uint48 currentTargetTimestamp,) =
            vault.LTVFull(collateral);
        bool isEmergencyOnlyCaller = _isEmergencyOnlyCaller(LTV_EMERGENCY_ROLE);

        if (isEmergencyOnlyCaller) {
            // the emergency process cannot change the liquidation LTV, hence the passed value is ignored. otherwise,
            // the call would revert if the liquidation LTV was changed in the meantime
            liquidationLTV = currentLiquidationLTV;

            // nothing to do if the emergency change is already in place. reverting would revert the whole batch
            if (borrowLTV == currentBorrowLTV) return;
        }

        bool isEmergency = borrowLTV < currentBorrowLTV && liquidationLTV == currentLiquidationLTV
            && (borrowLTV == 0 || currentTargetTimestamp <= block.timestamp);

        if (isEmergency && isEmergencyOnlyCaller) {
            // the vault rejects a ramp if the liquidation LTV, which it rounds down, has already reached the target
            bool isRampOver =
                currentTargetTimestamp <= block.timestamp || vault.LTVLiquidation(collateral) <= liquidationLTV;
            rampDuration = isRampOver ? 0 : uint32(currentTargetTimestamp - block.timestamp);
        } else {
            _authenticateCaller();
        }

        vault.setLTV(collateral, borrowLTV, liquidationLTV, rampDuration);
    }

    /// @dev Emergency process allows authorized users to disable all operations on the vault.
    function setHookConfig(address newHookTarget, uint32 newHookedOps) external virtual onlyEVCAccountOwner {
        IGovernance vault = IGovernance(_targetContract());
        bool isEmergency = newHookTarget == address(0) && newHookedOps == OP_MAX_VALUE - 1;

        if (!isEmergency || !hasRole(HOOK_EMERGENCY_ROLE, _msgSender())) {
            _authenticateCaller();
        }

        vault.setHookConfig(newHookTarget, newHookedOps);
    }

    /// @dev Emergency process allows authorized users to lower the caps.
    function setCaps(uint16 supplyCap, uint16 borrowCap) external virtual onlyEVCAccountOwner {
        IGovernance vault = IGovernance(_targetContract());
        uint256 supplyCapResolved = AmountCap.wrap(supplyCap).resolve();
        uint256 borrowCapResolved = AmountCap.wrap(borrowCap).resolve();
        (uint256 currentSupplyCapResolved, uint256 currentBorrowCapResolved) = vault.caps();
        currentSupplyCapResolved = AmountCap.wrap(uint16(currentSupplyCapResolved)).resolve();
        currentBorrowCapResolved = AmountCap.wrap(uint16(currentBorrowCapResolved)).resolve();

        bool isEmergency = (
            supplyCapResolved < currentSupplyCapResolved || borrowCapResolved < currentBorrowCapResolved
        ) && (supplyCapResolved <= currentSupplyCapResolved && borrowCapResolved <= currentBorrowCapResolved);

        if (!isEmergency || !hasRole(CAPS_EMERGENCY_ROLE, _msgSender())) {
            _authenticateCaller();
        }

        vault.setCaps(supplyCap, borrowCap);
    }

    /// @notice Checks whether the caller has the emergency role, but neither the wildcard nor the selector role.
    /// @param emergencyRole The emergency role to check.
    /// @return True if the caller can only use the emergency process.
    function _isEmergencyOnlyCaller(bytes32 emergencyRole) internal view returns (bool) {
        address sender = _msgSender();
        return hasRole(emergencyRole, sender) && !hasRole(WILD_CARD, sender) && !hasRole(msg.sig, sender);
    }
}
