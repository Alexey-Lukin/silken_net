// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "forge-std/Script.sol";
import "../StateRootAnchor.sol";

/**
 * @title DeployStateRootAnchor
 * @notice Deploys the weekly L1 state anchor alone — no tokens, no Timelock, no Governor.
 * @dev [⚖️ founder 2026-12-03 — 01_03 §4 ⊕ «П4 — адмін якоря», applied with block W4]
 *      DEFAULT_ADMIN_ROLE goes at construction to an address with no known private key
 *      (`BURN_ADMIN`, the conventional 0x…dEaD), and the contract does not change. The admin's
 *      only power was choosing who writes the root (it administers ANCHOR_ROLE; there is no
 *      pause, no upgrade, no interval setter) — burning it leaves zero standing powers.
 *      The key-bearer channel (the oracle key itself) remains under any option:
 *        · emergency stop while the key is ours — the holder renounces ANCHOR_ROLE at once
 *          (OZ `renounceRole`; the contract's last-admin guard protects only DEFAULT_ADMIN_ROLE);
 *        · rotation = seal the old contract (that renounce, if the key is still ours) + deploy a
 *          new one (≈0.6M gas); the full procedure lives in docs/05_04 §10;
 *        · a key lost without a copy cannot seal, and a stolen one forces a race with the thief's
 *          bot — the weakest link the verdict names; against false roots only the address's
 *          declared validity window in the auditor bundle instruction protects (our word).
 *      Verify the oracle by ADDRESS — ANCHOR_ORACLE against the backend signer's address — never
 *      by a key on the deploy machine. Rehearse on Sepolia before mainnet.
 *
 *      `deployAnchor(...)` is param-driven and ENV-free so `test/DeployAnchor.t.sol` pins the
 *      post-deploy role matrix («no live admin»); `run()` only reads ENV + wraps it in broadcast.
 *
 *      Usage:
 *        forge script script/DeployAnchor.s.sol --rpc-url $ETH_RPC_URL                       # dry-run
 *        forge script script/DeployAnchor.s.sol --rpc-url $ETH_RPC_URL --broadcast --verify  # broadcast
 *
 *      Required ENV:
 *        DEPLOYER_PRIVATE_KEY — private key of the deployer account (gets NO role on the anchor)
 *        ANCHOR_ORACLE        — backend oracle address for L1 anchoring (EthereumAnchorWorker)
 */
contract DeployStateRootAnchor is Script {
    /// @notice Address with no known private key — the anchor's DEFAULT_ADMIN_ROLE holder.
    address public constant BURN_ADMIN = 0x000000000000000000000000000000000000dEaD;

    function run() external {
        address anchorOracle = vm.envAddress("ANCHOR_ORACLE");
        require(anchorOracle != address(0), "DeployAnchor: ANCHOR_ORACLE not set");

        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        vm.startBroadcast(deployerKey);
        StateRootAnchor anchor = deployAnchor(anchorOracle);
        vm.stopBroadcast();

        console.log("");
        console.log("StateRootAnchor deployed at:", address(anchor));
        console.log(
            "Verify: DEFAULT_ADMIN_ROLE = 0x...dEaD (nobody else); ANCHOR_ROLE = ANCHOR_ORACLE = backend signer address"
        );
        console.log(
            "Post-deploy: set ETHEREUM_ANCHOR_CONTRACT; record the address and its validity window in docs/05_04 section 10"
        );
    }

    /// @notice Deploy the anchor with a burned admin. ENV-free so the test can pin the roles.
    function deployAnchor(address anchorOracle) public returns (StateRootAnchor anchor) {
        anchor = new StateRootAnchor(BURN_ADMIN, anchorOracle);
    }
}
