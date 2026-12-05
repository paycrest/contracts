// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {IERC20Metadata} from '@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol';
import {Gateway} from '../../contracts/Gateway.sol';
import {GatewayUpgradeBase} from './GatewayUpgradeBase.sol';

/**
 * @dev `make gw-upgrade-fork`: upgrades a live Gateway proxy, on a fork, to the current Gateway with its real
 * ProxyAdmin owner. FORK_RPC_URL, GATEWAY_PROXY and FORK_TOKEN (a token the Gateway supports there) come from
 * gateway-upgrade-verify.mk; without FORK_RPC_URL the test is skipped.
 */
contract GatewayForkUpgradeTest is GatewayUpgradeBase {
	address provider = address(0xBEEF);
	address sender = address(0x5E4D);

	function test_liveProxyUpgrades() public {
		string memory rpc = vm.envOr('FORK_RPC_URL', string(''));
		vm.skip(bytes(rpc).length == 0);
		vm.createSelectFork(rpc);
		proxy = vm.envAddress('GATEWAY_PROXY');
		token = IERC20(vm.envAddress('FORK_TOKEN'));
		assertTrue(abi.decode(_view(abi.encodeWithSignature('isTokenSupported(address)', address(token))), (bool)), 'FORK_TOKEN not supported');

		uint256 unit = 10 ** IERC20Metadata(address(token)).decimals();
		uint256 escrowBefore = token.balanceOf(proxy);
		bytes32[] memory ids = new bytes32[](2);
		ids[0] = _createOrder(sender, 100 * unit, unit); // half settled before the upgrade, rest after
		ids[1] = _createOrder(sender, 50 * unit, 0); // refunded after the upgrade
		_settle(bytes32(uint256(1)), ids[0], provider, 50_000, 0);

		Gateway g = _upgradeAndCompare(ids);
		if (g.getPayeeBinder() != binder) _postUpgradeSetup(g, g.getMaxRebatePercent());

		_settleCurrent(g, bytes32(uint256(2)), ids[0], provider, 50_000, 0);
		assertTrue(g.getOrderInfo(ids[0]).isFulfilled);
		vm.prank(g.getAggregator());
		g.refund(0, ids[1]);
		assertTrue(g.getOrderInfo(ids[1]).isRefunded);

		// Our two orders have fully left; every other order's escrow is where it was.
		assertEq(token.balanceOf(proxy), escrowBefore, 'live escrow changed');
	}
}
