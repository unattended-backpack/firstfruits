// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

import { Firstfruits } from "../src/Firstfruits.sol";
import { MockRocketDepositPool, MockRocketStorage, MockRETH } from
  "./mocks/MockRocketPool.sol";
import { Test } from "forge-std/Test.sol";

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title FirstfruitsInvariantBase
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  The shared foundation of the Firstfruits invariant campaigns: it deploys
  the mocks, the vault, a cast of four patrons and three causes, and the
  handler, then declares the laws that must hold in every reachable state
  regardless of rate direction: exact solvency, per-patron and per-cause sum
  consistency, and principal-total consistency.

  @custom:date July 24th, 2026.
*/
abstract contract FirstfruitsInvariantBase is
  Test {

  /// The mock Rocket Pool eternal storage.
  MockRocketStorage internal rocketStorage;

  /// The mock rETH token.
  MockRETH internal reth;

  /// The mock Rocket Pool deposit pool.
  MockRocketDepositPool internal pool;

  /// The vault under test.
  Firstfruits internal ff;

  /// The choreographer the fuzzer drives.
  FirstfruitsHandler internal handler;

  /// The vault owner, holding only the surplus-sweeping power.
  address internal vaultOwner = makeAddr("vaultOwner");

  /// The fixed cast of patrons.
  address[] internal patronList;

  /// The fixed cast of cause IDs.
  uint256[] internal causeList;

  /**
    Whether this campaign's handler may lower the exchange rate.

    @return _ Whether rate drops are permitted.
  */
  function _allowDrops () internal pure virtual returns (bool);

  /// Deploy the mocks, the vault, the cast, and the handler.
  function setUp () public {
    rocketStorage = new MockRocketStorage();
    reth = new MockRETH();
    pool = new MockRocketDepositPool(reth);
    pool.setDepositFee(5e14);
    rocketStorage.setAddress(
      keccak256("contract.addressrocketTokenRETH"), address(reth)
    );
    rocketStorage.setAddress(
      keccak256("contract.addressrocketDepositPool"), address(pool)
    );
    ff = new Firstfruits(address(rocketStorage), vaultOwner);
    patronList.push(makeAddr("patronA"));
    patronList.push(makeAddr("patronB"));
    patronList.push(makeAddr("patronC"));
    patronList.push(makeAddr("patronD"));
    causeList.push(ff.createCause(makeAddr("ownerA"), makeAddr("orgA"), "A"));
    causeList.push(ff.createCause(makeAddr("ownerB"), makeAddr("orgB"), "B"));
    causeList.push(ff.createCause(makeAddr("ownerC"), makeAddr("orgC"), "C"));
    handler = new FirstfruitsHandler(
      ff, reth, pool, vaultOwner, patronList, causeList, _allowDrops()
    );
    targetContract(address(handler));
  }

  /// The vault holds exactly the rETH it owes, to the wei, at all times.
  function invariant_solvency () public view {
    assertEq(
      reth.balanceOf(address(ff)),
      ff.totalPatronReth() + ff.totalBankedReth() + ff.totalClaimableReth(),
      "vault rETH diverged from what it owes"
    );
  }

  /// Per-patron balances and banks always sum to the tracked totals.
  function invariant_patronSums () public view {
    uint256 _rethSum;
    uint256 _principalSum;
    uint256 _bankSum;
    for (uint256 i = 0; i < patronList.length; ++i) {
      (uint256 _rethBalance, uint256 _principalEther, uint256 _bankedReth) =
      ff.patrons(
        patronList[i]
      );
      _rethSum += _rethBalance;
      _principalSum += _principalEther;
      _bankSum += _bankedReth;
    }
    assertEq(_rethSum, ff.totalPatronReth(), "patron rETH sum diverged");
    assertEq(_principalSum, ff.totalPrincipalEther(), "principal sum diverged");
    assertEq(_bankSum, ff.totalBankedReth(), "bank sum diverged");
  }

  /// Per-cause claimable balances always sum to the tracked total.
  function invariant_causeSums () public view {
    uint256 _claimableSum;
    for (uint256 i = 0; i < causeList.length; ++i) {
      (, , , , , uint256 _claimable, ) = ff.causes(causeList[i]);
      _claimableSum += _claimable;
    }
    assertEq(
      _claimableSum, ff.totalClaimableReth(), "cause claimable sum diverged"
    );
  }
}

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title FirstfruitsHandler
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  The choreographer for the Firstfruits invariant campaigns. Every action
  translates fuzzer entropy into a bounded, valid-by-construction vault
  interaction over a fixed cast of patrons and causes, so no call ever
  reverts and the campaign runs with `fail_on_revert` enabled. Actions that
  must not move principal assert so in place, and ghost counters record the
  facts the invariants need, such as how many dust-shedding partial
  withdrawals each patron has made.

  @custom:date July 24th, 2026.
