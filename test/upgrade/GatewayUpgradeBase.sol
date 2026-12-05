// SPDX-License-Identifier: MIT
pragma solidity ^0.8.18;

import {Test} from 'forge-std/Test.sol';
import {ProxyAdmin} from '@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol';
import {ITransparentUpgradeableProxy} from '@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol';
import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {Gateway} from '../../contracts/Gateway.sol';

/**
 * @dev Shared steps of the Gateway upgrade tests (gateway-upgrade-verify.mk). The previous Gateway is driven only
 * through low-level calls to functions every version has (or, for settlement, both `settleOut` forms), so the tests
 * keep working whichever commit is the reference. After the upgrade, the current Gateway is used through its ABI.
 */
abstract contract GatewayUpgradeBase is Test {
	bytes32 internal constant ADMIN_SLOT = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;
	bytes32 internal constant IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

	address internal proxy;
	IERC20 internal token;
	address internal binder = address(0xB1D);

	/* ------------------------------------------------------------- previous Gateway, version-independent */

	function _call(address from, bytes memory data) internal returns (bytes memory ret) {
		bool ok;
		vm.prank(from);
		(ok, ret) = proxy.call(data);
		if (!ok) {
			assembly {
				revert(add(ret, 0x20), mload(ret))
			}
		}
	}

	function _view(bytes memory data) internal view returns (bytes memory ret) {
		bool ok;
		(ok, ret) = proxy.staticcall(data);
		require(ok, 'view call failed');
	}

	function _owner() internal view returns (address) {
		return abi.decode(_view(abi.encodeWithSignature('owner()')), (address));
	}

	function _aggregator() internal view returns (address) {
		return abi.decode(_view(abi.encodeWithSignature('getAggregator()')), (address));
	}

	/// True once the Gateway at `proxy` binds payee lists (it has `MAX_PAYEES`).
	function _bindsPayees() internal view returns (bool ok) {
		(ok, ) = proxy.staticcall(abi.encodeWithSignature('MAX_PAYEES()'));
	}

	function _createOrder(address sender, uint256 amount, uint256 senderFee) internal returns (bytes32 id) {
		deal(address(token), sender, amount + senderFee);
		vm.prank(sender);
		token.approve(proxy, type(uint256).max);
		bytes memory ret = _call(
			sender,
			abi.encodeWithSignature(
				'createOrder(address,uint256,uint96,address,uint256,address,string)',
				address(token),
				amount,
				uint96(1500),
				address(0xFEE),
				senderFee,
				sender,
				'upgrade-test'
			)
		);
		id = abi.decode(ret, (bytes32));
	}

	/// Settles `pct` of an order to `provider` on whichever Gateway is deployed, binding `[provider]` first when
	/// the Gateway requires a list and the order has none.
	function _settle(bytes32 splitId, bytes32 id, address provider, uint64 pct, uint64 rebate) internal {
		address aggregator = _aggregator();
		if (!_bindsPayees()) {
			_call(
				aggregator,
				abi.encodeWithSignature('settleOut(bytes32,bytes32,address,uint64,uint64)', splitId, id, provider, pct, rebate)
			);
			return;
		}
		address owner = _owner();
		if (abi.decode(_view(abi.encodeWithSignature('getPayeeBinder()')), (address)) != binder) {
			_call(owner, abi.encodeWithSignature('setPayeeBinder(address)', binder));
		}
		if (uint256(abi.decode(_view(abi.encodeWithSignature('getMaxRebatePercent()')), (uint64))) < rebate) {
			_call(owner, abi.encodeWithSignature('setMaxRebatePercent(uint64)', rebate));
		}
		address[] memory payees = _payees(provider);
		if (abi.decode(_view(abi.encodeWithSignature('getOrderPayeesHash(bytes32)', id)), (bytes32)) == bytes32(0)) {
			_call(binder, abi.encodeWithSignature('setPayees(bytes32,address[])', id, payees));
		}
		_call(
			aggregator,
			abi.encodeWithSignature(
				'settleOut(bytes32,bytes32,address,uint64,uint64,address[])',
				splitId,
				id,
				provider,
				pct,
				rebate,
				payees
			)
		);
	}

	function _payees(address provider) internal pure returns (address[] memory payees) {
		payees = new address[](1);
		payees[0] = provider;
	}

	/// What the previous Gateway reports about everything the upgrade must keep, as raw return data.
	function _views(bytes32[] memory ids) internal view returns (bytes[] memory out) {
		out = new bytes[](ids.length + 6);
		out[0] = _view(abi.encodeWithSignature('owner()'));
		out[1] = _view(abi.encodeWithSignature('pendingOwner()'));
		out[2] = _view(abi.encodeWithSignature('getAggregator()'));
		out[3] = _view(abi.encodeWithSignature('paused()'));
		out[4] = _view(abi.encodeWithSignature('isTokenSupported(address)', address(token)));
		out[5] = _view(abi.encodeWithSignature('getTokenFeeSettings(address)', address(token)));
		for (uint256 i; i < ids.length; ++i) out[6 + i] = _view(abi.encodeWithSignature('getOrderInfo(bytes32)', ids[i]));
	}

	/* ------------------------------------------------------------- the upgrade */

	/// Slots of the variables this Gateway adds (scripts/gateway-new-slots.py). Each must be empty before the
	/// upgrade, or a new variable would start out holding a value left by an older layout.
	function _assertNewSlotsEmpty() internal {
		string memory raw = vm.envOr('GW_NEW_SLOTS', string(''));
		if (bytes(raw).length == 0) return;
		uint256[] memory slots = vm.envUint('GW_NEW_SLOTS', ',');
		for (uint256 i; i < slots.length; ++i) {
			assertEq(vm.load(proxy, bytes32(slots[i])), bytes32(0), string.concat('new variable slot not empty: ', vm.toString(slots[i])));
		}
		emit log_named_uint('new variable slots checked empty', slots.length);
	}

	/// Upgrades `proxy` to the current Gateway as its ProxyAdmin's owner, and checks every view and every top-level
	/// slot (0-319, all gaps included) reads the same through the new implementation.
	function _upgradeAndCompare(bytes32[] memory ids) internal returns (Gateway g) {
		_assertNewSlotsEmpty();
		bytes[] memory before = _views(ids);
		bytes32[320] memory top;
		for (uint256 i; i < 320; ++i) top[i] = vm.load(proxy, bytes32(i));
		uint256 escrow = token.balanceOf(proxy);

		ProxyAdmin admin = ProxyAdmin(address(uint160(uint256(vm.load(proxy, ADMIN_SLOT)))));
		Gateway impl = new Gateway();
		vm.prank(admin.owner());
		admin.upgrade(ITransparentUpgradeableProxy(proxy), address(impl));
		assertEq(address(uint160(uint256(vm.load(proxy, IMPLEMENTATION_SLOT)))), address(impl), 'not upgraded');
		g = Gateway(proxy);

		bytes[] memory afterUpgrade = _views(ids);
		string[6] memory names = ['owner', 'pendingOwner', 'aggregator', 'paused', 'isTokenSupported', 'tokenFeeSettings'];
		for (uint256 i; i < before.length; ++i) {
			assertEq(afterUpgrade[i], before[i], i < 6 ? names[i] : string.concat('order ', vm.toString(i - 6)));
		}
		for (uint256 i; i < 320; ++i) {
			assertEq(vm.load(proxy, bytes32(i)), top[i], string.concat('slot changed: ', vm.toString(i)));
		}
		assertEq(token.balanceOf(proxy), escrow, 'escrow moved');
		vm.expectRevert('Initializable: contract is already initialized');
		g.initialize();
	}

	/* ------------------------------------------------------------- the current Gateway, after the upgrade */

	/// The upgrade checklist (docs/gateway-spec.md): rebate cap and payee binder.
	function _postUpgradeSetup(Gateway g, uint64 maxRebate) internal {
		vm.startPrank(g.owner());
		g.setMaxRebatePercent(maxRebate);
		g.setPayeeBinder(binder);
		vm.stopPrank();
	}

	function _settleCurrent(Gateway g, bytes32 splitId, bytes32 id, address provider, uint64 pct, uint64 rebate) internal {
		address[] memory payees = _payees(provider);
		if (g.getOrderPayeesHash(id) == bytes32(0)) {
			vm.prank(binder);
			g.setPayees(id, payees);
		}
		vm.prank(g.getAggregator());
		g.settleOut(splitId, id, provider, pct, rebate, payees);
	}
}
