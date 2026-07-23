# Firstfruits

> Honour the Lord with thy substance, and give him of the first of all thy fruits.

Charitable giving on Ethereum. Patrons stake ETH, which the vault converts to
[Rocket Pool rETH](https://rocketpool.net/). Principal stays the patron's and
is withdrawable at any time; staking yield is directed to causes of the
patron's choosing, in percentages they choose.

## How it works

rETH does not rebase — balances are constant and the rETH:ETH exchange rate
rises as staking rewards accrue. `FirstFruits` records each patron's rETH and
their ETH-denominated principal. The permissionless `harvest(patron)` skims
exactly the rETH no longer needed to back that principal at the current rate
and distributes it per the patron's designation — up to 32 `(causeId, bps)`
pairs summing to at most 100%.

Whatever the designation doesn't cover goes to the patron's **bank**: yield
held in rETH (so it keeps appreciating) until the patron directs it or takes
it back. (Re)designating applies the new split to the bank exactly once — a
split summing to 100% drains it — and `withdrawBank`/`withdrawBankReth`
reclaim it.

**Causes are permissionless**: anyone may create one with `createCause`. Each
cause has an owner (manages recipient/active status, two-step transferable)
and a recipient. Claiming as rETH is permissionless (funds only ever move to
the recipient); claiming as ETH is up to the cause owner or recipient. The
vault owner's only power is sweeping surplus from direct rETH donations to a
cause.

- `contracts/FirstFruits.sol` — the vault
- `contracts/interfaces/rocketpool/` — minimal Rocket Pool interfaces
  (addresses are resolved through `RocketStorage`, which survives protocol
  upgrades)

## Development

Built with [Foundry](https://getfoundry.sh/); dependencies are managed with
[Soldeer](https://soldeer.xyz/).

```sh
forge soldeer install   # fetch dependencies (first checkout only)
forge build
forge test
```

Deploy (RocketStorage on mainnet is `0x1d8f8f00cfa6758d7bE78336684788Fb0ee0Fa46`):

```sh
ROCKET_STORAGE=0x1d8f8f00cfa6758d7bE78336684788Fb0ee0Fa46 \
forge script script/Deploy.s.sol --rpc-url "$RPC_URL" --broadcast
```