*/
contract FirstfruitsHandler is
  Test {

  /// The vault under test.
  Firstfruits internal ff;

  /// The mock rETH token.
  MockRETH internal reth;

  /// The mock Rocket Pool deposit pool.
  MockRocketDepositPool internal pool;

  /// The vault owner, holding only the surplus-sweeping power.
  address internal vaultOwner;

  /// The fixed cast of patrons.
  address[] internal patronList;

  /// The fixed cast of cause IDs.
  uint256[] internal causeList;

  /// Whether the exchange rate is permitted to fall.
  bool internal allowDrops;

  /**
    A count of each patron's partial withdrawals. Each one may shed up to two
    wei of backing to upward-rounded burns, so the strict backing invariant
    scales its dust allowance by this counter.

    @custom:param _patron The patron to count for.
    @custom:return _ The number of partial withdrawals made.
  */
  mapping (
    address _patron => uint256 _count
  ) public ghostPartialWithdrawals;

  /**
    Construct the handler.

    @param _ff The vault under test.
    @param _reth The mock rETH token.
    @param _pool The mock deposit pool.
    @param _vaultOwner The vault owner.
    @param _patronList The fixed cast of patrons.
    @param _causeList The fixed cast of cause IDs.
    @param _allowDrops Whether the exchange rate is permitted to fall.
  */
  constructor (
    Firstfruits _ff,
    MockRETH _reth,
    MockRocketDepositPool _pool,
    address _vaultOwner,
    address[] memory _patronList,
    uint256[] memory _causeList,
    bool _allowDrops
  ) {
    ff = _ff;
    reth = _reth;
    pool = _pool;
    vaultOwner = _vaultOwner;
    for (uint256 i = 0; i < _patronList.length; ++i) {
      patronList.push(_patronList[i]);
    }
    for (uint256 i = 0; i < _causeList.length; ++i) {
      causeList.push(_causeList[i]);
    }
    allowDrops = _allowDrops;
    vm.deal(address(reth), 1_000_000 ether);
  }

  /**
    Pick a patron from the cast.

    @param _seed The fuzzer-supplied selection seed.

    @return _ The chosen patron.
  */
  function _pickPatron (
    uint256 _seed
  ) internal view returns (address) {
    return patronList[_seed % patronList.length];
  }

  /**
    Pick a cause from the cast.

    @param _seed The fuzzer-supplied selection seed.

    @return _ The chosen cause ID.
  */
  function _pickCause (
    uint256 _seed
  ) internal view returns (uint256) {
    return causeList[_seed % causeList.length];
  }

  /**
    Stake Ether for a patron through the deposit pool.

    @param _actorSeed The patron selection seed.
    @param _amount The amount of Ether to stake.
  */
  function deposit (
    uint256 _actorSeed,
    uint256 _amount
  ) external {
    address _actor = _pickPatron(_actorSeed);
    _amount = bound(_amount, 0.01 ether, 100 ether);
    vm.deal(_actor, _amount);
    vm.prank(_actor);
    ff.deposit{ value: _amount }();
  }

  /**
    Stake rETH for a patron directly.

    @param _actorSeed The patron selection seed.
    @param _amount The amount of rETH to stake.
  */
  function depositReth (
    uint256 _actorSeed,
    uint256 _amount
  ) external {
    address _actor = _pickPatron(_actorSeed);
    _amount = bound(_amount, 0.01 ether, 100 ether);
    reth.mint(_actor, _amount);
    vm.startPrank(_actor);
    reth.approve(address(ff), _amount);
    ff.depositReth(_amount);
    vm.stopPrank();
  }

  /**
    Replace a patron's designation with a random valid one: zero to all of the
    causes, in ascending order, with basis points summing to at most 100%.
    Redesignation must never move principal.

    @param _actorSeed The patron selection seed.
    @param _seed The split construction seed.
  */
  function designate (
    uint256 _actorSeed,
    uint256 _seed
  ) external {
    address _actor = _pickPatron(_actorSeed);
    uint256 _count = _seed % (causeList.length + 1);
    Firstfruits.Allocation[] memory _splits =
      new Firstfruits.Allocation[](_count);
    uint256 _remaining = 10_000;
    for (uint256 i = 0; i < _count; ++i) {
      uint256 _maxHere = _remaining - (_count - i - 1);
      uint256 _bps =
        bound(uint256(keccak256(abi.encode(_seed, i))), 1, _maxHere);
      uint256 _causeId = _count == 1 ? _pickCause(_seed) : causeList[i];
      _splits[i] = Firstfruits.Allocation(_causeId, _bps);
      _remaining -= _bps;
    }
    (, uint256 _principalBefore, ) = ff.patrons(_actor);
    vm.prank(_actor);
    ff.designate(_splits);
    (, uint256 _principalAfter, ) = ff.patrons(_actor);
    assertEq(_principalAfter, _principalBefore, "designate moved principal");
  }

  /**
    Harvest a patron's accrued yield. Harvesting must never move principal.

    @param _actorSeed The patron selection seed.
  */
  function harvest (
    uint256 _actorSeed
  ) external {
    address _actor = _pickPatron(_actorSeed);
    (uint256 _rethBalance, uint256 _principalBefore, ) = ff.patrons(_actor);
    if (_rethBalance == 0) {
      return;
    }
    ff.harvest(_actor);
    (, uint256 _principalAfter, ) = ff.patrons(_actor);
    assertEq(_principalAfter, _principalBefore, "harvest moved principal");
  }

  /**
    Withdraw some or all of a patron's principal as Ether.

    @param _actorSeed The patron selection seed.
    @param _amount The amount of Ether to withdraw.
  */
  function withdraw (
    uint256 _actorSeed,
    uint256 _amount
  ) external {
    address _actor = _pickPatron(_actorSeed);
    (uint256 _rethBalance, , ) = ff.patrons(_actor);
    if (_rethBalance == 0) {
      return;
    }
    ff.harvest(_actor);
    uint256 _max = ff.withdrawableEther(_actor);
    if (_max == 0) {
      return;
    }
    _amount = bound(_amount, 1, _max);
    if (_amount < _max) {
      ghostPartialWithdrawals[_actor] += 1;
    }
    vm.prank(_actor);
    ff.withdraw(_amount);
  }

  /**
    Withdraw some or all of a patron's principal as rETH.

    @param _actorSeed The patron selection seed.
    @param _amount The amount of rETH to withdraw.
  */
  function withdrawReth (
    uint256 _actorSeed,
    uint256 _amount
  ) external {
    address _actor = _pickPatron(_actorSeed);
    (uint256 _rethBalance, , ) = ff.patrons(_actor);
    if (_rethBalance == 0) {
      return;
    }
    ff.harvest(_actor);
    (_rethBalance, , ) = ff.patrons(_actor);
    _amount = bound(_amount, 1, _rethBalance);
    if (_amount < _rethBalance) {
      ghostPartialWithdrawals[_actor] += 1;
    }
    vm.prank(_actor);
    ff.withdrawReth(_amount);
  }

  /**
    Reclaim some or all of a patron's banked yield as Ether. Bank operations
    must never move principal.

    @param _actorSeed The patron selection seed.
    @param _amount The amount of rETH to reclaim.
  */
  function withdrawBank (
    uint256 _actorSeed,
    uint256 _amount
  ) external {
    address _actor = _pickPatron(_actorSeed);
    (uint256 _rethBalance, , ) = ff.patrons(_actor);
    if (_rethBalance > 0) {
      ff.harvest(_actor);
    }
    (, uint256 _principalBefore, uint256 _bank) = ff.patrons(_actor);
    if (_bank == 0) {
      return;
    }
    _amount = bound(_amount, 1, _bank);
    vm.prank(_actor);
    ff.withdrawBank(_amount);
    (, uint256 _principalAfter, ) = ff.patrons(_actor);
    assertEq(_principalAfter, _principalBefore, "the bank moved principal");
  }

  /**
    Reclaim some or all of a patron's banked yield as rETH. Bank operations must
    never move principal.

    @param _actorSeed The patron selection seed.
    @param _amount The amount of rETH to reclaim.
  */
  function withdrawBankReth (
    uint256 _actorSeed,
    uint256 _amount
  ) external {
    address _actor = _pickPatron(_actorSeed);
    (uint256 _rethBalance, , ) = ff.patrons(_actor);
    if (_rethBalance > 0) {
      ff.harvest(_actor);
    }
    (, uint256 _principalBefore, uint256 _bank) = ff.patrons(_actor);
    if (_bank == 0) {
      return;
    }
    _amount = bound(_amount, 1, _bank);
    vm.prank(_actor);
    ff.withdrawBankReth(_amount);
    (, uint256 _principalAfter, ) = ff.patrons(_actor);
    assertEq(_principalAfter, _principalBefore, "the bank moved principal");
  }

  /**
    Claim a cause's yield as rETH. Claims must never move the sum of patron
    principal.

    @param _causeSeed The cause selection seed.
  */
  function claimReth (
    uint256 _causeSeed
  ) external {
    uint256 _causeId = _pickCause(_causeSeed);
    (, , , , , uint256 _claimable, ) = ff.causes(_causeId);
    if (_claimable == 0) {
      return;
    }
    uint256 _principalBefore = ff.totalPrincipalEther();
    ff.claimReth(_causeId);
    assertEq(
      ff.totalPrincipalEther(), _principalBefore, "a claim moved principal"
    );
  }

  /**
    Claim a cause's yield as Ether. Claims must never move the sum of patron
    principal.

    @param _causeSeed The cause selection seed.
  */
  function claimEther (
    uint256 _causeSeed
  ) external {
    uint256 _causeId = _pickCause(_causeSeed);
    (, , address _recipient, , , uint256 _claimable, ) = ff.causes(_causeId);
    if (_claimable == 0) {
      return;
    }
    uint256 _principalBefore = ff.totalPrincipalEther();
    vm.prank(_recipient);
    ff.claimEther(_causeId);
    assertEq(
      ff.totalPrincipalEther(), _principalBefore, "a claim moved principal"
    );
  }

  /**
    Donate rETH directly to the vault and immediately sweep it to a cause, so no
    unswept surplus lingers between campaign steps.

    @param _causeSeed The cause selection seed.
    @param _amount The amount of rETH to donate.
  */
  function donateAndSweep (
    uint256 _causeSeed,
    uint256 _amount
  ) external {
    uint256 _causeId = _pickCause(_causeSeed);
    _amount = bound(_amount, 1, 10 ether);
    reth.mint(address(ff), _amount);
    vm.prank(vaultOwner);
    ff.sweepSurplus(_causeId);
  }

  /**
    Simulate staking rewards arriving: raise the exchange rate. Rate motion must
    never move the sum of patron principal.

    @param _bps The rate increase in basis points.
  */
  function accrue (
    uint256 _bps
  ) external {
    uint256 _rate = reth.rate();
    if (_rate > 50e18) {
      return;
    }
    _bps = bound(_bps, 1, 500);
    uint256 _principalBefore = ff.totalPrincipalEther();
    reth.setRate(_rate * (10_000 + _bps) / 10_000);
    vm.deal(address(reth), 1_000_000 ether);
    assertEq(
      ff.totalPrincipalEther(), _principalBefore, "accrual moved principal"
    );
  }

  /**
    Simulate a slashing event: lower the exchange rate. Only permitted in
    campaigns that allow rate drops.

    @param _bps The rate decrease in basis points.
  */
  function slash (
    uint256 _bps
  ) external {
    if (!allowDrops) {
      return;
    }
    uint256 _rate = reth.rate();
    _bps = bound(_bps, 1, 300);
    uint256 _newRate = _rate * (10_000 - _bps) / 10_000;
    if (_newRate < 0.5e18) {
      return;
    }
    reth.setRate(_newRate);
    vm.deal(address(reth), 1_000_000 ether);
  }
}

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title FirstfruitsInvariantTest
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  The monotone-rate invariant campaign: the exchange rate only ever rises,
  as in normal protocol operation, so on top of the shared laws every
  patron's rETH must always cover their principal, up to the documented dust
  shed by upward-rounded burns in partial withdrawals.

  @custom:date July 24th, 2026.
