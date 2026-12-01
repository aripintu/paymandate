// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {PayeeRegistry} from "../src/PayeeRegistry.sol";
import {MandatePay} from "../src/MandatePay.sol";

/// @title Deploy — PayMandate on QDay Aevum testnet (chain 44005)
/// @notice Deploys PayeeRegistry first, then MandatePay wired to the real
///         tUSD8 token and the freshly deployed registry.
///
///         The deployer key is read from the PRIVATE_KEY environment
///         variable. NEVER hardcode a key here, never commit a key, and
///         only ever use a dedicated testnet-only wallet for this deploy.
///
/// Usage (from the project root, with a funded testnet wallet):
///   export PRIVATE_KEY=<dedicated testnet-only key>   # or use --account <keystore>
///   forge script script/Deploy.s.sol:Deploy \
///     --rpc-url aevum_testnet \
///     --broadcast \
///     --legacy
///
/// Legacy transactions: Aevum's own faucet and the official starter kit
/// send legacy (type 0) transactions on this network, so `--legacy` is
/// included above. If a future network upgrade makes EIP-1559 the default,
/// the flag can simply be dropped — the contracts themselves are
/// fee-model agnostic (compiled with evm_version = "shanghai", see
/// foundry.toml; Cancun bytecode would revert on Aevum).
///
/// After a successful run, copy the two logged addresses into:
///   - app/app.js  -> CONFIG.PAYEE_REGISTRY_ADDRESS / MANDATE_PAY_ADDRESS
///   - README.md   -> "Instructions for judges" contract table
/// and record the deployment transaction hashes from the broadcast log
/// (broadcast/Deploy.s.sol/44005/run-latest.json).
contract Deploy is Script {
    /// @notice Real tUSD8 on Aevum testnet (6 decimals), deployed by QDay.
    ///         Confirmed on qday.io/official-links and the QDay wiki.
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        console.log("Deployer:        ", deployer);
        console.log("Chain ID:        ", block.chainid);
        console.log("tUSD8 (token):   ", TUSD8);

        vm.startBroadcast(deployerKey);

        PayeeRegistry registry = new PayeeRegistry();
        MandatePay mandatePay = new MandatePay(TUSD8, address(registry));

        vm.stopBroadcast();

        console.log("PayeeRegistry:   ", address(registry));
        console.log("MandatePay:      ", address(mandatePay));
    }
}
