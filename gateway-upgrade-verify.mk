# Gateway upgrade gate, included from the Makefile. CI: .github/workflows/gateway-upgrade.yml.
#
#   make gw-upgrade        upgrade the previous Gateway (GW_UPGRADE_REF) to this one, with live state, and run
#                          OpenZeppelin's upgrade validator against it
#   make gw-upgrade-fork   upgrade each live Gateway proxy (forked) to this code; RPCs from GW_FORK_RPC_<NETWORK>
#
# GW_UPGRADE_REF is the commit whose contracts/ are "before": by default the merge base with origin/main. Its
# sources are exported to upgrade-ref/ (git-ignored) and built by the `upgrade` Foundry profile next to the current
# ones. The upgrade tests themselves only use functions every Gateway version has before the upgrade, so they keep
# working as the reference moves.

GW_UPGRADE_REF  ?= $(shell git merge-base HEAD origin/main 2>/dev/null)
GW_UPGRADE_DIR  := upgrade-ref
GW_UPGRADE_ENV  := FOUNDRY_PROFILE=upgrade
OZ_UPGRADES_CLI := node node_modules/@openzeppelin/upgrades-core/dist/cli/cli.js

# network:Gateway proxy:a token the Gateway supports there (.openzeppelin/<network>.json, api.paycrest.io/v1/tokens)
GW_FORK_TARGETS := \
	BASE:0x30F6A8457F8E42371E204a9c103f2Bd42341dD0F:0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913 \
	ARBITRUM:0xE8bc3B607CfE68F47000E3d200310D49041148Fc:0xaf88d065e77c8cC2239327C5EDb3A432268e5831 \
	BSC:0x1FA0EE7F9410F6fa49B7AD5Da72Cf01647090028:0x55d398326f99059fF775485246999027B3197955 \
	CELO:0xF418217E3f81092eF44b81C5C8336e6A6fDB0E4b:0x48065fbBE25f71C9282ddf5e1cD6D6A887483D5e \
	ETHEREUM:0x8d2C0D398832b814e3814802FF2dC8b8eF4381e5:0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48 \
	POLYGON:0xfB411Cc6385Af50A562aFCb441864E9d541CDA67:0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359

.PHONY: gw-upgrade-ref gw-upgrade gw-upgrade-fork

gw-upgrade-ref: ## Export the previous Gateway's contracts/ (GW_UPGRADE_REF) to upgrade-ref/
	@test -n "$(GW_UPGRADE_REF)" || { echo "GW_UPGRADE_REF is empty: fetch origin/main or pass GW_UPGRADE_REF=<commit>"; exit 1; }
	rm -rf ./$(GW_UPGRADE_DIR) && mkdir -p ./$(GW_UPGRADE_DIR)
	git archive $(GW_UPGRADE_REF) contracts | tar -x -C ./$(GW_UPGRADE_DIR)
	@echo "upgrade reference: $$(git rev-parse --short $(GW_UPGRADE_REF)) $$(git log -1 --format=%s $(GW_UPGRADE_REF))"
	@# Old build info would hold a second copy of each contract, which the validator refuses.
	rm -rf ./out_upgrade/build-info
	$(GW_UPGRADE_ENV) $(FORGE) build --build-info

# missing-initializer: GatewaySettingManager has no initializer of its own; Gateway.initialize calls its parent's
# (__Ownable2Step_init) directly. Allowed here rather than annotated in the contract, whose line numbers the
# slither triage database keys on.
gw-upgrade: gw-upgrade-ref ## Upgrade the previous Gateway to this one with live state + OZ upgrade validator
	$(OZ_UPGRADES_CLI) validate out_upgrade/build-info --contract contracts/Gateway.sol:Gateway \
		--reference $(GW_UPGRADE_DIR)/contracts/Gateway.sol:Gateway --unsafeAllow missing-initializer
	@slots=$$($(PY) scripts/gateway-new-slots.py) || exit 1; echo "new variable slots: $${slots:-none}"; \
	$(GW_UPGRADE_ENV) GW_NEW_SLOTS="$$slots" $(FORGE) test --match-path 'test/upgrade/GatewayUpgrade.t.sol' -vv

gw-upgrade-fork: gw-upgrade-ref ## Upgrade every live Gateway proxy (forked) to this code
	@slots=$$($(PY) scripts/gateway-new-slots.py) || exit 1; echo "new variable slots: $${slots:-none}"; \
	fail=0; for t in $(GW_FORK_TARGETS); do \
		IFS=':' read -r net proxy tok <<< "$$t"; var="GW_FORK_RPC_$$net"; rpc="$${!var}"; \
		if [ -z "$$rpc" ]; then echo "SKIP $$net: $$var not set"; continue; fi; \
		echo "== $$net $$proxy"; \
		$(GW_UPGRADE_ENV) GW_NEW_SLOTS="$$slots" FORK_RPC_URL="$$rpc" GATEWAY_PROXY="$$proxy" FORK_TOKEN="$$tok" \
			$(FORGE) test --match-path 'test/upgrade/GatewayForkUpgrade.t.sol' -vv || fail=1; \
	done; exit $$fail
