// SPDX-License-Identifier: GPL-2.0-or-later

pragma solidity ^0.8.0;

import {SelectorAccessControl} from "../AccessControl/SelectorAccessControl.sol";
import {RevertBytes} from "evk/EVault/shared/lib/RevertBytes.sol";
import {IGovernance} from "evk/EVault/IEVault.sol";
import {Governable} from "euler-price-oracle/lib/Governable.sol";

/// @title GovernorAccessControlV2
/// @custom:security-contact security@euler.xyz
/// @author Euler Labs (https://www.eulerlabs.com/)
/// @notice A limited governor contract that allows whitelisted callers to call specific functions on target contracts.
contract GovernorAccessControlV2 is SelectorAccessControl {
    /// @notice Error thrown when the message data is invalid.
    error MsgDataInvalid();

    /// @notice Error thrown when the target contract is invalid.
    error TargetContractInvalid();

    /// @notice Constructor
    /// @param evc The address of the EVC.
    /// @param admin The address to be granted the DEFAULT_ADMIN_ROLE.
    constructor(address evc, address admin) SelectorAccessControl(evc, admin) {}

    /// @notice Fallback function to forward calls to target contracts.
    /// @dev This function authenticates the caller, extracts the target contract address from the calldata, and
    /// forwards the call to the target contract.
    /// @dev An `isValidSignature` call from the EVC reverts in `_authenticateCaller`, so the governor never answers an
    /// ERC-1271 check for an EVC permit.
    fallback() external {
        _authenticateCaller();

        address targetContract = _targetContract();

        assembly {
            let forwardDataSize := sub(calldatasize(), 20)
            calldatacopy(0, 0, forwardDataSize)

            let result := call(gas(), targetContract, 0, 0, forwardDataSize, 0, 0)
            returndatacopy(0, 0, returndatasize())

            switch result
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }

    /// @notice Returns the selector of this function to identify this contract as a GovernorAccessControlV2 contract
    /// instance
    function isGovernorAccessControlV2() external pure returns (bytes4) {
        return this.isGovernorAccessControlV2.selector;
    }

    /// @notice Authenticates the caller based on their role and the function selector. In case of authentication
    /// through the EVC, it ensures that the caller is the EVC account owner.
    /// @dev Transferring the governance of a vault or an oracle router away from this contract cannot be undone by
    /// the admin, hence it requires the DEFAULT_ADMIN_ROLE instead of the wildcard or the selector role.
    /// @inheritdoc SelectorAccessControl
    function _authenticateCaller() internal view virtual override onlyEVCAccountOwner {
        if (msg.sig == IGovernance.setGovernorAdmin.selector || msg.sig == Governable.transferGovernance.selector) {
            _checkRole(DEFAULT_ADMIN_ROLE);
        } else {
            super._authenticateCaller();
        }
    }

    /// @notice Extracts the target contract address from the calldata.
    /// @dev The EVC is not a valid target. A call forwarded to the EVC could come back to this contract, or reach
    /// another contract, on behalf of an account that the EVC does not authenticate for this contract.
    /// @return targetContract The address of the target contract
    function _targetContract() internal view virtual returns (address targetContract) {
        // the forwarded calldata must carry a full function selector
        if (msg.data.length < 24) revert MsgDataInvalid();

        assembly {
            targetContract := shr(96, calldataload(sub(calldatasize(), 20)))
        }

        if (targetContract == address(evc)) revert TargetContractInvalid();
    }
}
