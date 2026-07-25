# Firstfruits is a charitable giving vault on Rocket Pool.
#
# Configuration is loaded from `.env.maintainer` and can be overridden by
# `.env` or environment variables.
#
# Usage:
#   make build       # Build the contracts.
#   make test        # Run the contract test suite.
#   make deploy-dry  # Simulate the deployment without broadcasting.
#   make deploy      # Deploy Firstfruits via CreateX.
#   make help        # Show all commands.

# Load configuration from `.env.maintainer` if it exists.
-include .env.maintainer

# Load configuration from `.env` if it exists.
-include .env

# `-include .env` loads the vars into make's scope but does NOT export them
# to recipe shells. The `${VAR:?msg}` checks and the `vm.env*` reads inside
# the forge script run in the shell, so the values must be exported for them
# to see.
export ROCKET_STORAGE
export CREATEX
export SALT
export EXPECTED_ADDRESS
export OWNER
export DEPLOYER_PRIVATE_KEY
export RPC_URL
export ETHERSCAN_API_KEY
export MAINNET_RPC_URL
export MAINNET_FORK_BLOCK

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------

.PHONY: build
build:
	@echo "Building contracts ..."
	cd contracts && forge build

.PHONY: test
test:
	@echo "Running contract tests ..."
	cd contracts && forge test --no-match-contract FirstfruitsForkTest

.PHONY: test-fork
test-fork:
	@: $${MAINNET_RPC_URL:?must be set in .env}
	@echo "Running mainnet fork tests ..."
	cd contracts && forge test --match-contract FirstfruitsForkTest -vv

.PHONY: coverage
coverage:
	@echo "Measuring test coverage ..."
	cd contracts && forge coverage --no-match-coverage "(script|test)" \
		--no-match-contract "FirstfruitsForkTest|FirstfruitsInvariant|FirstfruitsSlashing" \
		--report summary

.PHONY: clean
clean:
	@echo "Cleaning build artifacts ..."
	cd contracts && forge clean

# ---------------------------------------------------------------------------
# Deployment
# ---------------------------------------------------------------------------

# Fail fast with a pointer to the right file when deployment configuration
# is missing. `SALT` / `EXPECTED_ADDRESS` come from grinding CreateX salts
# (e.g. with createXcrunch) so Firstfruits lands at a known address; see
# `.env.example`.
.PHONY: check-deploy-config
check-deploy-config:
	@: $${RPC_URL:?must be set in .env}
	@: $${DEPLOYER_PRIVATE_KEY:?must be set in .env}
	@: $${SALT:?must be set in .env (grind one with createXcrunch)}
	@: $${EXPECTED_ADDRESS:?must be set in .env (the address the salt grinds to)}
	@: $${OWNER:?must be set in .env}
	@: $${CREATEX:?must be set in .env.maintainer}
	@: $${ROCKET_STORAGE:?must be set in .env.maintainer}

.PHONY: deploy-dry
deploy-dry: check-deploy-config
	@echo "Simulating Firstfruits deployment ..."
	@echo "  RPC:              $(RPC_URL)"
	@echo "  Expected address: $(EXPECTED_ADDRESS)"
	cd contracts && forge script script/Deploy.s.sol --rpc-url $(RPC_URL)

.PHONY: deploy
deploy: check-deploy-config
	@: $${ETHERSCAN_API_KEY:?must be set in .env (deploys also verify)}
	@echo "Deploying Firstfruits ..."
	@echo "  RPC:              $(RPC_URL)"
	@echo "  Expected address: $(EXPECTED_ADDRESS)"
	cd contracts && forge script script/Deploy.s.sol \
		--rpc-url $(RPC_URL) \
		--broadcast --slow \
		--verify \
		--etherscan-api-key $(ETHERSCAN_API_KEY)

# Contracts deployed through the CreateX factory surface as internal CREATE
# traces, which explorers and forge's post-broadcast verification sometimes
# miss. This standalone goal re-verifies the deployed vault directly, with
# the constructor arguments recomputed from configuration.
.PHONY: verify
verify:
	@: $${RPC_URL:?must be set in .env}
	@: $${ETHERSCAN_API_KEY:?must be set in .env}
	@: $${EXPECTED_ADDRESS:?must be set in .env}
	@: $${OWNER:?must be set in .env}
	@: $${ROCKET_STORAGE:?must be set in .env.maintainer}
	@echo "Verifying Firstfruits at $(EXPECTED_ADDRESS) ..."
	cd contracts && forge verify-contract \
		--rpc-url $(RPC_URL) \
		--etherscan-api-key $(ETHERSCAN_API_KEY) \
		--constructor-args $$(cast abi-encode "constructor(address,address)" \
			$(ROCKET_STORAGE) $(OWNER)) \
		--watch \
		$(EXPECTED_ADDRESS) \
		src/Firstfruits.sol:Firstfruits

.PHONY: help
help:
	@echo "Firstfruits"
	@echo ""
	@echo "  build        Build the contracts."
	@echo "  test         Run the unit test suite."
	@echo "  test-fork    Run the mainnet fork tests (needs MAINNET_RPC_URL)."
	@echo "  coverage     Measure test coverage of the contracts."
	@echo "  clean        Clean build artifacts."
	@echo ""
	@echo "  deploy-dry   Simulate the deployment without broadcasting."
	@echo "  deploy       Deploy Firstfruits via CreateX, then verify it."
	@echo "  verify       Re-verify an already-deployed Firstfruits."
	@echo "  help         Show this help message."
	@echo ""
	@echo "Deployment workflow:"
	@echo "  # Set in .env (copy .env.example and fill in):"
	@echo "  #   RPC_URL, DEPLOYER_PRIVATE_KEY, SALT, EXPECTED_ADDRESS,"
	@echo "  #   OWNER, ETHERSCAN_API_KEY"
	@echo "  # Project-pinned defaults in .env.maintainer (committed):"
	@echo "  #   ROCKET_STORAGE, CREATEX"
	@echo "  make deploy-dry  # Simulate; verifies the CreateX address matches."
	@echo "  make deploy      # Broadcast the deployment and verify the source."
	@echo "  make verify      # Re-verify if explorer verification lagged."
	@echo ""

.DEFAULT_GOAL := help
