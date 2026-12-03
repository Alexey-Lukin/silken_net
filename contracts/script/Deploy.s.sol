// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "forge-std/Script.sol";
import "../SilkenCarbonCoin.sol";
import "../SilkenTimelock.sol";

/**
 * @title DeploySilkenNet
 * @notice Foundry deployment script for the Polygon money-path contracts.
 * @dev Deploys in dependency order:
 *      1. SilkenTimelock — 48h delay (deployed FIRST so it can be the token's DEFAULT_ADMIN at
 *         genesis; deployer is a TEMP timelock admin)
 *      2. SilkenCarbonCoin (SCC) — utility token (admin=Timelock, pauser=Safe)
 *      3. Post-deploy: wire Timelock roles, then hand timelock admin → Safe + renounce deployer
 *
 *      [W4, 2026-12-03 — 01_03 §4 ⊕ «П4 — W4»] The DAO is gone: SilkenGovernor, ProtocolParameters
 *      and SilkenForestCoin (the voting token) were cut with block W4; the Timelock lives on until
 *      W1 as the SCC admin and leaves with it. The weekly L1 anchor (StateRootAnchor) has its OWN
 *      script — script/DeployAnchor.s.sol — with an admin that has no known key (⚖️ «П4 — адмін
 *      якоря»): it is no longer deployed here, and nothing here holds a role over it.
 *
 *      The deploy + role wiring lives in `deployAll(...)` — param-driven and ENV-free —
 *      so `test/Deploy.t.sol` can assert the exact post-deploy role matrix without ENV
 *      or broadcast. `run()` only reads ENV + wraps it in vm.broadcast.
 *
 *      Usage:
 *        forge script script/Deploy.s.sol --rpc-url $RPC_URL                       # dry-run
 *        forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify  # broadcast
 *        FOUNDRY_PROFILE=production forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast
 *
 *      Required ENV:
 *        DEPLOYER_PRIVATE_KEY — private key of the deployer account (ends with NO power)
 *        ADMIN_ADDRESS        — Gnosis Safe multisig (SEC.1): token PAUSER + timelock admin
 *        MINTER_ORACLE        — backend oracle for minting (BlockchainMintingService)
 *        SLASHER_ORACLE       — holder of SLASHER_ROLE (until W1; no backend signer since block W2)
 *        DAO_TREASURY_ADDRESS — DAO treasury (Dynamic-Tax recipient; the INS.2 reserve role left with the W3 cut);
 *                               holds no on-chain role, custody-gated like ADMIN_ADDRESS
 *
 * [SEC.1] Role split: the token's DEFAULT_ADMIN_ROLE = the 48h Timelock, so granting any role
 *         (incl. MINTER_ROLE) carries a 48h public delay (closes instant-mint even for the
 *         multisig). PAUSER_ROLE = the Safe (instant emergency pause). The Safe is also the
 *         Timelock PROPOSER (it can schedule role grants, but only with the 48h delay).
 *         Production: ADMIN_ADDRESS = Gnosis Safe (3/5 or 2/3) + REQUIRE_SAFE_ADMIN=true.
 * [ARCH.112] EXECUTOR_ROLE is deliberately OPEN — `executors = [address(0)]`, so once the 48h
 *         delay matures ANY address may execute. This is a standing authority held by the whole
 *         world, and it is the SAFER side of the trade: a named executor set makes a matured
 *         operation hostage to one keyholder's liveness or censorship, which is the very failure
 *         the timelock exists to prevent. The counterweight is that execution is then NOT
 *         discretionary — the only defence inside the window is CANCELLER (the Safe,
 *         [CONTRACT.1]), which is why that role is load-bearing rather than a convenience.
 *         Pinned both ways by `test_timelock_executorIsOpenToAnyone` (Deploy.t.sol): the role
 *         declaration AND a role-less stranger actually executing.
 */
