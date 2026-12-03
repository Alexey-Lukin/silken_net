// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "forge-std/Test.sol";
import "../script/DeployAnchor.s.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

/**
 * @title DeployAnchorWiringTest
 * @notice [⚖️ 01_03 §4 «П4 — адмін якоря», applied with W4] Pins «no live admin» on the weekly L1
 *         anchor: DEFAULT_ADMIN_ROLE sits only with an address that has no known key, so nobody
 *         can hand ANCHOR_ROLE to anyone; the emergency stop still exists without an admin — the
 *         oracle key holder renounces ANCHOR_ROLE itself (the basis of the verdict, pinned as
 *         BEHAVIOUR, not as a declaration).
 */
contract DeployAnchorWiringTest is Test {
    DeployStateRootAnchor internal deploy;
    StateRootAnchor internal anchor;

    address internal anchorOracle = makeAddr("anchorOracle");

    function setUp() public {
        deploy = new DeployStateRootAnchor();
        anchor = deploy.deployAnchor(anchorOracle);
    }

    function test_anchor_adminIsBurnAddressOnly() public view {
        bytes32 adminRole = anchor.DEFAULT_ADMIN_ROLE();
        assertTrue(anchor.hasRole(adminRole, deploy.BURN_ADMIN()), "admin must be the keyless burn address");
        assertFalse(anchor.hasRole(adminRole, address(deploy)), "the deploy script must hold no admin role");
        assertFalse(anchor.hasRole(adminRole, address(this)), "the caller must hold no admin role");
        assertFalse(anchor.hasRole(adminRole, anchorOracle), "the oracle must not be admin");
        assertTrue(anchor.hasRole(anchor.ANCHOR_ROLE(), anchorOracle), "ANCHOR_ROLE = oracle");
    }

    function testRevert_nobodyCanGrantAnchorRole() public {
        // Read the role constants BEFORE the cheatcodes — an external call in the args would
        // otherwise consume the prank/expectRevert (foundry gotcha).
        bytes32 anchorRole = anchor.ANCHOR_ROLE();
        bytes32 adminRole = anchor.DEFAULT_ADMIN_ROLE();
        address stranger = makeAddr("stranger");
        vm.prank(anchorOracle);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, anchorOracle, adminRole)
        );
        anchor.grantRole(anchorRole, stranger);
    }

    function test_oracleCanRenounceAnchorRoleWithoutAdmin() public {
        bytes32 anchorRole = anchor.ANCHOR_ROLE();
        vm.prank(anchorOracle);
        anchor.renounceRole(anchorRole, anchorOracle);
        assertFalse(anchor.hasRole(anchorRole, anchorOracle), "the key holder sealed the anchor itself");
    }
}
