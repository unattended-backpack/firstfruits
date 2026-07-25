// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

import { Firstfruits } from "../src/Firstfruits.sol";
import { ICreateX } from "../src/interfaces/ICreateX.sol";
import { IRocketDepositPool } from "../src/interfaces/IRocketDepositPool.sol";
import { IRocketStorage } from "../src/interfaces/IRocketStorage.sol";
import { IRocketTokenRETH } from "../src/interfaces/IRocketTokenRETH.sol";
import { Test } from "forge-std/Test.sol";

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title FirstfruitsForkTest
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  A mainnet fork test suite validating the assumptions the unit-test mocks
  encode against the real Rocket Pool and CreateX deployments: the deposit
  pool's fee and minimum deposit, rETH's floor-division value math, the
  2300-gas `transfer` payout of `burn` against the vault's `receive`, real
  token transfers, and CREATE3 deployment through the CreateX factory.

  Every test skips unless `MAINNET_RPC_URL` is set (an ordinary mainnet RPC
  suffices to fork the latest block; pinning `MAINNET_FORK_BLOCK` to an older
  block requires an archive node). Tests also skip when live protocol state
  cannot support them: a deposit pool at capacity, or too little liquid
  collateral to honour burns. Exchange-rate movement is simulated the way it
  really happens: by writing an oDAO-style balance submission into Rocket
  Pool's eternal storage, so the full patron lifecycle runs against the real
  protocol end to end.

  @custom:date July 24th, 2026.