*/
contract FirstfruitsInvariantTest is
  FirstfruitsInvariantBase {

  /**
    Rate drops are not permitted in this campaign.

    @return _ Always false.
  */
  function _allowDrops () internal pure override returns (bool) {
    return false;
  }

  /**
    While the rate never falls, every patron's rETH covers their principal. Each
    partial withdrawal may shed up to two wei of backing to an upward-rounded
    burn, so the allowance scales with the ghost counter.
  */
  function invariant_backing () public view {
    for (uint256 i = 0; i < patronList.length; ++i) {
      (uint256 _rethBalance, uint256 _principalEther, ) = ff.patrons(
        patronList[i]
      );
      assertLe(
        _principalEther,
        reth.getEthValue(_rethBalance) + 2 + 2 * handler.ghostPartialWithdrawals
        (
          patronList[i]
        ), "a patron's principal lost its backing"
      );
    }
  }
}

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title FirstfruitsSlashingInvariantTest
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  The slashing invariant campaign: the exchange rate may fall as well as
  rise. Backing can then legitimately dip below principal, and losses stay
  with the affected patron, so the added law is only that no patron may ever
  withdraw more than their recorded principal.

  @custom:date July 24th, 2026.
*/
contract FirstfruitsSlashingInvariantTest is
  FirstfruitsInvariantBase {

  /**
    Rate drops are permitted in this campaign.

    @return _ Always true.
  */
  function _allowDrops () internal pure override returns (bool) {
    return true;
  }

  /// Whatever the rate has done, withdrawable Ether never exceeds principal.
  function invariant_withdrawableCappedByPrincipal () public view {
    for (uint256 i = 0; i < patronList.length; ++i) {
      (, uint256 _principalEther, ) = ff.patrons(patronList[i]);
      assertLe(
        ff.withdrawableEther(patronList[i]), _principalEther,
        "withdrawable exceeded principal"
      );
    }
  }
}

