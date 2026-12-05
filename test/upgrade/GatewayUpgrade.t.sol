// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {ProxyAdmin} from '@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol';
import {TransparentUpgradeableProxy} from '@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol';
import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {Gateway as PreviousGateway} from '../../upgrade-ref/contracts/Gateway.sol';
import {MockUSDT} from '../../contracts/mocks/MockUSDC.sol';
import {Gateway} from '../../contracts/Gateway.sol';
import {GatewayUpgradeBase} from './GatewayUpgradeBase.sol';

/**
 * @dev `make gw-upgrade`: deploys the previous Gateway (GW_UPGRADE_REF, exported to upgrade-ref/) behind a
 * TransparentUpgradeableProxy as production does, builds up state on it, upgrades to the current Gateway and checks
 * that nothing moved and that the old orders still settle and refund.
 */
contract GatewayUpgradeTest is GatewayUpgradeBase {
	address aggregator = address(0xA66);
	address treasury = address(0x7EA5);
	address provider = address(0xBEEF);
	address alice = address(0xA11CE);
	address bob = address(0xB0B);

	bytes32 idOpen; // untouched before the upgrade
	bytes32 idPartial; // 40% settled before the upgrade
	bytes32 idRefunded;
	bytes32 idFulfilled;
	bytes32 idRefundAfter; // refunded after the upgrade

	function setUp() public {
		ProxyAdmin admin = new ProxyAdmin();
		proxy = address(
			new TransparentUpgradeableProxy(address(new PreviousGateway()), address(admin), abi.encodeWithSignature('initialize()'))
		);
		token = IERC20(address(new MockUSDT()));
		_call(address(this), abi.encodeWithSignature('updateProtocolAddress(bytes32,address)', bytes32('treasury'), treasury));
		_call(address(this), abi.encodeWithSignature('updateProtocolAddress(bytes32,address)', bytes32('aggregator'), aggregator));
		_call(address(this), abi.encodeWithSignature('settingManagerBool(bytes32,address,uint256)', bytes32('token'), address(token), 1));
		_call(address(this), abi.encodeWithSignature('setTokenFeeSettings(address,uint256,uint256)', address(token), 50_000, 2_000));

		idOpen = _createOrder(alice, 1_000e6, 10e6);
		idPartial = _createOrder(alice, 2_000e6, 20e6);
		idRefunded = _createOrder(bob, 500e6, 0);
		idFulfilled = _createOrder(bob, 700e6, 7e6);
		idRefundAfter = _createOrder(bob, 300e6, 3e6);

		_settle(bytes32(uint256(1)), idPartial, provider, 40_000, 0);
		_call(aggregator, abi.encodeWithSignature('refund(uint256,bytes32)', 1e6, idRefunded));
		_settle(bytes32(uint256(2)), idFulfilled, provider, 100_000, 0);

		// A pending two-step ownership transfer and a pause/unpause, so those slots hold values too.
		_call(address(this), abi.encodeWithSignature('transferOwnership(address)', address(0x0E2)));
		_call(address(this), abi.encodeWithSignature('pause()'));
		_call(address(this), abi.encodeWithSignature('unpause()'));
	}

	function _ids() internal view returns (bytes32[] memory ids) {
		ids = new bytes32[](5);
		(ids[0], ids[1], ids[2], ids[3], ids[4]) = (idOpen, idPartial, idRefunded, idFulfilled, idRefundAfter);
	}

	/// Every view and every top-level slot reads the same after the upgrade; new variables start empty.
	function test_upgradeKeepsStateAndSlots() public {
		_upgradeAndCompare(_ids());
	}

	/// The orders open across the upgrade still settle and refund, and nothing is left in the Gateway.
	function test_ordersOpenAcrossTheUpgradeStillCloseOut() public {
		Gateway g = _upgradeAndCompare(_ids());
		_postUpgradeSetup(g, 10_000);

		vm.prank(aggregator);
		g.refund(0, idRefundAfter);
		assertTrue(g.getOrderInfo(idRefundAfter).isRefunded);

		_settleCurrent(g, bytes32(uint256(3)), idOpen, provider, 100_000, 10_000);
		assertTrue(g.getOrderInfo(idOpen).isFulfilled);

		assertEq(uint256(g.getOrderInfo(idPartial).currentBPS), 60_000, 'partial settlement not carried over');
		_settleCurrent(g, bytes32(uint256(4)), idPartial, provider, 60_000, 0);
		assertTrue(g.getOrderInfo(idPartial).isFulfilled);

		assertEq(token.balanceOf(proxy), 0, 'tokens left in the Gateway');
	}

	/// Order ids keep counting from each sender's nonce, so no id from before the upgrade is reused.
	function test_orderIdsContinueAcrossTheUpgrade() public {
		Gateway g = _upgradeAndCompare(_ids());
		deal(address(token), alice, 100e6);
		vm.startPrank(alice);
		token.approve(proxy, type(uint256).max);
		bytes32 id = g.createOrderWithPayees(address(token), 100e6, 1500, address(0xFEE), 0, alice, 'after', _payees(provider));
		vm.stopPrank();
		assertEq(id, keccak256(abi.encode(alice, uint256(3), block.chainid)), 'alice third order id');
	}
}