*/
contract FirstfruitsForkTest is
  Test {

  /// The Rocket Pool eternal storage contract on Ethereum mainnet.
  address internal constant ROCKET_STORAGE =
    0x1d8f8f00cfa6758d7bE78336684788Fb0ee0Fa46;

  /// The CreateX factory on Ethereum mainnet.
  address internal constant CREATEX =
    0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed;

  /// An arbitrary unguarded salt for exercising CREATE3 deployment.
  bytes32 internal constant FORK_SALT = keccak256("firstfruits.fork.test");

  /// The mainnet RPC URL fork tests run against; empty skips the suite.
  string internal forkUrl;

  /// The vault under test, deployed against the real Rocket Pool.
  Firstfruits internal ff;

  /// The real rETH token, resolved through the real RocketStorage.
  IRocketTokenRETH internal reth;

  /// The real Rocket Pool deposit pool.
  IRocketDepositPool internal pool;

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

  /// Skip the test unless a mainnet fork RPC is configured.
  modifier onlyForked () {
    vm.skip(bytes(forkUrl).length == 0);
    _;
  }

  /// Fork mainnet, deploy the vault, create a cause, and fund the patron.
  function setUp () public {
    forkUrl = vm.envOr("MAINNET_RPC_URL", string(""));
    if (bytes(forkUrl).length == 0) {
      return;
    }
    string memory _forkBlock = vm.envOr("MAINNET_FORK_BLOCK", string(""));
    if (bytes(_forkBlock).length == 0) {
      vm.createSelectFork(forkUrl);
    } else {
      vm.createSelectFork(forkUrl, vm.parseUint(_forkBlock));
    }
    ff = new Firstfruits(ROCKET_STORAGE, vaultOwner);
    reth = ff.rETH();
    pool = IRocketDepositPool(ff.rocketDepositPool());
    waterCause = ff.createCause(waterOwner, waterOrg, "Clean Water");
    orphanCause = ff.createCause(orphanOwner, orphanOrg, "Orphan Care");

    /*
      Deterministic test addresses exist on the real chain, and well-known
      ones carry real state: `alice` bears an EIP-7702 delegation to a
      sweeper that forwards away any Ether she receives. Strip code and
      reset balances so every actor behaves like a clean account.
    */
    vm.etch(alice, hex"");
    vm.etch(bob, hex"");
    vm.etch(vaultOwner, hex"");
    vm.etch(waterOwner, hex"");
    vm.etch(waterOrg, hex"");
    vm.etch(orphanOwner, hex"");
    vm.etch(orphanOrg, hex"");
    vm.deal(alice, 100 ether);
    vm.deal(bob, 100 ether);
    vm.deal(waterOrg, 0);
    vm.deal(orphanOrg, 0);
  }

  /**
    Simulate real staking rewards arriving: raise Rocket Pool's total Ether
    balance by a share of itself, written into eternal storage exactly as an
    oDAO balance submission would be. The rETH:Ether exchange rate rises in
    response, since the rETH supply is unchanged.

    @param _bps The balance increase in basis points.
  */
  function _accrueYield (
    uint256 _bps
  ) internal {
    IRocketStorage _rocketStorage = IRocketStorage(ROCKET_STORAGE);
    address _networkBalances =
      _rocketStorage.getAddress(
        keccak256("contract.addressrocketNetworkBalances")
      );
    bytes32 _key = keccak256("network.balance.total");
    uint256 _total = _rocketStorage.getUint(_key);
    uint256 _newTotal = _total * (10_000 + _bps) / 10_000;
    vm.prank(_networkBalances);
    _rocketStorage.setUint(_key, _newTotal);

    /*
      A submission raises claims without conjuring liquid Ether on a fork,
      so give the rETH contract the backing the rewards imply; otherwise
      burns depend on whatever collateral mainnet happens to hold, which at
      times is literally zero.
    */
    vm.deal(address(reth), address(reth).balance + (_newTotal - _total));
  }

  /// Staking through the real deposit pool mints fee-net, fully-backed rETH.
  function test_fork_depositMintsRealReth () public onlyForked {
    vm.skip(pool.getMaximumDepositAmount() < 10 ether);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    (uint256 _rethBalance, uint256 _principalEther, ) = ff.patrons(alice);
    assertGt(_rethBalance, 0);
    assertLe(_principalEther, 10 ether, "principal is net of the deposit fee");
    assertGe(_principalEther, 9.9 ether, "the deposit fee stays below 1%");
    assertEq(ff.withdrawableEther(alice), _principalEther);
    assertEq(reth.balanceOf(address(ff)), ff.totalPatronReth());
    (, uint256 _pendingEther) = ff.pendingYield(alice);
    assertLe(_pendingEther, 2, "no phantom yield beyond rounding dust");
  }

  /// The real deposit pool rejects deposits below its minimum (0.01 Ether).
  function test_fork_depositBelowMinimumReverts () public onlyForked {
    vm.prank(alice);
    vm.expectRevert();
    ff.deposit{ value: 0.001 ether }();
  }

  /**
    A full withdrawal burns real rETH, whose 2300-gas `transfer` payout must fit
    the vault's `receive`, and returns exactly the principal.
  */
  function test_fork_withdrawRoundTripsThroughRealBurn () public onlyForked {
    vm.skip(pool.getMaximumDepositAmount() < 10 ether);
    vm.prank(alice);
    ff.deposit{ value: 10 ether }();
    (, uint256 _principalEther, ) = ff.patrons(alice);
    vm.skip(reth.getTotalCollateral() < _principalEther);
    uint256 _balanceBefore = alice.balance;
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    uint256 _got = alice.balance - _balanceBefore;
    assertApproxEqAbs(_got, _principalEther, 2, "principal round-trips");
    assertGe(_got, _principalEther, "rounding never shorts the patron");
    (uint256 _rethBalance, uint256 _principalAfter, ) = ff.patrons(alice);
    assertEq(_rethBalance, 0);
    assertEq(_principalAfter, 0);
  }

  /// Real rETH can be pulled in and paid back out without burning.
  function test_fork_depositRethRoundTrip () public onlyForked {
    vm.skip(pool.getMaximumDepositAmount() < 10 ether);
    vm.startPrank(alice);
    ff.deposit{ value: 10 ether }();
    ff.withdrawReth(type(uint256).max);
    uint256 _held = reth.balanceOf(alice);
    assertGt(_held, 0);
    reth.approve(address(ff), _held);
    ff.depositReth(_held);
    vm.stopPrank();
    (uint256 _rethBalance, uint256 _principalEther, ) = ff.patrons(alice);
    assertEq(_rethBalance, _held);
    assertEq(_principalEther, reth.getEthValue(_held));
  }

  /// A direct rETH donation sweeps to a cause and claims as real Ether.
  function test_fork_donationSweepAndClaimEther () public onlyForked {
    vm.skip(pool.getMaximumDepositAmount() < 10 ether);
    vm.startPrank(alice);
    ff.deposit{ value: 10 ether }();
    ff.withdrawReth(type(uint256).max);
    uint256 _donation = reth.balanceOf(alice) / 2;
    reth.transfer(address(ff), _donation);
    vm.stopPrank();
    assertEq(ff.surplusReth(), _donation);
    vm.prank(vaultOwner);
    ff.sweepSurplus(waterCause);
    vm.skip(reth.getTotalCollateral() < reth.getEthValue(_donation));
    vm.prank(waterOrg);
    ff.claimEther(waterCause);
    assertApproxEqAbs(waterOrg.balance, reth.getEthValue(_donation), 2);
  }

  /// The vault deploys through the real CreateX factory and wires itself up.
  function test_fork_createXDeployment () public onlyForked {
    address _deployed =
      ICreateX(CREATEX).deployCreate3(
        FORK_SALT,
        abi.encodePacked(
          type(Firstfruits).creationCode, abi.encode(
            ROCKET_STORAGE, vaultOwner
          )
        )
      );
    assertGt(_deployed.code.length, 0);
    Firstfruits _vault = Firstfruits(payable(_deployed));
    assertEq(address(_vault.rETH()), address(reth));
    assertEq(_vault.owner(), vaultOwner);
  }

  /**
    The full patron lifecycle against the real protocol: two patrons stake, real
    yield accrues via a simulated oDAO balance submission, harvests split it
    across causes and the bank, causes claim in both forms, banked yield is
    reclaimed, and both patrons exit with exactly their principal.
  */
  function test_fork_fullLifecycle () public onlyForked {
    vm.skip(pool.getMaximumDepositAmount() < 20 ether);

    // Alice stakes split 50/50 across both causes; bob stakes undesignated.
    Firstfruits.Allocation[] memory _splits = new Firstfruits.Allocation[](2);
    _splits[0] = Firstfruits.Allocation(waterCause, 5000);
    _splits[1] = Firstfruits.Allocation(orphanCause, 5000);
    vm.prank(alice);
    ff.depositAndDesignate{ value: 10 ether }(_splits);
    vm.prank(bob);
    ff.deposit{ value: 10 ether }();
    (, uint256 _alicePrincipal, ) = ff.patrons(alice);
    (, uint256 _bobPrincipal, ) = ff.patrons(bob);

    // Real staking rewards arrive; the true exchange rate advances.
    uint256 _rateBefore = reth.getExchangeRate();
    _accrueYield(200);
    assertGt(reth.getExchangeRate(), _rateBefore, "the real rate advanced");
    vm.skip(reth.getTotalCollateral() < 25 ether);

    // Permissionless harvests split the yield per designation.
    ff.harvest(alice);
    ff.harvest(bob);
    (, , , , , uint256 _waterClaimable, ) = ff.causes(waterCause);
    (, , , , , uint256 _orphanClaimable, ) = ff.causes(orphanCause);
    (, , uint256 _bobBank) = ff.patrons(bob);
    assertGt(_waterClaimable, 0);
    assertEq(_waterClaimable, _orphanClaimable, "an even split");
    assertGt(_bobBank, 0, "undesignated yield banks");

    // Causes claim their yield: water as Ether, orphan as rETH.
    vm.prank(waterOrg);
    ff.claimEther(waterCause);
    assertApproxEqAbs(waterOrg.balance, reth.getEthValue(_waterClaimable), 2);
    ff.claimReth(orphanCause);
    assertEq(reth.balanceOf(orphanOrg), _orphanClaimable);

    // Bob reclaims his banked yield as Ether.
    uint256 _bobBefore = bob.balance;
    vm.prank(bob);
    ff.withdrawBank(type(uint256).max);
    assertApproxEqAbs(bob.balance - _bobBefore, reth.getEthValue(_bobBank), 2);

    // Both patrons exit with exactly their principal.
    _bobBefore = bob.balance;
    uint256 _aliceBefore = alice.balance;
    vm.prank(alice);
    ff.withdraw(type(uint256).max);
    vm.prank(bob);
    ff.withdraw(type(uint256).max);
    assertApproxEqAbs(alice.balance - _aliceBefore, _alicePrincipal, 2);
    assertGe(alice.balance - _aliceBefore, _alicePrincipal);
    assertApproxEqAbs(bob.balance - _bobBefore, _bobPrincipal, 2);
    assertGe(bob.balance - _bobBefore, _bobPrincipal);

    // Nothing owed to patrons remains; the vault stays exactly solvent.
    assertEq(ff.totalPatronReth(), 0);
    assertEq(ff.totalPrincipalEther(), 0);
    assertEq(
      reth.balanceOf(address(ff)),
      ff.totalBankedReth() + ff.totalClaimableReth(),
      "vault rETH equals what it owes"
    );
  }
}

