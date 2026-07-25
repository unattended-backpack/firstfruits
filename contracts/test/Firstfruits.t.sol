// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

import { Firstfruits } from "../src/Firstfruits.sol";
import { MockRocketDepositPool, MockRocketStorage, MockRETH } from
  "./mocks/MockRocketPool.sol";
import { Test } from "forge-std/Test.sol";
import { Ownable } from "solady/auth/Ownable.sol";

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title FirstfruitsTest
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  The test suite for the Firstfruits vault, run against mock Rocket Pool
  contracts that mirror the real protocol's floor-division rate math and
  2300-gas burn payout.

  @custom:date July 23rd, 2026.
*/
contract FirstfruitsTest is
  Test {

  /// The mock Rocket Pool eternal storage.
  MockRocketStorage internal rocketStorage;

  /// The mock rETH token.
  MockRETH internal reth;

  /// The mock Rocket Pool deposit pool.
  MockRocketDepositPool internal pool;

  /// The vault under test.
  Firstfruits internal ff;

  /// The vault owner, holding only the surplus-sweeping power.
  address internal vaultOwner = makeAddr("vaultOwner");

  /// A patron.
  address internal alice = makeAddr("alice");

  /// Another patron.
  address internal bob = makeAddr("bob");

  /// The owner of the water cause.
  address internal waterOwner = makeAddr("waterOwner");

  /// The recipient of the water cause.
  address internal waterOrg = makeAddr("waterOrg");

  /// The owner of the orphan cause.
  address internal orphanOwner = makeAddr("orphanOwner");

  /// The recipient of the orphan cause.
  address internal orphanOrg = makeAddr("orphanOrg");

  /// The ID of the water cause.
  uint256 internal waterCause;

  /// The ID of the orphan cause.
  uint256 internal orphanCause;

  /// Deploy the mocks and the vault, create two causes, and fund patrons.
  function setUp () public {
    rocketStorage = new MockRocketStorage();
    reth = new MockRETH();
    pool = new MockRocketDepositPool(reth);
    rocketStorage.setAddress(
      keccak256("contract.addressrocketTokenRETH"), address(reth)
    );
    rocketStorage.setAddress(
      keccak256("contract.addressrocketDepositPool"), address(pool)
    );
    ff = new Firstfruits(address(rocketStorage), vaultOwner);

    // Cause creation is permissionless; anyone can call it.
    waterCause = ff.createCause(waterOwner, waterOrg, "Clean Water");
    orphanCause = ff.createCause(orphanOwner, orphanOrg, "Orphan Care");
    vm.deal(alice, 1_000 ether);
    vm.deal(bob, 1_000 ether);
  }

  /**
    Raise (or lower) the rETH exchange rate, and make sure the mock rETH
    contract holds enough Ether to honour redemptions at it.

    @param _newRate The new Ether value of one full rETH.
  */
  function _setRate (
    uint256 _newRate
  ) internal {
    reth.setRate(_newRate);
    vm.deal(address(reth), 1_000_000 ether);
  }

  /// Assert that the vault holds exactly the rETH it owes.
  function _assertSolvent () internal view {
    assertEq(
      reth.balanceOf(address(ff)),
      ff.totalPatronReth() + ff.totalBankedReth() + ff.totalClaimableReth(),
      "vault rETH != owed rETH"
    );
  }

  /**
    Retrieve a patron's position.

    @param _who The patron to look up.

    @return _ The patron's rETH balance, principal, and banked rETH.
  */
  function _patron (
    address _who
  ) internal view returns (uint256, uint256, uint256) {
    return ff.patrons(_who);
  }

  /**
    Retrieve a patron's banked rETH.

    @param _who The patron to look up.

    @return _ The patron's banked rETH.
  */
  function _bank (
    address _who
  ) internal view returns (uint256) {
    (, , uint256 _bankedReth) = ff.patrons(_who);
    return _bankedReth;
  }

  /**
    Retrieve a cause's claimable rETH.

    @param _causeId The cause to look up.

    @return _ The cause's claimable rETH.
  */
  function _claimable (
    uint256 _causeId
  ) internal view returns (uint256) {
    (, , , , , uint256 _claimableReth, ) = ff.causes(_causeId);
    return _claimableReth;
  }

  /**
    Build a single-entry designation.

    @param _causeId The cause to designate.
    @param _bps The share of yield in basis points.

    @return _ The designation.
  */
  function _splits1 (
    uint256 _causeId,
    uint256 _bps
  ) internal pure returns (Firstfruits.Allocation[] memory) {
    Firstfruits.Allocation[] memory _s = new Firstfruits.Allocation[](1);
    _s[0] = Firstfruits.Allocation(_causeId, _bps);
    return _s;
  }

  /**
    Build a two-entry designation.

    @param _causeIdA The first cause to designate.
    @param _bpsA The share of the first cause in basis points.
    @param _causeIdB The second cause to designate.
    @param _bpsB The share of the second cause in basis points.

    @return _ The designation.
  */
  function _splits2 (
    uint256 _causeIdA,
    uint256 _bpsA,
    uint256 _causeIdB,
    uint256 _bpsB
  ) internal pure returns (Firstfruits.Allocation[] memory) {
    Firstfruits.Allocation[] memory _s = new Firstfruits.Allocation[](2);
    _s[0] = Firstfruits.Allocation(_causeIdA, _bpsA);
    _s[1] = Firstfruits.Allocation(_causeIdB, _bpsB);
    return _s;
  }

  /**
    Build an empty designation.

    @return _ The empty designation.
  */
  function _empty () internal pure returns (Firstfruits.Allocation[] memory) {
    return new Firstfruits.Allocation[](0);
  }

  /// The constructor wires up Rocket Pool addresses and the vault owner.
  function test_constructor () public view {
    assertEq(address(ff.rETH()), address(reth));
    assertEq(ff.rocketDepositPool(), address(pool));
    assertEq(ff.owner(), vaultOwner);
    assertEq(ff.MAX_ALLOCATIONS(), 32);
  }

  /// The constructor rejects a zero RocketStorage address.
  function test_constructor_revertsOnZeroStorage () public {
    vm.expectRevert(Firstfruits.ZeroAddress.selector);
    new Firstfruits(address(0), vaultOwner);
  }

  /// The constructor rejects a zero vault owner.
  function test_constructor_revertsOnZeroOwner () public {
    vm.expectRevert(Firstfruits.ZeroAddress.selector);
    new Firstfruits(address(rocketStorage), address(0));
  }

  /// The constructor rejects a RocketStorage with no rETH registered.
  function test_constructor_revertsOnMissingReth () public {
    MockRocketStorage _emptyStorage = new MockRocketStorage();
    vm.expectRevert(Firstfruits.ZeroAddress.selector);
    new Firstfruits(address(_emptyStorage), vaultOwner);
  }

  /// Anyone may create a cause, with IDs assigned sequentially.
  function test_createCause_permissionless () public {

    // No role is needed.
    vm.prank(alice);
    uint256 _id = ff.createCause(alice, bob, "Food Bank");
    assertEq(_id, 3);
    assertEq(ff.nextCauseId(), 4);
    (address _cOwner, address _cPending, address _cRecipient, bool _cActive,
    string memory _cName, , ) = ff.causes(_id);
    assertEq(_cOwner, alice);
    assertEq(_cPending, address(0));
    assertEq(_cRecipient, bob);
    assertTrue(_cActive);
    assertEq(_cName, "Food Bank");
  }

  /// Cause creation rejects zero owner and recipient addresses.
  function test_createCause_revertsOnZeroAddresses () public {
    vm.expectRevert(Firstfruits.ZeroAddress.selector);
    ff.createCause(address(0), bob, "x");
    vm.expectRevert(Firstfruits.ZeroAddress.selector);
    ff.createCause(alice, address(0), "x");
  }

  /// Only the cause owner may manage a cause; the vault owner may not.
  function test_causeAdmin_onlyCauseOwner () public {
    vm.prank(alice);
    vm.expectRevert(Firstfruits.NotCauseOwner.selector);
    ff.setCauseRecipient(waterCause, alice);
    vm.prank(alice);
    vm.expectRevert(Firstfruits.NotCauseOwner.selector);
    ff.setCauseActive(waterCause, false);
    vm.prank(alice);
    vm.expectRevert(Firstfruits.NotCauseOwner.selector);
    ff.transferCauseOwnership(waterCause, alice);

    // The vault owner has no special power over causes either.
    vm.prank(vaultOwner);
    vm.expectRevert(Firstfruits.NotCauseOwner.selector);
    ff.setCauseActive(waterCause, false);

    // The recipient may never be zeroed.
    vm.prank(waterOwner);
    vm.expectRevert(Firstfruits.ZeroAddress.selector);
    ff.setCauseRecipient(waterCause, address(0));
    vm.startPrank(waterOwner);
    ff.setCauseRecipient(waterCause, alice);
    ff.setCauseActive(waterCause, false);
    vm.stopPrank();
    (, , address _cRecipient, bool _cActive, , , ) = ff.causes(waterCause);
    assertEq(_cRecipient, alice);
    assertFalse(_cActive);
  }

  /// Cause ownership moves only via the two-step transfer flow.
  function test_causeOwnership_twoStep () public {
    vm.prank(waterOwner);
    ff.transferCauseOwnership(waterCause, alice);

    // Still the old owner until accepted.
    (address _cOwner, address _cPending, , , , , ) = ff.causes(waterCause);
    assertEq(_cOwner, waterOwner);
    assertEq(_cPending, alice);
    vm.prank(bob);
    vm.expectRevert(Firstfruits.NotPendingCauseOwner.selector);
    ff.acceptCauseOwnership(waterCause);
    vm.prank(alice);
    ff.acceptCauseOwnership(waterCause);
    (_cOwner, _cPending, , , , , ) = ff.causes(waterCause);
    assertEq(_cOwner, alice);
    assertEq(_cPending, address(0));

    // The old owner has lost control.
    vm.prank(waterOwner);
    vm.expectRevert(Firstfruits.NotCauseOwner.selector);
    ff.setCauseActive(waterCause, false);
  }

  /// A plain deposit stakes with no designation at all.
  function test_deposit_undesignated () public {
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    (uint256 _rethBalance, uint256 _principalEther, uint256 _bankedReth) =
    _patron(
      alice
    );
    assertEq(_rethBalance, 10 ether, "1:1 rate mints 1:1");
    assertEq(_principalEther, 10 ether);
    assertEq(_bankedReth, 0);
    assertEq(ff.allocationsOf(alice).length, 0, "no designation");
    assertEq(ff.withdrawableEther(alice), 10 ether);
    _assertSolvent();
  }

  /// Zero-value deposits revert.
  function test_deposit_zeroReverts () public {
    vm.prank(alice);
    vm.expectRevert(Firstfruits.ZeroAmount.selector);
    ff.deposit{ value: 0 }();
  }

  /// Depositing with a designation stores the splits and stakes in one call.
  function test_depositAndDesignate () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(
      _splits2(waterCause, 3000, orphanCause, 7000)
    );
    Firstfruits.Allocation[] memory _a = ff.allocationsOf(alice);
    assertEq(_a.length, 2);
    assertEq(_a[0].causeId, waterCause);
    assertEq(_a[0].bps, 3000);
    assertEq(_a[1].causeId, orphanCause);
    assertEq(_a[1].bps, 7000);
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_rethBalance, 10 ether);
    assertEq(_principalEther, 10 ether);
    _assertSolvent();
  }

  /// Principal is recorded net of the Rocket Pool deposit fee.
  function test_deposit_principalIsNetOfDepositFee () public {

    // 0.05%, the current Rocket Pool mainnet fee.
    pool.setDepositFee(5e14);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    uint256 _expectedNet = 10 ether - (10 ether * 5e14 / 1e18);
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_rethBalance, _expectedNet);
    assertEq(_principalEther, _expectedNet, "patron bears the deposit fee");
    _assertSolvent();
  }

  /// A deposit that mints no rETH at all reverts.
  function test_deposit_revertsWhenNothingMinted () public {

    // A pathological 100% fee mints nothing.
    pool.setDepositFee(1e18);
    vm.prank(alice);
    vm.expectRevert(Firstfruits.ZeroAmount.selector);
    ff.deposit{ value: 1 ether }();
  }

  /// rETH may be staked directly, repeatedly, with or without a designation.
  function test_depositReth_andDesignateVariant () public {
    reth.mint(alice, 13 ether);
    vm.startPrank(alice);
    reth.approve(address(ff), 13 ether);
    vm.expectRevert(Firstfruits.ZeroAmount.selector);
    ff.depositReth(0);
    ff.depositReth(3 ether);

    // A top-up settles pending yield first.
    ff.depositReth(5 ether);
    ff.depositRethAndDesignate(5 ether, _splits1(orphanCause, 10_000));
    vm.stopPrank();
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_rethBalance, 13 ether);
    assertEq(_principalEther, 13 ether);
    assertEq(ff.allocationsOf(alice).length, 1);
    _assertSolvent();
  }

  /// A plain deposit settles pending yield but never touches the bank.
  function test_deposit_keepsDesignationAndBank () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 5000));
    _setRate(1.1e18);

    /*
      A plain deposit settles yield (50% water, 50% bank) but must not apply
      anything extra to the bank.
    */
    vm.prank(alice);
    ff.deposit{ value: 5 ether }();

    // 1 Ether of yield in rETH at 1.1.
    uint256 _excess = 909090909090909090;
    assertEq(_claimable(waterCause), _excess * 5000 / 10_000);
    assertEq(_bank(alice), _excess - _excess * 5000 / 10_000);
    assertEq(ff.allocationsOf(alice).length, 1, "designation kept");
    (, uint256 _principalEther, ) = _patron(alice);
    assertApproxEqAbs(_principalEther, 15 ether, 2);
    _assertSolvent();
  }

  /// Designations reject oversized, unsorted, zero, and over-100% splits.
  function test_designate_validation () public {

    // Too many entries.
    Firstfruits.Allocation[] memory _tooMany =
      new Firstfruits.Allocation[](33);
    for (uint256 i = 0; i < 33; ++i) {
      _tooMany[i] = Firstfruits.Allocation(i + 1, 1);
    }
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(Firstfruits.TooManyAllocations.selector, 33)
    );
    ff.designate(_tooMany);

    // Unsorted or duplicate cause IDs.
    vm.prank(alice);
    vm.expectRevert(Firstfruits.UnsortedAllocations.selector);
    ff.designate(_splits2(orphanCause, 100, waterCause, 100));
    vm.prank(alice);
    vm.expectRevert(Firstfruits.UnsortedAllocations.selector);
    ff.designate(_splits2(waterCause, 100, waterCause, 100));

    // Zero bps.
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(Firstfruits.ZeroBps.selector, waterCause)
    );
    ff.designate(_splits1(waterCause, 0));

    // Over 100% in total.
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(Firstfruits.TotalBpsExceeded.selector, 10_001)
    );
    ff.designate(_splits2(waterCause, 5000, orphanCause, 5001));

    // Unknown and inactive causes.
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(Firstfruits.UnknownCause.selector, 99)
    );
    ff.designate(_splits1(99, 100));
    vm.prank(waterOwner);
    ff.setCauseActive(waterCause, false);
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(Firstfruits.InactiveCause.selector, waterCause)
    );
    ff.designate(_splits1(waterCause, 100));
  }

  /// A designation of exactly MAX_ALLOCATIONS entries is accepted.
  function test_designate_maxEntriesAccepted () public {

    // 32 causes, all designated at once.
    Firstfruits.Allocation[] memory _splits = new Firstfruits.Allocation[](32);
    for (uint256 i = 0; i < 32; ++i) {
      uint256 _id = ff.createCause(alice, alice, "many");
      _splits[i] = Firstfruits.Allocation(_id, 100);
    }
    vm.prank(alice);
    ff.designate(_splits);
    assertEq(ff.allocationsOf(alice).length, 32);
  }

  /// Harvests split yield across causes exactly, banking the dust.
  function test_harvest_splitsAcrossCauses_dustBanks () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(
      _splits2(waterCause, 3300, orphanCause, 6700)
    );
    _setRate(1.1e18);

    // Permissionless.
    vm.prank(bob);
    uint256 _skimmed = ff.harvest(alice);
    assertEq(_skimmed, 909090909090909090);
    uint256 _waterShare = _skimmed * 3300 / 10_000;
    uint256 _orphanShare = _skimmed * 6700 / 10_000;
    assertEq(_claimable(waterCause), _waterShare);
    assertEq(_claimable(orphanCause), _orphanShare);
    assertEq(
      _bank(alice), _skimmed - _waterShare - _orphanShare,
      "floor dust is banked"
    );
    assertGt(_bank(alice), 0);

    // Principal is untouched and still fully backed.
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_principalEther, 10 ether);
    assertGe(reth.getEthValue(_rethBalance), 10 ether);
    _assertSolvent();
  }

  /// With no designation, the entire harvest banks.
  function test_harvest_undesignatedBanksEverything () public {
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(1.1e18);
    uint256 _skimmed = ff.harvest(alice);
    assertEq(_bank(alice), _skimmed);
    assertEq(ff.totalBankedReth(), _skimmed);
    assertEq(ff.totalClaimableReth(), 0);
    assertApproxEqAbs(reth.getEthValue(_skimmed), 1 ether, 2);
    (uint256 _pendingReth, ) = ff.pendingYield(alice);
    assertEq(_pendingReth, 0, "nothing left pending after harvest");
    _assertSolvent();
  }

  /// Pending yield reports accrued excess, and zeroes for empty patrons.
  function test_pendingYield () public {
    (uint256 _rethAmount, uint256 _etherValue) = ff.pendingYield(alice);
    assertEq(_rethAmount, 0);
    assertEq(_etherValue, 0);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(1.1e18);
    (_rethAmount, _etherValue) = ff.pendingYield(alice);
    assertGt(_rethAmount, 0);
    assertApproxEqAbs(_etherValue, 1 ether, 2);
  }

  /// Shares that floor to zero are skipped and the dust stays banked.
  function test_harvest_tinyYieldSharesBank () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 1));

    // ~1000 wei of yield; a 1 bps share floors to zero.
    _setRate(1e18 + 100);
    uint256 _skimmed = ff.harvest(alice);
    assertGt(_skimmed, 0);
    assertEq(_claimable(waterCause), 0, "share floored to zero");
    assertEq(_bank(alice), _skimmed, "everything banked");

    // Applying the split to the tiny bank likewise distributes nothing.
    vm.prank(alice);
    ff.designate(_splits1(waterCause, 1));
    assertEq(_claimable(waterCause), 0);
    assertEq(_bank(alice), _skimmed);

    // An empty redesignation leaves the bank untouched.
    vm.prank(alice);
    ff.designate(_empty());
    assertEq(_bank(alice), _skimmed);
    _assertSolvent();
  }

  /// A harvest after a rate drop is a no-op, not a raid on principal.
  function test_harvest_underwaterIsNoop () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));

    // A slashing event.
    _setRate(0.9e18);
    assertEq(ff.harvest(alice), 0);
    (, uint256 _principalEther, ) = _patron(alice);
    assertEq(_principalEther, 10 ether, "principal claim unchanged");
    assertEq(ff.withdrawableEther(alice), 9 ether, "withdrawable is capped");
    _assertSolvent();
  }

  /// Harvesting a patron with no position reverts.
  function test_harvest_noPositionReverts () public {
    vm.expectRevert(Firstfruits.NoPosition.selector);
    ff.harvest(alice);
  }

  /// Many patrons may be harvested at once, skipping empty positions.
  function test_harvestMany () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));
    vm.prank(bob);

    // Undesignated.
    ff.deposit{ value: 30 ether }();
    _setRate(1.2e18);
    address[] memory _list = new address[](3);
    _list[0] = alice;
    _list[1] = bob;

    // Silently skipped.
    _list[2] = makeAddr("nobody");
    ff.harvestMany(_list);
    assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 2 ether, 2);
    assertApproxEqAbs(reth.getEthValue(_bank(bob)), 6 ether, 2);
    _assertSolvent();
  }

  /**
    The exact scenario from the specification: 10% to A while 90% banks, then a
    redesignation to 50/50 drains the bank into the new split.
  */
  function test_designate_userExample () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 1000));

    // Roughly 1 Ether of yield accrues.
    _setRate(1.1e18);
    ff.harvest(alice);
    uint256 _excess = 909090909090909090;
    uint256 _waterFirst = _excess * 1000 / 10_000;
    uint256 _banked = _excess - _waterFirst;
    assertEq(_claimable(waterCause), _waterFirst, "A got its 10%");
    assertEq(_bank(alice), _banked, "90% banked");

    // Redesignate 50/50: the whole bank goes out per the new split.
    vm.prank(alice);
    ff.designate(_splits2(waterCause, 5000, orphanCause, 5000));
    uint256 _half = _banked * 5000 / 10_000;
    assertEq(_claimable(waterCause), _waterFirst + _half);
    assertEq(_claimable(orphanCause), _half);
    assertLe(_bank(alice), 1, "bank drained (odd-wei dust may remain)");
    _assertSolvent();
  }

  /// A split summing to less than 100% takes only its share of the bank.
  function test_designate_partialSplitAppliesOnce () public {
    vm.prank(alice);

    // Undesignated.
    ff.deposit{ value: 50 ether }();

    // 10 Ether of yield.
    _setRate(1.2e18);
    ff.harvest(alice);
    uint256 _banked = _bank(alice);
    assertApproxEqAbs(reth.getEthValue(_banked), 10 ether, 2);

    // Designate 25/25: each cause gets a quarter of the bank; half stays.
    vm.prank(alice);
    ff.designate(_splits2(waterCause, 2500, orphanCause, 2500));
    uint256 _quarter = _banked * 2500 / 10_000;
    assertEq(_claimable(waterCause), _quarter);
    assertEq(_claimable(orphanCause), _quarter);
    assertEq(_bank(alice), _banked - 2 * _quarter);
    assertApproxEqAbs(reth.getEthValue(_bank(alice)), 5 ether, 2);

    // Redesignating the same split applies it once more to what remains.
    vm.prank(alice);
    ff.designate(_splits2(waterCause, 2500, orphanCause, 2500));
    assertApproxEqAbs(reth.getEthValue(_bank(alice)), 2.5 ether, 2);
    _assertSolvent();
  }

  /// An empty designation returns the patron to the undesignated state.
  function test_designate_emptyReturnsToUndesignated () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));
    _setRate(1.1e18);

    // Designating empty settles the accrued yield to water (the old split).
    vm.prank(alice);
    ff.designate(_empty());
    assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2);
    assertEq(ff.allocationsOf(alice).length, 0);

    // Everything after that banks.
    _setRate(1.2e18);
    ff.harvest(alice);
    assertGt(_bank(alice), 0);
    assertEq(_claimable(orphanCause), 0);
    _assertSolvent();
  }

  /// Redesignating settles accrued yield under the old splits first.
  function test_designate_settlesUnderOldSplitsFirst () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));

    // Roughly 1 Ether accrues under the water designation.
    _setRate(1.1e18);
    vm.prank(alice);
    ff.designate(_splits1(orphanCause, 10_000));
    assertApproxEqAbs(
      reth.getEthValue(_claimable(waterCause)), 1 ether, 2,
      "old cause keeps what accrued"
    );
    assertEq(_claimable(orphanCause), 0);
    assertEq(_bank(alice), 0, "100% split banks nothing");

    // The next tranche accrues to the new cause.
    _setRate(1.2e18);
    ff.harvest(alice);
    assertApproxEqAbs(
      reth.getEthValue(_claimable(orphanCause)),
      uint256(10 ether) * 1e17 / 11e17, 3
    );
    _assertSolvent();
  }

  /// A designation may be set before ever depositing.
  function test_designate_beforeAnyDeposit () public {
    vm.prank(alice);
    ff.designate(_splits1(waterCause, 10_000));
    assertEq(ff.allocationsOf(alice).length, 1);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(1.1e18);
    ff.harvest(alice);
    assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2);
    _assertSolvent();
  }

  /// A patron with only a bank left may still direct it by designating.
  function test_designate_withBankOnlyPosition () public {
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(1.1e18);

    // A full principal exit banks the pending yield on the way out.
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    (uint256 _rethBalance, uint256 _principalEther, uint256 _bankedReth) =
    _patron(
      alice
    );
    assertEq(_rethBalance, 0);
    assertEq(_principalEther, 0);
    assertGt(_bankedReth, 0);

    // With no principal left, designating still directs the bank.
    vm.prank(alice);
    ff.designate(_splits1(orphanCause, 10_000));
    assertEq(_claimable(orphanCause), _bankedReth);
    assertEq(_bank(alice), 0);
    _assertSolvent();
  }

  /// A full withdrawal returns exactly the principal, never the yield.
  function test_withdraw_fullReturnsExactlyPrincipal () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));
    _setRate(1.1e18);

    // No explicit harvest: withdraw must settle yield first.
    uint256 _balanceBefore = alice.balance;
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    assertApproxEqAbs(
      alice.balance - _balanceBefore, 10 ether, 2,
      "principal back, not the yield"
    );
    assertApproxEqAbs(
      reth.getEthValue(_claimable(waterCause)), 1 ether, 2,
      "yield settled to cause"
    );
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_rethBalance, 0);
    assertEq(_principalEther, 0);
    assertEq(ff.totalPatronReth(), 0);
    assertEq(ff.totalPrincipalEther(), 0);
    _assertSolvent();
  }

  /// A partial withdrawal leaves the remaining principal fully backed.
  function test_withdraw_partial () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));
    _setRate(1.1e18);
    uint256 _balanceBefore = alice.balance;
    vm.prank(alice);
    ff.withdraw(4 ether);
    assertApproxEqAbs(alice.balance - _balanceBefore, 4 ether, 2);
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_principalEther, 6 ether);
    assertGe(reth.getEthValue(_rethBalance), 6 ether, "still fully backed");
    assertEq(ff.withdrawableEther(alice), 6 ether);
    _assertSolvent();
  }

  /// Withdrawals reject empty positions, excess amounts, and zero amounts.
  function test_withdraw_reverts () public {
    vm.prank(alice);
    vm.expectRevert(Firstfruits.NoPosition.selector);
    ff.withdraw(1 ether);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(
        Firstfruits.ExceedsWithdrawable.selector, 11 ether, 10 ether
      )
    );
    ff.withdraw(11 ether);
    vm.prank(alice);
    vm.expectRevert(Firstfruits.ZeroAmount.selector);
    ff.withdraw(0);
  }

  /// After a rate drop, the loss falls on the patron alone.
  function test_withdraw_underwaterCappedAtValue () public {
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(0.9e18);
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(
        Firstfruits.ExceedsWithdrawable.selector, 10 ether, 9 ether
      )
    );
    ff.withdraw(10 ether);
    uint256 _balanceBefore = alice.balance;
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    assertApproxEqAbs(
      alice.balance - _balanceBefore, 9 ether, 2,
      "the loss is the patron's, not socialised"
    );
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_rethBalance, 0);
    assertEq(_principalEther, 0, "no residual phantom principal");
    _assertSolvent();
  }

  /// Principal may be withdrawn as rETH without burning.
  function test_withdrawReth () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));
    _setRate(1.1e18);
    vm.prank(alice);
    ff.withdrawReth(type(uint256).max);
    assertApproxEqAbs(reth.getEthValue(reth.balanceOf(alice)), 10 ether, 2);
    assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2);
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_rethBalance, 0);
    assertEq(_principalEther, 0);
    _assertSolvent();
  }

  /// rETH withdrawals reject empty positions, zero, and excess amounts.
  function test_withdrawReth_reverts () public {
    vm.prank(alice);
    vm.expectRevert(Firstfruits.NoPosition.selector);
    ff.withdrawReth(1 ether);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    vm.prank(alice);
    vm.expectRevert(Firstfruits.ZeroAmount.selector);
    ff.withdrawReth(0);
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(
        Firstfruits.ExceedsWithdrawable.selector, 11 ether, 10 ether
      )
    );
    ff.withdrawReth(11 ether);
  }

  /// A partial rETH withdrawal reduces principal by the value withdrawn.
  function test_withdrawReth_partial () public {
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(1.25e18);
    vm.prank(alice);
    ff.withdrawReth(4 ether);
    assertEq(reth.balanceOf(alice), 4 ether);
    (uint256 _rethBalance, uint256 _principalEther, ) = _patron(alice);
    assertEq(_principalEther, 5 ether, "reduced by the Ether value withdrawn");
    assertEq(_rethBalance, 4 ether);
    _assertSolvent();
  }

  /// The rETH escape hatch works even when Rocket Pool burns are illiquid.
  function test_withdrawReth_worksWhenBurnIsIlliquid () public {
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();

    // Rocket Pool has no liquid Ether: burns revert.
    vm.deal(address(reth), 0);
    vm.prank(alice);
    vm.expectRevert();
    ff.withdraw(type(uint256).max);

    // The rETH escape hatch still works.
    vm.prank(alice);
    ff.withdrawReth(type(uint256).max);
    assertEq(reth.balanceOf(alice), 10 ether);
    _assertSolvent();
  }

  /// Banked yield may be reclaimed as Ether, settling pending yield first.
  function test_withdrawBank_asEther () public {
    vm.prank(alice);

    // Undesignated.
    ff.deposit{ value: 50 ether }();

    // 10 Ether of yield, unharvested.
    _setRate(1.2e18);

    // withdrawBank settles pending yield first: no prior harvest is needed.
    uint256 _balanceBefore = alice.balance;
    vm.prank(alice);
    ff.withdrawBank(type(uint256).max);
    assertApproxEqAbs(
      alice.balance - _balanceBefore, 10 ether, 2, "reclaimed the yield"
    );
    assertEq(_bank(alice), 0);
    assertEq(ff.totalBankedReth(), 0);
    assertEq(ff.withdrawableEther(alice), 50 ether, "principal untouched");
    _assertSolvent();
  }

  /// Banked yield may be reclaimed partially, and as rETH.
  function test_withdrawBank_partialAndReth () public {
    vm.prank(alice);
    ff.deposit{ value: 50 ether }();
    _setRate(1.2e18);
    ff.harvest(alice);
    uint256 _banked = _bank(alice);
    vm.prank(alice);
    ff.withdrawBankReth(_banked / 2);
    assertEq(reth.balanceOf(alice), _banked / 2);
    assertEq(_bank(alice), _banked - _banked / 2);
    vm.prank(alice);
    ff.withdrawBank(type(uint256).max);
    assertEq(_bank(alice), 0);
    _assertSolvent();
  }

  /// Bank withdrawals reject empty banks and excess amounts.
  function test_withdrawBank_reverts () public {
    vm.prank(alice);
    vm.expectRevert(Firstfruits.ZeroAmount.selector);

    // An empty bank.
    ff.withdrawBank(type(uint256).max);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(1.1e18);
    ff.harvest(alice);
    uint256 _banked = _bank(alice);
    vm.prank(alice);
    vm.expectRevert(
      abi.encodeWithSelector(
        Firstfruits.ExceedsWithdrawable.selector, _banked + 1, _banked
      )
    );
    ff.withdrawBank(_banked + 1);
  }

  /// The bank is rETH-denominated and keeps appreciating while parked.
  function test_bank_appreciatesWhileParked () public {
    vm.prank(alice);
    ff.deposit{ value: 50 ether }();
    _setRate(1.2e18);
    ff.harvest(alice);
    assertApproxEqAbs(reth.getEthValue(_bank(alice)), 10 ether, 2);

    // Exit the principal so only the bank remains.
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    vm.deal(alice, 0);

    // The bank keeps growing while parked.
    _setRate(1.5e18);
    uint256 _balanceBefore = alice.balance;
    vm.prank(alice);
    ff.withdrawBank(type(uint256).max);
    assertApproxEqAbs(
      alice.balance - _balanceBefore, 12.5 ether, 2,
      "banked 10 Ether grew to 12.5"
    );
    _assertSolvent();
  }

  /// Anyone may claim for a cause as rETH; funds go to the recipient.
  function test_claimReth () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));
    _setRate(1.1e18);
    ff.harvest(alice);
    uint256 _claimAmount = _claimable(waterCause);

    // Permissionless, but funds go to the recipient.
    vm.prank(bob);
    ff.claimReth(waterCause);
    assertEq(reth.balanceOf(waterOrg), _claimAmount);
    assertEq(_claimable(waterCause), 0);
    assertEq(ff.totalClaimableReth(), 0);
    _assertSolvent();
  }

  /// Only the recipient or cause owner may claim as Ether.
  function test_claimEther_byRecipientOrCauseOwner () public {
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits1(waterCause, 10_000));
    _setRate(1.1e18);
    ff.harvest(alice);
    vm.prank(bob);
    vm.expectRevert(Firstfruits.NotCauseOwnerOrRecipient.selector);
    ff.claimEther(waterCause);

    // The cause owner may trigger it; funds still go to the recipient.
    vm.prank(waterOwner);
    ff.claimEther(waterCause);
    assertApproxEqAbs(waterOrg.balance, 1 ether, 2);
    assertEq(_claimable(waterCause), 0);

    // The recipient may too.
    _setRate(1.2e18);
    ff.harvest(alice);
    uint256 _before = waterOrg.balance;
    vm.prank(waterOrg);
    ff.claimEther(waterCause);
    assertGt(waterOrg.balance, _before);
    _assertSolvent();
  }

  /// Claims with nothing accrued revert.
  function test_claim_nothingToClaimReverts () public {
    vm.expectRevert(Firstfruits.NothingToClaim.selector);
    ff.claimReth(waterCause);
    vm.prank(waterOrg);
    vm.expectRevert(Firstfruits.NothingToClaim.selector);
    ff.claimEther(waterCause);
  }

  /// Only the vault owner may sweep surplus, and only to a real cause.
  function test_sweepSurplus () public {
    reth.mint(address(this), 3 ether);

    // A direct rETH donation.
    reth.transfer(address(ff), 3 ether);
    assertEq(ff.surplusReth(), 3 ether);
    vm.expectRevert(Ownable.Unauthorized.selector);
    vm.prank(alice);
    ff.sweepSurplus(waterCause);
    vm.prank(vaultOwner);
    uint256 _swept = ff.sweepSurplus(waterCause);
    assertEq(_swept, 3 ether);
    assertEq(_claimable(waterCause), 3 ether);
    assertEq(ff.surplusReth(), 0);
    _assertSolvent();
    vm.prank(vaultOwner);
    vm.expectRevert(Firstfruits.NoSurplus.selector);
    ff.sweepSurplus(waterCause);
  }

  /// Banked yield is owed to patrons and is never sweepable surplus.
  function test_surplus_excludesBankedYield () public {
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    _setRate(1.1e18);

    // Banks roughly 1 Ether of yield.
    ff.harvest(alice);
    assertEq(ff.surplusReth(), 0, "banked yield is owed, not surplus");
    vm.prank(vaultOwner);
    vm.expectRevert(Firstfruits.NoSurplus.selector);
    ff.sweepSurplus(waterCause);
  }

  /// Stray Ether transfers are rejected; only rETH may send Ether here.
  function test_receive_rejectsStrayEther () public {
    vm.prank(alice);
    (bool _ok, ) = address(ff).call{ value: 1 ether }("");
    assertFalse(_ok, "only rETH may send Ether here");
  }

  /**
    Whatever the deposit size and (upward) rate move, the patron gets their
    principal back to within rounding dust, the cause gets the yield, and the
    vault stays exactly solvent.

    @param _amount The fuzzed deposit amount.
    @param _rateBps The fuzzed rate increase in basis points.
  */
  function testFuzz_principalPreserved (
    uint96 _amount,
    uint256 _rateBps
  ) public {
    uint256 _depositAmount = bound(uint256(_amount), 0.01 ether, 500 ether);
    uint256 _newRate = 1e18 * bound(_rateBps, 10_000, 20_000) / 10_000;
    vm.prank(alice);
    ff.depositAndDesignate{ value: _depositAmount }(
      _splits1(waterCause, 10_000)
    );
    _setRate(_newRate);
    ff.harvest(alice);
    uint256 _balanceBefore = alice.balance;
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    uint256 _got = alice.balance - _balanceBefore;
    assertApproxEqAbs(_got, _depositAmount, 3, "principal preserved");
    assertGe(_got, _depositAmount, "rounding never shorts the patron");
    uint256 _expectedYield = _depositAmount * _newRate / 1e18 - _depositAmount;
    assertApproxEqAbs(
      reth.getEthValue(_claimable(waterCause)), _expectedYield, 3,
      "the cause gets the yield"
    );
    _assertSolvent();
  }

  /**
    Split arithmetic is exact: cause shares are floor(excess * bps / 1e4) and
    every remaining wei is banked, whatever the split.

    @param _amount The fuzzed deposit amount.
    @param _rateBps The fuzzed rate increase in basis points.
    @param _bpsW The fuzzed share of the water cause in basis points.
    @param _bpsO The fuzzed share of the orphan cause in basis points.
  */
  function testFuzz_harvestConservation (
    uint96 _amount,
    uint256 _rateBps,
    uint256 _bpsW,
    uint256 _bpsO
  ) public {
    uint256 _depositAmount = bound(uint256(_amount), 0.01 ether, 500 ether);
    uint256 _newRate = 1e18 * bound(_rateBps, 10_000, 20_000) / 10_000;
    _bpsW = bound(_bpsW, 0, 10_000);
    _bpsO = bound(_bpsO, 0, 10_000 - _bpsW);

    // Build the designation, skipping zero-bps entries.
    uint256 _count = (_bpsW > 0 ? 1 : 0) + (_bpsO > 0 ? 1 : 0);
    Firstfruits.Allocation[] memory _splits =
      new Firstfruits.Allocation[](_count);
    uint256 _j;
    if (_bpsW > 0) {
      _splits[_j++] = Firstfruits.Allocation(waterCause, _bpsW);
    }

    if (_bpsO > 0) {
      _splits[_j] = Firstfruits.Allocation(orphanCause, _bpsO);
    }
    vm.prank(alice);
    ff.depositAndDesignate{ value: _depositAmount }(_splits);
    _setRate(_newRate);
    uint256 _skimmed = ff.harvest(alice);
    uint256 _waterShare = _skimmed * _bpsW / 10_000;
    uint256 _orphanShare = _skimmed * _bpsO / 10_000;
    assertEq(_claimable(waterCause), _waterShare, "water share exact");
    assertEq(_claimable(orphanCause), _orphanShare, "orphan share exact");
    assertEq(
      _bank(alice), _skimmed - _waterShare - _orphanShare,
      "rest banked, nothing lost"
    );
    assertEq(ff.withdrawableEther(alice), _depositAmount, "fully backed");
    _assertSolvent();
  }

  /**
    Interleaved deposits, harvests, partial withdrawals, and bank reclaims
    across two patrons never break solvency or shortchange anyone's principal.

    @param _a The fuzzed deposit amount of the first patron.
    @param _b The fuzzed deposit amount of the second patron.
    @param _r1 The fuzzed first rate increase in basis points.
    @param _r2 The fuzzed second rate increase in basis points.
  */
  function testFuzz_interleaved (
    uint96 _a,
    uint96 _b,
    uint256 _r1,
    uint256 _r2
  ) public {
    uint256 _depositA = bound(uint256(_a), 0.01 ether, 400 ether);
    uint256 _depositB = bound(uint256(_b), 0.01 ether, 400 ether);
    uint256 _rate1 = 1e18 * bound(_r1, 10_000, 15_000) / 10_000;
    uint256 _rate2 = _rate1 * bound(_r2, 10_000, 15_000) / 10_000;
    vm.prank(alice);
    ff.depositAndDesignate{ value: _depositA }(_splits1(waterCause, 10_000));
    _setRate(_rate1);
    vm.prank(bob);

    // Undesignated: bob's yield banks.
    ff.deposit{ value: _depositB }();
    vm.prank(alice);
    ff.withdraw(_depositA / 2);
    _setRate(_rate2);
    ff.harvest(alice);
    ff.harvest(bob);
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    vm.prank(bob);
    ff.withdraw(type(uint256).max);
    if (_bank(bob) > 0) {
      vm.prank(bob);
      ff.withdrawBank(type(uint256).max);
    }

    // Alice's yield all went to water; bob reclaimed his from the bank.
    assertGe(alice.balance, 1_000 ether - 2, "alice made whole");
    assertGe(bob.balance, 1_000 ether - 2, "bob made whole");
    assertEq(ff.totalPatronReth(), 0);
    assertEq(ff.totalPrincipalEther(), 0);
    assertEq(ff.totalBankedReth(), 0);
    _assertSolvent();
  }
}

