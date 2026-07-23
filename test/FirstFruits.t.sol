// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

import {FirstFruits} from "../contracts/FirstFruits.sol";
import {MockRocketStorage, MockRETH, MockRocketDepositPool} from "./mocks/MockRocketPool.sol";

contract FirstFruitsTest is Test {
    MockRocketStorage internal rocketStorage;
    MockRETH internal reth;
    MockRocketDepositPool internal pool;
    FirstFruits internal ff;

    address internal vaultOwner = makeAddr("vaultOwner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal waterOwner = makeAddr("waterOwner");
    address internal waterOrg = makeAddr("waterOrg");
    address internal orphanOwner = makeAddr("orphanOwner");
    address internal orphanOrg = makeAddr("orphanOrg");

    uint256 internal waterCause;
    uint256 internal orphanCause;

    function setUp() public {
        rocketStorage = new MockRocketStorage();
        reth = new MockRETH();
        pool = new MockRocketDepositPool(reth);
        rocketStorage.setAddress(keccak256("contract.addressrocketTokenRETH"), address(reth));
        rocketStorage.setAddress(keccak256("contract.addressrocketDepositPool"), address(pool));

        ff = new FirstFruits(address(rocketStorage), vaultOwner);

        // Cause creation is permissionless — anyone can call it.
        waterCause = ff.createCause(waterOwner, waterOrg, "Clean Water");
        orphanCause = ff.createCause(orphanOwner, orphanOrg, "Orphan Care");

        vm.deal(alice, 1_000 ether);
        vm.deal(bob, 1_000 ether);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    /// @dev Raise (or lower) the rETH exchange rate, and make sure the mock
    ///      rETH contract holds enough ETH to honour redemptions at it.
    function _setRate(uint256 newRate) internal {
        reth.setRate(newRate);
        vm.deal(address(reth), 1_000_000 ether);
    }

    /// @dev The vault must always hold exactly the rETH it owes.
    function _assertSolvent() internal view {
        assertEq(
            reth.balanceOf(address(ff)),
            ff.totalPatronReth() + ff.totalBankedReth() + ff.totalClaimableReth(),
            "vault rETH != owed rETH"
        );
    }

    function _patron(address who)
        internal
        view
        returns (uint256 rethBalance, uint256 principalEth, uint256 bankedReth)
    {
        return ff.patrons(who);
    }

    function _bank(address who) internal view returns (uint256 bankedReth) {
        (,, bankedReth) = ff.patrons(who);
    }

    function _claimable(uint256 causeId) internal view returns (uint256 claimable) {
        (,,,,, claimable,) = ff.causes(causeId);
    }

    function _splits1(uint256 causeId, uint256 bps) internal pure returns (FirstFruits.Allocation[] memory s) {
        s = new FirstFruits.Allocation[](1);
        s[0] = FirstFruits.Allocation(causeId, bps);
    }

    function _splits2(uint256 causeIdA, uint256 bpsA, uint256 causeIdB, uint256 bpsB)
        internal
        pure
        returns (FirstFruits.Allocation[] memory s)
    {
        s = new FirstFruits.Allocation[](2);
        s[0] = FirstFruits.Allocation(causeIdA, bpsA);
        s[1] = FirstFruits.Allocation(causeIdB, bpsB);
    }

    function _empty() internal pure returns (FirstFruits.Allocation[] memory s) {
        s = new FirstFruits.Allocation[](0);
    }

    // ------------------------------------------------------------------
    // Construction
    // ------------------------------------------------------------------

    function test_constructor() public view {
        assertEq(address(ff.rETH()), address(reth));
        assertEq(ff.rocketDepositPool(), address(pool));
        assertEq(ff.owner(), vaultOwner);
        assertEq(ff.MAX_ALLOCATIONS(), 32);
    }

    function test_constructor_revertsOnZeroStorage() public {
        vm.expectRevert(FirstFruits.ZeroAddress.selector);
        new FirstFruits(address(0), vaultOwner);
    }

    // ------------------------------------------------------------------
    // Causes
    // ------------------------------------------------------------------

    function test_createCause_permissionless() public {
        vm.prank(alice); // no role needed
        uint256 id = ff.createCause(alice, bob, "Food Bank");
        assertEq(id, 3);
        assertEq(ff.nextCauseId(), 4);

        (address cOwner, address cPending, address cRecipient, bool cActive, string memory cName,,) = ff.causes(id);
        assertEq(cOwner, alice);
        assertEq(cPending, address(0));
        assertEq(cRecipient, bob);
        assertTrue(cActive);
        assertEq(cName, "Food Bank");
    }

    function test_createCause_revertsOnZeroAddresses() public {
        vm.expectRevert(FirstFruits.ZeroAddress.selector);
        ff.createCause(address(0), bob, "x");
        vm.expectRevert(FirstFruits.ZeroAddress.selector);
        ff.createCause(alice, address(0), "x");
    }

    function test_causeAdmin_onlyCauseOwner() public {
        vm.prank(alice);
        vm.expectRevert(FirstFruits.NotCauseOwner.selector);
        ff.setCauseRecipient(waterCause, alice);

        vm.prank(alice);
        vm.expectRevert(FirstFruits.NotCauseOwner.selector);
        ff.setCauseActive(waterCause, false);

        vm.prank(alice);
        vm.expectRevert(FirstFruits.NotCauseOwner.selector);
        ff.transferCauseOwnership(waterCause, alice);

        // The vault owner has no special power over causes either.
        vm.prank(vaultOwner);
        vm.expectRevert(FirstFruits.NotCauseOwner.selector);
        ff.setCauseActive(waterCause, false);

        vm.startPrank(waterOwner);
        ff.setCauseRecipient(waterCause, alice);
        ff.setCauseActive(waterCause, false);
        vm.stopPrank();

        (,, address cRecipient, bool cActive,,,) = ff.causes(waterCause);
        assertEq(cRecipient, alice);
        assertFalse(cActive);
    }

    function test_causeOwnership_twoStep() public {
        vm.prank(waterOwner);
        ff.transferCauseOwnership(waterCause, alice);

        // Still the old owner until accepted.
        (address cOwner, address cPending,,,,,) = ff.causes(waterCause);
        assertEq(cOwner, waterOwner);
        assertEq(cPending, alice);

        vm.prank(bob);
        vm.expectRevert(FirstFruits.NotPendingCauseOwner.selector);
        ff.acceptCauseOwnership(waterCause);

        vm.prank(alice);
        ff.acceptCauseOwnership(waterCause);
        (cOwner, cPending,,,,,) = ff.causes(waterCause);
        assertEq(cOwner, alice);
        assertEq(cPending, address(0));

        // Old owner has lost control.
        vm.prank(waterOwner);
        vm.expectRevert(FirstFruits.NotCauseOwner.selector);
        ff.setCauseActive(waterCause, false);
    }

    // ------------------------------------------------------------------
    // Deposits
    // ------------------------------------------------------------------

    function test_deposit_undesignated() public {
        vm.prank(alice);
        ff.deposit{value: 10 ether}();

        (uint256 rethBalance, uint256 principalEth, uint256 bankedReth) = _patron(alice);
        assertEq(rethBalance, 10 ether, "1:1 rate mints 1:1");
        assertEq(principalEth, 10 ether);
        assertEq(bankedReth, 0);
        assertEq(ff.allocationsOf(alice).length, 0, "no designation");
        assertEq(ff.withdrawableEth(alice), 10 ether);
        _assertSolvent();
    }

    function test_deposit_zeroReverts() public {
        vm.prank(alice);
        vm.expectRevert(FirstFruits.ZeroAmount.selector);
        ff.deposit{value: 0}();
    }

    function test_depositAndDesignate() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits2(waterCause, 3000, orphanCause, 7000));

        FirstFruits.Allocation[] memory a = ff.allocationsOf(alice);
        assertEq(a.length, 2);
        assertEq(a[0].causeId, waterCause);
        assertEq(a[0].bps, 3000);
        assertEq(a[1].causeId, orphanCause);
        assertEq(a[1].bps, 7000);

        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(rethBalance, 10 ether);
        assertEq(principalEth, 10 ether);
        _assertSolvent();
    }

    function test_deposit_principalIsNetOfDepositFee() public {
        pool.setDepositFee(5e14); // 0.05%, current Rocket Pool mainnet fee

        vm.prank(alice);
        ff.deposit{value: 10 ether}();

        uint256 expectedNet = 10 ether - (10 ether * 5e14 / 1e18);
        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(rethBalance, expectedNet);
        assertEq(principalEth, expectedNet, "patron bears the deposit fee at entry");
        _assertSolvent();
    }

    function test_depositReth_andDesignateVariant() public {
        reth.mint(alice, 8 ether);
        vm.startPrank(alice);
        reth.approve(address(ff), 8 ether);
        ff.depositReth(3 ether);
        ff.depositRethAndDesignate(5 ether, _splits1(orphanCause, 10_000));
        vm.stopPrank();

        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(rethBalance, 8 ether);
        assertEq(principalEth, 8 ether);
        assertEq(ff.allocationsOf(alice).length, 1);
        _assertSolvent();
    }

    function test_deposit_keepsDesignationAndBank() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 5000));

        _setRate(1.1e18);

        // Plain deposit: settles yield (50% water / 50% bank) but must not
        // apply anything extra to the bank.
        vm.prank(alice);
        ff.deposit{value: 5 ether}();

        uint256 excess = 909090909090909090; // 1 ETH of yield in rETH at 1.1
        assertEq(_claimable(waterCause), excess * 5000 / 10_000);
        assertEq(_bank(alice), excess - excess * 5000 / 10_000);
        assertEq(ff.allocationsOf(alice).length, 1, "designation kept");

        (, uint256 principalEth,) = _patron(alice);
        assertApproxEqAbs(principalEth, 15 ether, 2);
        _assertSolvent();
    }

    // ------------------------------------------------------------------
    // Designation validation
    // ------------------------------------------------------------------

    function test_designate_validation() public {
        // Too many entries.
        FirstFruits.Allocation[] memory tooMany = new FirstFruits.Allocation[](33);
        for (uint256 i = 0; i < 33; ++i) {
            tooMany[i] = FirstFruits.Allocation(i + 1, 1);
        }
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.TooManyAllocations.selector, 33));
        ff.designate(tooMany);

        // Unsorted / duplicate cause ids.
        vm.prank(alice);
        vm.expectRevert(FirstFruits.UnsortedAllocations.selector);
        ff.designate(_splits2(orphanCause, 100, waterCause, 100));

        vm.prank(alice);
        vm.expectRevert(FirstFruits.UnsortedAllocations.selector);
        ff.designate(_splits2(waterCause, 100, waterCause, 100));

        // Zero bps.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.ZeroBps.selector, waterCause));
        ff.designate(_splits1(waterCause, 0));

        // Over 100% in total.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.TotalBpsExceeded.selector, 10_001));
        ff.designate(_splits2(waterCause, 5000, orphanCause, 5001));

        // Unknown and inactive causes.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.UnknownCause.selector, 99));
        ff.designate(_splits1(99, 100));

        vm.prank(waterOwner);
        ff.setCauseActive(waterCause, false);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.InactiveCause.selector, waterCause));
        ff.designate(_splits1(waterCause, 100));
    }

    function test_designate_maxEntriesAccepted() public {
        // 32 causes, all designated at once.
        FirstFruits.Allocation[] memory splits = new FirstFruits.Allocation[](32);
        for (uint256 i = 0; i < 32; ++i) {
            uint256 id = ff.createCause(alice, alice, "many");
            splits[i] = FirstFruits.Allocation(id, 100);
        }
        vm.prank(alice);
        ff.designate(splits);
        assertEq(ff.allocationsOf(alice).length, 32);
    }

    // ------------------------------------------------------------------
    // Harvest & splits
    // ------------------------------------------------------------------

    function test_harvest_splitsAcrossCauses_dustBanks() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits2(waterCause, 3300, orphanCause, 6700));

        _setRate(1.1e18);

        vm.prank(bob); // permissionless
        uint256 skimmed = ff.harvest(alice);
        assertEq(skimmed, 909090909090909090);

        uint256 waterShare = skimmed * 3300 / 10_000;
        uint256 orphanShare = skimmed * 6700 / 10_000;
        assertEq(_claimable(waterCause), waterShare);
        assertEq(_claimable(orphanCause), orphanShare);
        assertEq(_bank(alice), skimmed - waterShare - orphanShare, "floor dust is banked");
        assertGt(_bank(alice), 0);

        // Principal untouched and still fully backed.
        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(principalEth, 10 ether);
        assertGe(reth.getEthValue(rethBalance), 10 ether);
        _assertSolvent();
    }

    function test_harvest_undesignatedBanksEverything() public {
        vm.prank(alice);
        ff.deposit{value: 10 ether}();

        _setRate(1.1e18);
        uint256 skimmed = ff.harvest(alice);

        assertEq(_bank(alice), skimmed);
        assertEq(ff.totalBankedReth(), skimmed);
        assertEq(ff.totalClaimableReth(), 0);
        assertApproxEqAbs(reth.getEthValue(skimmed), 1 ether, 2);

        (uint256 pendingReth,) = ff.pendingYield(alice);
        assertEq(pendingReth, 0, "nothing left pending after harvest");
        _assertSolvent();
    }

    function test_harvest_underwaterIsNoop() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));

        _setRate(0.9e18); // slashing event

        assertEq(ff.harvest(alice), 0);
        (, uint256 principalEth,) = _patron(alice);
        assertEq(principalEth, 10 ether, "principal claim unchanged");
        assertEq(ff.withdrawableEth(alice), 9 ether, "but withdrawable is capped by real value");
        _assertSolvent();
    }

    function test_harvest_noPositionReverts() public {
        vm.expectRevert(FirstFruits.NoPosition.selector);
        ff.harvest(alice);
    }

    function test_harvestMany() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));
        vm.prank(bob);
        ff.deposit{value: 30 ether}(); // undesignated

        _setRate(1.2e18);

        address[] memory list = new address[](3);
        list[0] = alice;
        list[1] = bob;
        list[2] = makeAddr("nobody"); // silently skipped
        ff.harvestMany(list);

        assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 2 ether, 2);
        assertApproxEqAbs(reth.getEthValue(_bank(bob)), 6 ether, 2);
        _assertSolvent();
    }

    // ------------------------------------------------------------------
    // Designation semantics: settling and the bank
    // ------------------------------------------------------------------

    /// @dev The exact scenario from the spec: 10% to A while 90% banks, then
    ///      redesignate 50/50 — the bank drains into the new split.
    function test_designate_userExample() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 1000)); // 10% A

        _setRate(1.1e18); // ~1 ETH of yield accrues
        ff.harvest(alice);

        uint256 excess = 909090909090909090;
        uint256 waterFirst = excess * 1000 / 10_000;
        uint256 banked = excess - waterFirst;
        assertEq(_claimable(waterCause), waterFirst, "A got its 10%");
        assertEq(_bank(alice), banked, "90% banked");

        // Redesignate 50% A / 50% B: the whole bank goes out per the new split.
        vm.prank(alice);
        ff.designate(_splits2(waterCause, 5000, orphanCause, 5000));

        uint256 half = banked * 5000 / 10_000;
        assertEq(_claimable(waterCause), waterFirst + half);
        assertEq(_claimable(orphanCause), half);
        assertLe(_bank(alice), 1, "bank drained (odd-wei dust may remain)");
        _assertSolvent();
    }

    /// @dev A split summing to <100% takes only its share of the bank.
    function test_designate_partialSplitAppliesOnce() public {
        vm.prank(alice);
        ff.deposit{value: 50 ether}(); // undesignated

        _setRate(1.2e18); // 10 ETH of yield
        ff.harvest(alice);
        uint256 banked = _bank(alice);
        assertApproxEqAbs(reth.getEthValue(banked), 10 ether, 2);

        // Designate 25% A / 25% B: each gets a quarter of the bank; half stays.
        vm.prank(alice);
        ff.designate(_splits2(waterCause, 2500, orphanCause, 2500));

        uint256 quarter = banked * 2500 / 10_000;
        assertEq(_claimable(waterCause), quarter);
        assertEq(_claimable(orphanCause), quarter);
        assertEq(_bank(alice), banked - 2 * quarter);
        assertApproxEqAbs(reth.getEthValue(_bank(alice)), 5 ether, 2);

        // Re-designating the same split applies it once more to what remains.
        vm.prank(alice);
        ff.designate(_splits2(waterCause, 2500, orphanCause, 2500));
        assertApproxEqAbs(reth.getEthValue(_bank(alice)), 2.5 ether, 2);
        _assertSolvent();
    }

    function test_designate_emptyReturnsToUndesignated() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));

        _setRate(1.1e18);

        // Designating empty settles the accrued yield to water (old split)…
        vm.prank(alice);
        ff.designate(_empty());
        assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2);
        assertEq(ff.allocationsOf(alice).length, 0);

        // …and everything after that banks.
        _setRate(1.2e18);
        ff.harvest(alice);
        assertGt(_bank(alice), 0);
        assertEq(_claimable(orphanCause), 0);
        _assertSolvent();
    }

    function test_designate_settlesUnderOldSplitsFirst() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));

        _setRate(1.1e18); // ~1 ETH accrues under the water designation

        vm.prank(alice);
        ff.designate(_splits1(orphanCause, 10_000));

        assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2, "old cause keeps what accrued");
        assertEq(_claimable(orphanCause), 0);
        assertEq(_bank(alice), 0, "100% split banks nothing");

        _setRate(1.2e18); // next tranche accrues to the new cause
        ff.harvest(alice);
        assertApproxEqAbs(reth.getEthValue(_claimable(orphanCause)), uint256(10 ether) * 1e17 / 11e17, 3);
        _assertSolvent();
    }

    function test_designate_beforeAnyDeposit() public {
        vm.prank(alice);
        ff.designate(_splits1(waterCause, 10_000));
        assertEq(ff.allocationsOf(alice).length, 1);

        vm.prank(alice);
        ff.deposit{value: 10 ether}();
        _setRate(1.1e18);
        ff.harvest(alice);
        assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2);
        _assertSolvent();
    }

    function test_designate_withBankOnlyPosition() public {
        vm.prank(alice);
        ff.deposit{value: 10 ether}();
        _setRate(1.1e18);

        // Full principal exit banks the pending yield on the way out.
        vm.prank(alice);
        ff.withdraw(type(uint256).max);
        (uint256 rethBalance, uint256 principalEth, uint256 bankedReth) = _patron(alice);
        assertEq(rethBalance, 0);
        assertEq(principalEth, 0);
        assertGt(bankedReth, 0);

        // With no principal left, designating still directs the bank.
        vm.prank(alice);
        ff.designate(_splits1(orphanCause, 10_000));
        assertEq(_claimable(orphanCause), bankedReth);
        assertEq(_bank(alice), 0);
        _assertSolvent();
    }

    // ------------------------------------------------------------------
    // Principal withdrawals
    // ------------------------------------------------------------------

    function test_withdraw_fullReturnsExactlyPrincipal() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));

        _setRate(1.1e18);

        // No explicit harvest: withdraw must settle yield first.
        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        ff.withdraw(type(uint256).max);

        assertApproxEqAbs(alice.balance - balanceBefore, 10 ether, 2, "principal back, not the yield");
        assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2, "yield settled to cause");

        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(rethBalance, 0);
        assertEq(principalEth, 0);
        assertEq(ff.totalPatronReth(), 0);
        assertEq(ff.totalPrincipalEth(), 0);
        _assertSolvent();
    }

    function test_withdraw_partial() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));

        _setRate(1.1e18);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        ff.withdraw(4 ether);

        assertApproxEqAbs(alice.balance - balanceBefore, 4 ether, 2);
        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(principalEth, 6 ether);
        assertGe(reth.getEthValue(rethBalance), 6 ether, "remaining principal still fully backed");
        assertEq(ff.withdrawableEth(alice), 6 ether);
        _assertSolvent();
    }

    function test_withdraw_reverts() public {
        vm.prank(alice);
        vm.expectRevert(FirstFruits.NoPosition.selector);
        ff.withdraw(1 ether);

        vm.prank(alice);
        ff.deposit{value: 10 ether}();

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.ExceedsWithdrawable.selector, 11 ether, 10 ether));
        ff.withdraw(11 ether);

        vm.prank(alice);
        vm.expectRevert(FirstFruits.ZeroAmount.selector);
        ff.withdraw(0);
    }

    function test_withdraw_underwaterCappedAtValue() public {
        vm.prank(alice);
        ff.deposit{value: 10 ether}();

        _setRate(0.9e18);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.ExceedsWithdrawable.selector, 10 ether, 9 ether));
        ff.withdraw(10 ether);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        ff.withdraw(type(uint256).max);

        assertApproxEqAbs(alice.balance - balanceBefore, 9 ether, 2, "loss is the patron's, not socialised");
        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(rethBalance, 0);
        assertEq(principalEth, 0, "no residual phantom principal");
        _assertSolvent();
    }

    function test_withdrawReth() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));

        _setRate(1.1e18);

        vm.prank(alice);
        ff.withdrawReth(type(uint256).max);

        assertApproxEqAbs(reth.getEthValue(reth.balanceOf(alice)), 10 ether, 2);
        assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), 1 ether, 2);
        (uint256 rethBalance, uint256 principalEth,) = _patron(alice);
        assertEq(rethBalance, 0);
        assertEq(principalEth, 0);
        _assertSolvent();
    }

    function test_withdrawReth_worksWhenBurnIsIlliquid() public {
        vm.prank(alice);
        ff.deposit{value: 10 ether}();

        // Rocket Pool has no liquid ETH: burns revert...
        vm.deal(address(reth), 0);
        vm.prank(alice);
        vm.expectRevert();
        ff.withdraw(type(uint256).max);

        // ...but the rETH escape hatch still works.
        vm.prank(alice);
        ff.withdrawReth(type(uint256).max);
        assertEq(reth.balanceOf(alice), 10 ether);
        _assertSolvent();
    }

    // ------------------------------------------------------------------
    // The bank
    // ------------------------------------------------------------------

    function test_withdrawBank_asEth() public {
        vm.prank(alice);
        ff.deposit{value: 50 ether}(); // undesignated

        _setRate(1.2e18); // 10 ETH of yield, unharvested

        // withdrawBank settles pending yield first, so no prior harvest needed.
        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        ff.withdrawBank(type(uint256).max);

        assertApproxEqAbs(alice.balance - balanceBefore, 10 ether, 2, "reclaimed the yield");
        assertEq(_bank(alice), 0);
        assertEq(ff.totalBankedReth(), 0);
        assertEq(ff.withdrawableEth(alice), 50 ether, "principal untouched");
        _assertSolvent();
    }

    function test_withdrawBank_partialAndReth() public {
        vm.prank(alice);
        ff.deposit{value: 50 ether}();
        _setRate(1.2e18);
        ff.harvest(alice);
        uint256 banked = _bank(alice);

        vm.prank(alice);
        ff.withdrawBankReth(banked / 2);
        assertEq(reth.balanceOf(alice), banked / 2);
        assertEq(_bank(alice), banked - banked / 2);

        vm.prank(alice);
        ff.withdrawBank(type(uint256).max);
        assertEq(_bank(alice), 0);
        _assertSolvent();
    }

    function test_withdrawBank_reverts() public {
        vm.prank(alice);
        vm.expectRevert(FirstFruits.ZeroAmount.selector);
        ff.withdrawBank(type(uint256).max); // empty bank

        vm.prank(alice);
        ff.deposit{value: 10 ether}();
        _setRate(1.1e18);
        ff.harvest(alice);
        uint256 banked = _bank(alice);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FirstFruits.ExceedsWithdrawable.selector, banked + 1, banked));
        ff.withdrawBank(banked + 1);
    }

    function test_bank_appreciatesWhileParked() public {
        vm.prank(alice);
        ff.deposit{value: 50 ether}();
        _setRate(1.2e18);
        ff.harvest(alice);
        assertApproxEqAbs(reth.getEthValue(_bank(alice)), 10 ether, 2);

        // Exit the principal so only the bank remains…
        vm.prank(alice);
        ff.withdraw(type(uint256).max);
        vm.deal(alice, 0);

        // …the bank is rETH-denominated: it keeps growing while parked.
        _setRate(1.5e18);
        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        ff.withdrawBank(type(uint256).max);
        assertApproxEqAbs(alice.balance - balanceBefore, 12.5 ether, 2, "banked 10 ETH grew to 12.5");
        _assertSolvent();
    }

    // ------------------------------------------------------------------
    // Claims
    // ------------------------------------------------------------------

    function test_claimReth() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));
        _setRate(1.1e18);
        ff.harvest(alice);

        uint256 claimable = _claimable(waterCause);
        vm.prank(bob); // permissionless — but funds go to the recipient
        ff.claimReth(waterCause);

        assertEq(reth.balanceOf(waterOrg), claimable);
        assertEq(_claimable(waterCause), 0);
        assertEq(ff.totalClaimableReth(), 0);
        _assertSolvent();
    }

    function test_claimEth_byRecipientOrCauseOwner() public {
        vm.prank(alice);
        ff.depositAndDesignate{value: 10 ether}(_splits1(waterCause, 10_000));
        _setRate(1.1e18);
        ff.harvest(alice);

        vm.prank(bob);
        vm.expectRevert(FirstFruits.NotCauseOwnerOrRecipient.selector);
        ff.claimEth(waterCause);

        // The cause owner may trigger it; funds still go to the recipient.
        vm.prank(waterOwner);
        ff.claimEth(waterCause);
        assertApproxEqAbs(waterOrg.balance, 1 ether, 2);
        assertEq(_claimable(waterCause), 0);

        // The recipient may too.
        _setRate(1.2e18);
        ff.harvest(alice);
        uint256 before = waterOrg.balance;
        vm.prank(waterOrg);
        ff.claimEth(waterCause);
        assertGt(waterOrg.balance, before);
        _assertSolvent();
    }

    function test_claim_nothingToClaimReverts() public {
        vm.expectRevert(FirstFruits.NothingToClaim.selector);
        ff.claimReth(waterCause);
        vm.prank(waterOrg);
        vm.expectRevert(FirstFruits.NothingToClaim.selector);
        ff.claimEth(waterCause);
    }

    // ------------------------------------------------------------------
    // Surplus & stray ETH
    // ------------------------------------------------------------------

    function test_sweepSurplus() public {
        reth.mint(address(this), 3 ether);
        reth.transfer(address(ff), 3 ether); // a direct rETH donation

        assertEq(ff.surplusReth(), 3 ether);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vm.prank(alice);
        ff.sweepSurplus(waterCause);

        vm.prank(vaultOwner);
        uint256 swept = ff.sweepSurplus(waterCause);
        assertEq(swept, 3 ether);
        assertEq(_claimable(waterCause), 3 ether);
        assertEq(ff.surplusReth(), 0);
        _assertSolvent();

        vm.prank(vaultOwner);
        vm.expectRevert(FirstFruits.NoSurplus.selector);
        ff.sweepSurplus(waterCause);
    }

    function test_surplus_excludesBankedYield() public {
        vm.prank(alice);
        ff.deposit{value: 10 ether}();
        _setRate(1.1e18);
        ff.harvest(alice); // banks ~1 ETH of yield

        assertEq(ff.surplusReth(), 0, "banked yield is owed to the patron, not surplus");
        vm.prank(vaultOwner);
        vm.expectRevert(FirstFruits.NoSurplus.selector);
        ff.sweepSurplus(waterCause);
    }

    function test_receive_rejectsStrayEth() public {
        vm.prank(alice);
        (bool ok,) = address(ff).call{value: 1 ether}("");
        assertFalse(ok, "only rETH may send ETH here");
    }

    // ------------------------------------------------------------------
    // Fuzz
    // ------------------------------------------------------------------

    /// @dev Whatever the deposit size and (upward) rate move, the patron gets
    ///      their principal back to within rounding dust, the cause gets the
    ///      yield, and the vault stays exactly solvent.
    function testFuzz_principalPreserved(uint96 amount, uint256 rateBps) public {
        uint256 depositAmount = bound(uint256(amount), 0.01 ether, 500 ether);
        uint256 newRate = 1e18 * bound(rateBps, 10_000, 20_000) / 10_000; // 1.0x..2.0x

        vm.prank(alice);
        ff.depositAndDesignate{value: depositAmount}(_splits1(waterCause, 10_000));

        _setRate(newRate);
        ff.harvest(alice);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        ff.withdraw(type(uint256).max);
        uint256 got = alice.balance - balanceBefore;

        assertApproxEqAbs(got, depositAmount, 3, "principal preserved");
        assertGe(got, depositAmount, "rounding never shorts the patron");

        uint256 expectedYield = depositAmount * newRate / 1e18 - depositAmount;
        assertApproxEqAbs(reth.getEthValue(_claimable(waterCause)), expectedYield, 3, "cause gets the yield");
        _assertSolvent();
    }

    /// @dev Split arithmetic is exact: cause shares are floor(excess*bps/1e4)
    ///      and every remaining wei is banked, whatever the split.
    function testFuzz_harvestConservation(uint96 amount, uint256 rateBps, uint256 bpsW, uint256 bpsO) public {
        uint256 depositAmount = bound(uint256(amount), 0.01 ether, 500 ether);
        uint256 newRate = 1e18 * bound(rateBps, 10_000, 20_000) / 10_000;
        bpsW = bound(bpsW, 0, 10_000);
        bpsO = bound(bpsO, 0, 10_000 - bpsW);

        // Build the designation, skipping zero-bps entries.
        uint256 count = (bpsW > 0 ? 1 : 0) + (bpsO > 0 ? 1 : 0);
        FirstFruits.Allocation[] memory splits = new FirstFruits.Allocation[](count);
        uint256 j;
        if (bpsW > 0) splits[j++] = FirstFruits.Allocation(waterCause, bpsW);
        if (bpsO > 0) splits[j] = FirstFruits.Allocation(orphanCause, bpsO);

        vm.prank(alice);
        ff.depositAndDesignate{value: depositAmount}(splits);

        _setRate(newRate);
        uint256 skimmed = ff.harvest(alice);

        uint256 waterShare = skimmed * bpsW / 10_000;
        uint256 orphanShare = skimmed * bpsO / 10_000;
        assertEq(_claimable(waterCause), waterShare, "water share exact");
        assertEq(_claimable(orphanCause), orphanShare, "orphan share exact");
        assertEq(_bank(alice), skimmed - waterShare - orphanShare, "rest banked, nothing lost");

        assertEq(ff.withdrawableEth(alice), (uint256(depositAmount)), "principal fully backed");
        _assertSolvent();
    }

    /// @dev Interleaved deposits, harvests, partial withdrawals and bank
    ///      reclaims across two patrons never break solvency or shortchange
    ///      anyone's principal.
    function testFuzz_interleaved(uint96 a, uint96 b, uint256 r1, uint256 r2) public {
        uint256 depositA = bound(uint256(a), 0.01 ether, 400 ether);
        uint256 depositB = bound(uint256(b), 0.01 ether, 400 ether);
        uint256 rate1 = 1e18 * bound(r1, 10_000, 15_000) / 10_000;
        uint256 rate2 = rate1 * bound(r2, 10_000, 15_000) / 10_000;

        vm.prank(alice);
        ff.depositAndDesignate{value: depositA}(_splits1(waterCause, 10_000));

        _setRate(rate1);

        vm.prank(bob);
        ff.deposit{value: depositB}(); // undesignated: bob's yield banks

        vm.prank(alice);
        ff.withdraw(depositA / 2);

        _setRate(rate2);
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
        assertGe(bob.balance, 1_000 ether - 2, "bob made whole (principal + banked yield)");

        assertEq(ff.totalPatronReth(), 0);
        assertEq(ff.totalPrincipalEth(), 0);
        assertEq(ff.totalBankedReth(), 0);
        _assertSolvent();
    }
}