contract DeploySilkenNet is Script {
    /// @notice All deployed contract handles — returned by `deployAll` for the wiring test.
    struct Deployed {
        SilkenTimelock timelock;
        SilkenCarbonCoin scc;
    }

    function run() external {
        address safe = _envAddr("ADMIN_ADDRESS"); // [SEC.1] Gnosis Safe multisig
        _requireSafeOrWarn(safe, "ADMIN_ADDRESS");
        // [SEC.1] DAO treasury custody: no on-chain role, but it receives the Dynamic-Tax SCC,
        // and an EOA-held treasury would make that pool a single key — so the mainnet gate
        // checks its custody too. (The INS.2 reserve it also backed left with the W3 cut,
        // 2026-12-02; the check stands on the Dynamic Tax alone.)
        _requireSafeOrWarn(_envAddr("DAO_TREASURY_ADDRESS"), "DAO_TREASURY_ADDRESS");
        // [E.2] mint/burn key-split: the token constructor takes two oracle params but never
        // asserts they differ, and the backend guard (Web3NetworkGuard) only catches identical
        // keys at Sidekiq boot — AFTER the irreversible on-chain grant (48h Timelock to unwind).
        address minter = _envAddr("MINTER_ORACLE");
        address slasher = _envAddr("SLASHER_ORACLE");
        _requireDistinctOracles(minter, slasher);

        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        vm.startBroadcast(deployerKey);
        deployAll(safe, deployer, minter, slasher);
        vm.stopBroadcast();

        console.log("");
        console.log(
            "[SEC.1] Verify: SCC DEFAULT_ADMIN=Timelock; PAUSER_ROLE=Safe; Safe=Timelock admin+PROPOSER+CANCELLER; deployer renounced"
        );
        console.log(
            "Post-deploy: set CARBON_COIN_CONTRACT_ADDRESS; verify on Polygonscan. The L1 anchor: script/DeployAnchor.s.sol"
        );
    }

    /// @notice Deploy + wire the contracts in dependency order. ENV-free + param-driven so
    ///         `test/Deploy.t.sol` can assert the exact post-deploy role matrix. The caller
    ///         (run() under broadcast, or the test) is the temporary Timelock admin
    ///         (`deployer`) and ends with NO roles after `_wireTimelock`.
    /// @return d Handles of every deployed contract.
    function deployAll(address safe, address deployer, address minter, address slasher)
        public
        returns (Deployed memory d)
    {
        // 1. Timelock first (deployer = TEMP admin, handed to the Safe in _wireTimelock).
        d.timelock = _deployTimelock(deployer);

        // 2. Token: admin = Timelock (grantRole, incl. MINTER, is 48h-delayed); pauser = Safe.
        d.scc = new SilkenCarbonCoin(address(d.timelock), safe, minter, slasher);
        console.log("SCC deployed at:", address(d.scc));

        // 3. Wire Timelock roles, then hand admin → Safe + renounce deployer.
        _wireTimelock(d.timelock, safe, deployer);
    }

    /// @dev Read a required, non-zero address from ENV (reverts if unset/zero).
    function _envAddr(string memory name) internal view returns (address a) {
        a = vm.envAddress(name);
        require(a != address(0), string.concat("Deploy: ", name, " not set"));
    }

    /// @dev [SEC.1] Hard-fail when `addr` (ENV `name`) has no code under REQUIRE_SAFE_ADMIN=true;
    ///      else warn (testnet EOA OK). One flag gates every custody-critical address:
    ///      ADMIN_ADDRESS + DAO_TREASURY_ADDRESS.
    function _requireSafeOrWarn(address addr, string memory name) internal view {
        if (vm.envOr("REQUIRE_SAFE_ADMIN", false)) {
            require(
                addr.code.length > 0,
                string.concat(
                    "SEC.1: ", name, " must be a Gnosis Safe contract (unset REQUIRE_SAFE_ADMIN for testnet EOA)"
                )
            );
        } else if (addr.code.length == 0) {
            console.log(
                string.concat(
                    "[SEC.1] WARNING: ",
                    name,
                    " is an EOA, not a Gnosis Safe. OK for testnet; mainnet needs a Safe + REQUIRE_SAFE_ADMIN=true."
                )
            );
        }
    }

    /// @dev [E.2] Hard-fail on a collapsed mint/burn key-split under REQUIRE_SAFE_ADMIN=true;
    ///      else warn (single-key testnet OK — the backend guard also allows it outside prod).
    function _requireDistinctOracles(address minter, address slasher) internal view {
        if (vm.envOr("REQUIRE_SAFE_ADMIN", false)) {
            require(minter != slasher, "E.2: MINTER_ORACLE must differ from SLASHER_ORACLE (mint/burn key-split)");
        } else if (minter == slasher) {
            console.log(
                "[E.2] WARNING: MINTER_ORACLE == SLASHER_ORACLE - the mint/burn key-split is collapsed. OK for testnet; mainnet needs distinct oracles."
            );
        }
    }

    /// @dev [ARCH.112] Open executor — `address(0)` means anyone may execute after the delay.
    ///      Deliberate; rationale + counterweight in the contract-level `[ARCH.112]` block above,
    ///      pin in `Deploy.t.sol#test_timelock_executorIsOpenToAnyone`. `deployer` is a temporary admin.
    function _deployTimelock(address deployer) internal returns (SilkenTimelock timelock) {
        address[] memory proposers = new address[](0);
        address[] memory executors = new address[](1);
        executors[0] = address(0);
        timelock = new SilkenTimelock(proposers, executors, deployer);
        console.log("SilkenTimelock deployed at:", address(timelock));
    }

    /// @dev [SEC.1] Safe = PROPOSER (can schedule token grantRole(MINTER) with the 48h delay)
    ///      + CANCELLER (guardian) + timelock admin. Deployer renounces the timelock admin → ends
    ///      with no power.
    /// @dev [CONTRACT.1] Safe holds CANCELLER_ROLE so the 48h timelock window is an ACTIONABLE
    ///      veto: a guardian can cancel a queued (malicious OR compromised) operation in one tx.
    ///      Safe is already Timelock admin, so this grants no new ultimate power (it could
    ///      self-grant CANCELLER anyway) — it just makes the guardian path a documented 1-tx
    ///      action instead of an undocumented 2-tx one.
    function _wireTimelock(SilkenTimelock timelock, address safe, address deployer) internal {
        timelock.grantRole(timelock.PROPOSER_ROLE(), safe);
        timelock.grantRole(timelock.CANCELLER_ROLE(), safe);
        timelock.grantRole(timelock.DEFAULT_ADMIN_ROLE(), safe);
        timelock.renounceRole(timelock.DEFAULT_ADMIN_ROLE(), deployer);
        console.log("Timelock wired: Safe PROPOSER+CANCELLER(guardian)+admin; deployer renounced");
    }
}
