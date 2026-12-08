// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import {Script} from 'forge-std/Script.sol';
import {TreasuryGuard} from '../contracts/TreasuryGuard.sol';
import {TreasurySetup} from '../contracts/TreasurySetup.sol';

/**
 * @title DeployTreasury
 * @notice Deploys `TreasuryGuard` and `TreasurySetup` at the same address on every chain (spec, P13), through the
 * deterministic CREATE2 deployer at `0x4e59b44847b379578588920cA78FbF26c0B4956C` with fixed salts.
 *
 * A treasury's address is a CREATE2 hash over an initializer that names the setup helper and the guard, so both
 * must sit at the same address with the same code on every chain. CREATE2 through the deployer guarantees that:
 * an address it derives holds either nothing (`Safe.setup` then reverts `GS002`, so nothing can be deployed at
 * the treasury address) or exactly this creation code. A plain CREATE from an EOA does not, because the
 * deployer's nonce can drift and leave other code at the address a treasury names.
 *
 * `GUARD` and `SETUP` pin the creation code: any change to either contract's bytecode (its source, natspec
 * included, or the compiler settings) moves its address, and `deploy` reverts `UnexpectedAddress` until the
 * constants are updated on purpose. Run it with Foundry v1.8.1 and the repo's `foundry.toml` (solc 0.8.20,
 * 200 optimizer runs): Hardhat's artifacts carry a different metadata hash.
 *
 * Idempotent: a contract already at its address is left as it is. Maintainers deploy (`AGENTS.md`):
 * `forge script script/DeployTreasury.s.sol --rpc-url <network> --broadcast`.
 */
contract DeployTreasury is Script {
	/// @notice Arachnid's deterministic deployment proxy, at the same address on every supported chain.
	address public constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
	/// @notice Its runtime code hash, the same on every chain.
	bytes32 public constant CREATE2_DEPLOYER_CODEHASH = 0x2fa86add0aed31f33a762c9d88e807c475bd51d0f52bd0955754b2608f7e4989;

	bytes32 public constant GUARD_SALT = keccak256('paycrest.treasury.guard.v1');
	bytes32 public constant SETUP_SALT = keccak256('paycrest.treasury.setup.v1');

	/// @notice Where `TreasuryGuard` is on every chain.
	address public constant GUARD = 0xa327Df184B6462d0899E130CEa4B54dE69f9ffC2;
	/// @notice Where `TreasurySetup` is on every chain.
	address public constant SETUP = 0x4EF5efB766D7Da22aCD8CF714eAAd55B67274255;

	/// @notice The chain has no deterministic deployer, or other code at its address.
	error NoCreate2Deployer();
	/// @notice The creation code no longer derives the recorded address.
	error UnexpectedAddress(address expected, address derived);
	/// @notice The deployer did not leave code at the derived address.
	error DeployFailed(address derived);

	function run() external returns (address guard, address setup) {
		vm.startBroadcast();
		(guard, setup) = deploy();
		vm.stopBroadcast();
	}

	/// @notice Deploys both contracts where they are not yet deployed, and returns their addresses.
	function deploy() public returns (address guard, address setup) {
		if (CREATE2_DEPLOYER.codehash != CREATE2_DEPLOYER_CODEHASH) revert NoCreate2Deployer();
		guard = _deploy(GUARD_SALT, type(TreasuryGuard).creationCode, GUARD);
		setup = _deploy(SETUP_SALT, type(TreasurySetup).creationCode, SETUP);
	}

	function _deploy(bytes32 salt, bytes memory initCode, address expected) internal returns (address derived) {
		derived = vm.computeCreate2Address(salt, keccak256(initCode), CREATE2_DEPLOYER);
		if (derived != expected) revert UnexpectedAddress(expected, derived);
		if (derived.code.length != 0) return derived;
		// solhint-disable-next-line avoid-low-level-calls
		(bool ok, ) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, initCode));
		if (!ok || derived.code.length == 0) revert DeployFailed(derived);
	}
}
