// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IRocketStorage} from "./interfaces/rocketpool/IRocketStorage.sol";
import {IRocketDepositPool} from "./interfaces/rocketpool/IRocketDepositPool.sol";
import {IRocketTokenRETH} from "./interfaces/rocketpool/IRocketTokenRETH.sol";

/// @title FirstFruits
/// @notice A charitable giving vault on Rocket Pool. Patrons stake ETH, which
///         is converted to rETH. Their principal (denominated in ETH) remains
///         theirs and is withdrawable at any time; staking yield is directed
///         to causes of their choosing, in percentages they choose.
///
/// @dev Accounting model. rETH does not rebase: balances are constant and the
///      rETH:ETH exchange rate rises as rewards accrue. Each patron's position
///      records the rETH held for them and their ETH-denominated principal.
///      The permissionless `harvest` skims exactly the rETH no longer needed
///      to back principal at the current rate and distributes it:
///
///        - each cause in the patron's designation receives its share in
///          basis points of the skimmed yield;
///        - the remainder (undesignated percentage, plus rounding dust) goes
///          to the patron's *bank* — yield held for the patron, in rETH so it
///          keeps appreciating, until they either direct it to causes or
///          reclaim it.
///
///      Designating applies the new split to the banked pot exactly once:
///      each newly designated cause immediately receives its basis points of
///      the bank, and whatever the split does not cover stays banked. A split
///      summing to 100% therefore drains the bank entirely. Use `deposit`
///      (not `depositAndDesignate`) to add funds without touching the bank.
///
///      Causes are permissionless: anyone may create one. Each cause has an
///      owner (manages the cause, two-step transferable) and a recipient
///      (receives claimed yield). The vault owner's only power is sweeping
///      surplus rETH (from direct donations) to a cause.
///
///      Principal is recorded as the ETH value of the rETH actually received,
///      so the Rocket Pool deposit fee (if any) is borne by the patron at
///      deposit time and the vault is always fully backed. If the exchange
///      rate ever falls (e.g. a mass-slashing event), a patron's withdrawable
///      principal is capped at the current ETH value of their rETH; losses
///      are not socialised, and the bank is not raided to cover them (the
///      patron may reclaim their bank themselves).
contract FirstFruits is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IRocketTokenRETH;

    // ---------------------------------------------------------------------
    // Types
    // ---------------------------------------------------------------------

    /// @notice One entry of a patron's yield designation.
    struct Allocation {
        uint256 causeId;
        /// @dev Share of yield in basis points (1/10_000).
        uint256 bps;
    }

    struct Patron {
        /// @dev rETH currently held for this patron (principal + unharvested yield).
        uint256 rethBalance;
        /// @dev The patron's withdrawable claim, denominated in ETH.
        uint256 principalEth;
        /// @dev Harvested but undesignated yield, in rETH. Directed to causes
        ///      on (re)designation, or reclaimable by the patron at any time.
        uint256 bankedReth;
        /// @dev Yield designation. Empty means fully undesignated: all yield
        ///      accrues to the bank. Entries are unique, ascending by causeId,
        ///      with bps summing to at most BPS_DENOMINATOR.
        Allocation[] allocations;
    }

    struct Cause {
        /// @dev Manages the cause: recipient, active flag, ownership transfer.
        address owner;
        /// @dev Next owner in a pending two-step ownership transfer.
        address pendingOwner;
        /// @dev Where claimed yield is sent.
        address recipient;
        /// @dev Inactive causes cannot appear in new designations, but keep
        ///      any yield already accrued and remain claimable.
        bool active;
        /// @dev Human-readable label, fixed at creation.
        string name;
        /// @dev Harvested yield awaiting claim, in rETH.
        uint256 claimableReth;
        /// @dev Lifetime harvested yield, in rETH (for accounting/UI).
        uint256 totalHarvestedReth;
    }

    // ---------------------------------------------------------------------
    // State
    // ---------------------------------------------------------------------

    /// @dev Rocket Pool contract addresses are resolved through RocketStorage,
    ///      as the protocol upgrades contracts by re-pointing these keys.
    bytes32 internal constant RETH_ADDRESS_KEY = keccak256("contract.addressrocketTokenRETH");
    bytes32 internal constant DEPOSIT_POOL_KEY = keccak256("contract.addressrocketDepositPool");

    /// @notice Sentinel for "my full balance" in withdraw functions.
    uint256 public constant WITHDRAW_ALL = type(uint256).max;

    /// @notice Basis-point denominator: a designation summing to this gives
    ///         100% of yield away.
    uint256 public constant BPS_DENOMINATOR = 10_000;

    /// @notice Maximum entries in a designation. Every patron operation
    ///         settles yield across the current splits before doing anything
    ///         else, so this loop must always fit comfortably in a block —
    ///         an unbounded list could brick the patron's own exits.
    uint256 public constant MAX_ALLOCATIONS = 32;

    IRocketStorage public immutable rocketStorage;
    /// @dev rETH holds user balances and is never redeployed, so it is safe to cache.
    IRocketTokenRETH public immutable rETH;

    mapping(address => Patron) public patrons;
    mapping(uint256 => Cause) public causes;
    /// @dev Cause ids are 1-based so that 0 unambiguously means "none".
    uint256 public nextCauseId = 1;

    /// @notice Sum of all patrons' rETH balances (backing principal).
    uint256 public totalPatronReth;
    /// @notice Sum of all patrons' ETH-denominated principal.
    uint256 public totalPrincipalEth;
    /// @notice Sum of all patrons' banked rETH.
    uint256 public totalBankedReth;
    /// @notice Sum of all causes' unclaimed harvested rETH.
    uint256 public totalClaimableReth;

    // ---------------------------------------------------------------------
    // Events & errors
    // ---------------------------------------------------------------------

    event CauseCreated(uint256 indexed causeId, address indexed owner, address indexed recipient, string name);
    event CauseRecipientSet(uint256 indexed causeId, address indexed recipient);
    event CauseActiveSet(uint256 indexed causeId, bool active);
    event CauseOwnershipTransferStarted(uint256 indexed causeId, address indexed owner, address indexed pendingOwner);
    event CauseOwnershipTransferred(uint256 indexed causeId, address indexed previousOwner, address indexed newOwner);

    event Deposited(address indexed patron, uint256 rethAmount, uint256 principalAdded);
    event Withdrawn(address indexed patron, uint256 ethAmount, uint256 rethBurned);
    event WithdrawnReth(address indexed patron, uint256 rethAmount, uint256 principalReduced);
    event Designated(address indexed patron, Allocation[] allocations);
    event Harvested(address indexed patron, uint256 rethAmount);
    event YieldAllocated(address indexed patron, uint256 indexed causeId, uint256 rethAmount);
    event YieldBanked(address indexed patron, uint256 rethAmount);
    event BankWithdrawn(address indexed patron, uint256 rethAmount, uint256 ethAmount);
    event BankWithdrawnReth(address indexed patron, uint256 rethAmount);

    event ClaimedReth(uint256 indexed causeId, address indexed recipient, uint256 rethAmount);
    event ClaimedEth(uint256 indexed causeId, address indexed recipient, uint256 rethBurned, uint256 ethAmount);
    event SurplusSwept(uint256 indexed causeId, uint256 rethAmount);

    error ZeroAmount();
    error ZeroAddress();
    error UnknownCause(uint256 causeId);
    error InactiveCause(uint256 causeId);
    error NotCauseOwner();
    error NotPendingCauseOwner();
    error NotCauseOwnerOrRecipient();
    error NoPosition();
    error ExceedsWithdrawable(uint256 requested, uint256 withdrawable);
    error TooManyAllocations(uint256 count);
    error UnsortedAllocations();
    error ZeroBps(uint256 causeId);
    error TotalBpsExceeded(uint256 totalBps);
    error NothingToClaim();
    error NoSurplus();
    error EthTransferFailed();
    error UnexpectedEth();

    // ---------------------------------------------------------------------
    // Construction
    // ---------------------------------------------------------------------

    constructor(address rocketStorage_, address initialOwner) Ownable(initialOwner) {
        if (rocketStorage_ == address(0)) revert ZeroAddress();
        rocketStorage = IRocketStorage(rocketStorage_);
        address reth = rocketStorage.getAddress(RETH_ADDRESS_KEY);
        if (reth == address(0)) revert ZeroAddress();
        rETH = IRocketTokenRETH(reth);
    }

    /// @dev Accept ETH only from rETH burns. Must stay within the 2300-gas
    ///      stipend, as rETH pays out with `transfer` — so no event here.
    receive() external payable {
        if (msg.sender != address(rETH)) revert UnexpectedEth();
    }

    // ---------------------------------------------------------------------
    // Patron actions: deposits
    // ---------------------------------------------------------------------

    /// @notice Stake ETH; it is converted to rETH via the Rocket Pool deposit
    ///         pool. The current designation (possibly none) is kept, and the
    ///         bank is untouched. Principal is credited as the ETH value of
    ///         the rETH received (i.e. net of Rocket Pool's deposit fee).
    function deposit() external payable nonReentrant {
        Patron storage p = patrons[msg.sender];
        if (p.rethBalance > 0) _harvest(msg.sender);
        _depositEth(p);
    }

    /// @notice Designate, then stake ETH, in one transaction. Note that
    ///         designating applies the new split to the banked pot once (see
    ///         `designate`); use `deposit` to top up without touching it.
    function depositAndDesignate(Allocation[] calldata splits) external payable nonReentrant {
        _designate(msg.sender, splits);
        _depositEth(patrons[msg.sender]);
    }

    /// @notice Stake rETH directly (requires prior approval). Useful when the
    ///         Rocket Pool deposit pool is at capacity.
    function depositReth(uint256 rethAmount) external nonReentrant {
        Patron storage p = patrons[msg.sender];
        if (p.rethBalance > 0) _harvest(msg.sender);
        _depositReth(p, rethAmount);
    }

    /// @notice Designate, then stake rETH, in one transaction.
    function depositRethAndDesignate(uint256 rethAmount, Allocation[] calldata splits) external nonReentrant {
        _designate(msg.sender, splits);
        _depositReth(patrons[msg.sender], rethAmount);
    }

    // ---------------------------------------------------------------------
    // Patron actions: designation & harvest
    // ---------------------------------------------------------------------

    /// @notice Set how future yield is split across causes, as (causeId, bps)
    ///         pairs summing to at most 100%. An empty array returns the
    ///         patron to the fully undesignated state, where all yield
    ///         accrues to their bank.
    ///
    ///         Yield accrued so far is settled under the *old* designation
    ///         first. Then the new split is applied to the banked pot exactly
    ///         once: each cause receives its bps of the bank, and the
    ///         remainder stays banked. May be called before ever depositing.
    function designate(Allocation[] calldata splits) external {
        _designate(msg.sender, splits);
    }

    /// @notice Skim a patron's accrued yield and distribute it per their
    ///         designation (remainder to their bank). Permissionless: anyone
    ///         may harvest for anyone.
    /// @return rethSkimmed The total rETH skimmed.
    function harvest(address patron) external returns (uint256 rethSkimmed) {
        if (patrons[patron].rethBalance == 0) revert NoPosition();
        return _harvest(patron);
    }

    /// @notice Harvest many patrons in one call.
    function harvestMany(address[] calldata patronList) external {
        for (uint256 i = 0; i < patronList.length; ++i) {
            if (patrons[patronList[i]].rethBalance != 0) _harvest(patronList[i]);
        }
    }

    // ---------------------------------------------------------------------
    // Patron actions: withdrawals
    // ---------------------------------------------------------------------

    /// @notice Withdraw principal as ETH by burning rETH at the current rate.
    ///         Pending yield is settled first.
    /// @param ethAmount Amount of ETH to withdraw, or `WITHDRAW_ALL` for the
    ///        full withdrawable balance.
    /// @dev Burning requires Rocket Pool to hold enough liquid ETH; if it
    ///      reverts, use `withdrawReth` instead.
    function withdraw(uint256 ethAmount) external nonReentrant {
        Patron storage p = patrons[msg.sender];
        if (p.rethBalance == 0) revert NoPosition();
        _harvest(msg.sender);

        uint256 maxEth = _withdrawableEth(p);
        if (ethAmount == WITHDRAW_ALL) ethAmount = maxEth;
        if (ethAmount == 0) revert ZeroAmount();
        if (ethAmount > maxEth) revert ExceedsWithdrawable(ethAmount, maxEth);

        // Withdrawing one's entire withdrawable balance is a full exit: burn
        // the whole rETH balance so no dust position is left behind.
        uint256 rethToBurn;
        if (ethAmount == maxEth) {
            rethToBurn = p.rethBalance;
        } else {
            rethToBurn = _rethNeededFor(ethAmount);
            if (rethToBurn > p.rethBalance) rethToBurn = p.rethBalance;
        }

        p.rethBalance -= rethToBurn;
        uint256 principalReduced = p.rethBalance == 0 ? p.principalEth : ethAmount;
        p.principalEth -= principalReduced;
        totalPatronReth -= rethToBurn;
        totalPrincipalEth -= principalReduced;

        uint256 received = _burnForEth(rethToBurn);
        emit Withdrawn(msg.sender, received, rethToBurn);
        _sendEth(msg.sender, received);
    }

    /// @notice Withdraw principal as rETH (no burn, so it works even when the
    ///         protocol has no liquid ETH). Pending yield is settled first.
    /// @param rethAmount Amount of rETH to withdraw, or `WITHDRAW_ALL` for
    ///        the full balance.
    function withdrawReth(uint256 rethAmount) external nonReentrant {
        Patron storage p = patrons[msg.sender];
        if (p.rethBalance == 0) revert NoPosition();
        _harvest(msg.sender);

        if (rethAmount == WITHDRAW_ALL) rethAmount = p.rethBalance;
        if (rethAmount == 0) revert ZeroAmount();
        if (rethAmount > p.rethBalance) revert ExceedsWithdrawable(rethAmount, p.rethBalance);

        p.rethBalance -= rethAmount;
        uint256 value = rETH.getEthValue(rethAmount);
        uint256 principalReduced;
        if (p.rethBalance == 0) {
            principalReduced = p.principalEth;
        } else {
            principalReduced = value < p.principalEth ? value : p.principalEth;
        }
        p.principalEth -= principalReduced;
        totalPatronReth -= rethAmount;
        totalPrincipalEth -= principalReduced;

        emit WithdrawnReth(msg.sender, rethAmount, principalReduced);
        rETH.safeTransfer(msg.sender, rethAmount);
    }

    /// @notice Reclaim banked yield as ETH by burning rETH at the current
    ///         rate. Pending yield is settled first (so the bank is up to
    ///         date). Principal accounting is unaffected.
    /// @param rethAmount Amount of *rETH* to reclaim from the bank, or
    ///        `WITHDRAW_ALL` for the whole bank.
    function withdrawBank(uint256 rethAmount) external nonReentrant {
        Patron storage p = patrons[msg.sender];
        rethAmount = _debitBank(p, rethAmount);
        uint256 received = _burnForEth(rethAmount);
        emit BankWithdrawn(msg.sender, rethAmount, received);
        _sendEth(msg.sender, received);
    }

    /// @notice Reclaim banked yield as rETH.
    /// @param rethAmount Amount of rETH to reclaim from the bank, or
    ///        `WITHDRAW_ALL` for the whole bank.
    function withdrawBankReth(uint256 rethAmount) external nonReentrant {
        Patron storage p = patrons[msg.sender];
        rethAmount = _debitBank(p, rethAmount);
        emit BankWithdrawnReth(msg.sender, rethAmount);
        rETH.safeTransfer(msg.sender, rethAmount);
    }

    // ---------------------------------------------------------------------
    // Causes
    // ---------------------------------------------------------------------

    /// @notice Create a cause. Permissionless: anyone may create one. The
    ///         cause owner manages it; the recipient receives claimed yield.
    function createCause(address causeOwner, address recipient, string calldata name)
        external
        returns (uint256 causeId)
    {
        if (causeOwner == address(0) || recipient == address(0)) revert ZeroAddress();
        causeId = nextCauseId++;
        Cause storage c = causes[causeId];
        c.owner = causeOwner;
        c.recipient = recipient;
        c.active = true;
        c.name = name;
        emit CauseCreated(causeId, causeOwner, recipient, name);
    }

    function setCauseRecipient(uint256 causeId, address recipient) external {
        Cause storage c = _getCauseAsOwner(causeId);
        if (recipient == address(0)) revert ZeroAddress();
        c.recipient = recipient;
        emit CauseRecipientSet(causeId, recipient);
    }

    /// @notice Activate or deactivate a cause. Inactive causes cannot appear
    ///         in new designations, but keep receiving yield from existing
    ///         ones and remain claimable.
    function setCauseActive(uint256 causeId, bool active) external {
        _getCauseAsOwner(causeId).active = active;
        emit CauseActiveSet(causeId, active);
    }

    /// @notice Start a two-step cause ownership transfer. Pass address(0) to
    ///         cancel a pending transfer.
    function transferCauseOwnership(uint256 causeId, address newOwner) external {
        Cause storage c = _getCauseAsOwner(causeId);
        c.pendingOwner = newOwner;
        emit CauseOwnershipTransferStarted(causeId, c.owner, newOwner);
    }

    function acceptCauseOwnership(uint256 causeId) external {
        Cause storage c = _getCause(causeId);
        if (msg.sender != c.pendingOwner) revert NotPendingCauseOwner();
        emit CauseOwnershipTransferred(causeId, c.owner, msg.sender);
        c.owner = msg.sender;
        c.pendingOwner = address(0);
    }

    /// @notice Send a cause's harvested yield to its recipient as rETH.
    ///         Permissionless: funds can only ever move to the recipient.
    function claimReth(uint256 causeId) external nonReentrant {
        Cause storage c = _getCause(causeId);
        uint256 amount = c.claimableReth;
        if (amount == 0) revert NothingToClaim();
        c.claimableReth = 0;
        totalClaimableReth -= amount;
        emit ClaimedReth(causeId, c.recipient, amount);
        rETH.safeTransfer(c.recipient, amount);
    }

    /// @notice Burn a cause's harvested rETH and send the recipient ETH.
    ///         Restricted to the cause owner or recipient (burning is subject
    ///         to Rocket Pool liquidity, so the choice of form is theirs).
    function claimEth(uint256 causeId) external nonReentrant {
        Cause storage c = _getCause(causeId);
        if (msg.sender != c.recipient && msg.sender != c.owner) revert NotCauseOwnerOrRecipient();
        uint256 amount = c.claimableReth;
        if (amount == 0) revert NothingToClaim();
        c.claimableReth = 0;
        totalClaimableReth -= amount;

        uint256 received = _burnForEth(amount);
        emit ClaimedEth(causeId, c.recipient, amount, received);
        _sendEth(c.recipient, received);
    }

    // ---------------------------------------------------------------------
    // Governance (vault owner)
    // ---------------------------------------------------------------------

    /// @notice Credit any rETH held by this contract beyond patron balances,
    ///         banks and unclaimed yield (e.g. direct rETH donations) to a
    ///         cause. The vault owner's only power.
    function sweepSurplus(uint256 causeId) external onlyOwner returns (uint256 surplus) {
        Cause storage c = _getCause(causeId);
        surplus = surplusReth();
        if (surplus == 0) revert NoSurplus();
        c.claimableReth += surplus;
        c.totalHarvestedReth += surplus;
        totalClaimableReth += surplus;
        emit SurplusSwept(causeId, surplus);
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    /// @notice A patron's current designation.
    function allocationsOf(address patron) external view returns (Allocation[] memory) {
        return patrons[patron].allocations;
    }

    /// @notice The ETH a patron could withdraw as principal right now: their
    ///         principal, capped at the current ETH value of their rETH.
    ///         Banked yield is separate (see `patrons`).
    function withdrawableEth(address patron) external view returns (uint256) {
        return _withdrawableEth(patrons[patron]);
    }

    /// @notice A patron's yield accrued since the last harvest (not yet
    ///         distributed to causes or banked).
    function pendingYield(address patron) external view returns (uint256 rethAmount, uint256 ethValue) {
        Patron storage p = patrons[patron];
        uint256 needed = _rethNeededFor(p.principalEth);
        if (p.rethBalance > needed) {
            rethAmount = p.rethBalance - needed;
            ethValue = rETH.getEthValue(rethAmount);
        }
    }

    /// @notice rETH held by this contract that is not owed to patrons or
    ///         causes (e.g. from direct rETH transfers).
    function surplusReth() public view returns (uint256) {
        return rETH.balanceOf(address(this)) - totalPatronReth - totalBankedReth - totalClaimableReth;
    }

    /// @notice Current address of the Rocket Pool deposit pool.
    function rocketDepositPool() external view returns (address) {
        return address(_rocketDepositPool());
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    function _rocketDepositPool() internal view returns (IRocketDepositPool) {
        return IRocketDepositPool(rocketStorage.getAddress(DEPOSIT_POOL_KEY));
    }

    function _depositEth(Patron storage p) internal {
        if (msg.value == 0) revert ZeroAmount();
        uint256 balanceBefore = rETH.balanceOf(address(this));
        _rocketDepositPool().deposit{value: msg.value}();
        uint256 minted = rETH.balanceOf(address(this)) - balanceBefore;
        if (minted == 0) revert ZeroAmount();
        _credit(p, minted);
    }

    function _depositReth(Patron storage p, uint256 rethAmount) internal {
        if (rethAmount == 0) revert ZeroAmount();
        rETH.safeTransferFrom(msg.sender, address(this), rethAmount);
        _credit(p, rethAmount);
    }

    /// @dev Book newly received rETH against a patron's position. Principal
    ///      grows by the current ETH value of the rETH.
    function _credit(Patron storage p, uint256 rethAmount) internal {
        uint256 principalAdded = rETH.getEthValue(rethAmount);
        p.rethBalance += rethAmount;
        p.principalEth += principalAdded;
        totalPatronReth += rethAmount;
        totalPrincipalEth += principalAdded;
        emit Deposited(msg.sender, rethAmount, principalAdded);
    }

    function _designate(address patron, Allocation[] calldata splits) internal {
        _validateSplits(splits);
        Patron storage p = patrons[patron];

        // Settle accrued yield under the old designation first.
        if (p.rethBalance > 0) _harvest(patron);

        delete p.allocations;
        for (uint256 i = 0; i < splits.length; ++i) {
            p.allocations.push(splits[i]);
        }
        emit Designated(patron, splits);

        // Apply the new split to the bank exactly once; the rest stays banked.
        uint256 bank = p.bankedReth;
        if (bank > 0 && splits.length > 0) {
            uint256 distributed = _allocate(patron, p, bank);
            if (distributed > 0) {
                p.bankedReth = bank - distributed;
                totalBankedReth -= distributed;
            }
        }
    }

    function _validateSplits(Allocation[] calldata splits) internal view {
        if (splits.length > MAX_ALLOCATIONS) revert TooManyAllocations(splits.length);
        uint256 totalBps;
        uint256 prevCauseId;
        for (uint256 i = 0; i < splits.length; ++i) {
            Allocation calldata a = splits[i];
            if (a.bps == 0) revert ZeroBps(a.causeId);
            if (a.causeId <= prevCauseId) revert UnsortedAllocations();
            _requireActive(a.causeId);
            totalBps += a.bps;
            prevCauseId = a.causeId;
        }
        if (totalBps > BPS_DENOMINATOR) revert TotalBpsExceeded(totalBps);
    }

    /// @dev Skim the rETH a patron holds beyond what backs their principal at
    ///      the current exchange rate; distribute it per their designation,
    ///      banking the remainder. No-op (returns 0) when there is no excess,
    ///      including when the rate has fallen below the patron's principal.
    function _harvest(address patron) internal returns (uint256 excess) {
        Patron storage p = patrons[patron];
        uint256 needed = _rethNeededFor(p.principalEth);
        if (p.rethBalance <= needed) return 0;

        unchecked {
            excess = p.rethBalance - needed;
        }
        p.rethBalance = needed;
        totalPatronReth -= excess;

        uint256 distributed = _allocate(patron, p, excess);
        uint256 toBank = excess - distributed;
        if (toBank > 0) {
            p.bankedReth += toBank;
            totalBankedReth += toBank;
            emit YieldBanked(patron, toBank);
        }
        emit Harvested(patron, excess);
    }

    /// @dev Pay each cause in the patron's designation its bps share of
    ///      `amount`. Returns the total distributed; floor-division dust and
    ///      any undesignated percentage are the caller's to keep banked.
    function _allocate(address patron, Patron storage p, uint256 amount) internal returns (uint256 distributed) {
        uint256 count = p.allocations.length;
        for (uint256 i = 0; i < count; ++i) {
            Allocation storage a = p.allocations[i];
            uint256 share = amount * a.bps / BPS_DENOMINATOR;
            if (share == 0) continue;
            Cause storage c = causes[a.causeId];
            c.claimableReth += share;
            c.totalHarvestedReth += share;
            distributed += share;
            emit YieldAllocated(patron, a.causeId, share);
        }
        totalClaimableReth += distributed;
    }

    /// @dev Settle pending yield, then deduct `rethAmount` (or the whole bank
    ///      for WITHDRAW_ALL) from the patron's bank.
    function _debitBank(Patron storage p, uint256 rethAmount) internal returns (uint256) {
        if (p.rethBalance > 0) _harvest(msg.sender);
        uint256 bank = p.bankedReth;
        if (rethAmount == WITHDRAW_ALL) rethAmount = bank;
        if (rethAmount == 0) revert ZeroAmount();
        if (rethAmount > bank) revert ExceedsWithdrawable(rethAmount, bank);
        p.bankedReth = bank - rethAmount;
        totalBankedReth -= rethAmount;
        return rethAmount;
    }

    function _burnForEth(uint256 rethAmount) internal returns (uint256 received) {
        uint256 ethBefore = address(this).balance;
        rETH.burn(rethAmount);
        received = address(this).balance - ethBefore;
    }

    function _sendEth(address to, uint256 amount) internal {
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }

    /// @dev Smallest rETH amount whose ETH value (per rETH's own floor math)
    ///      is at least `ethAmount`. Rounding up here keeps harvests from ever
    ///      eating into principal.
    function _rethNeededFor(uint256 ethAmount) internal view returns (uint256 rethAmount) {
        if (ethAmount == 0) return 0;
        rethAmount = rETH.getRethValue(ethAmount);
        if (rETH.getEthValue(rethAmount) < ethAmount) {
            unchecked {
                ++rethAmount;
            }
        }
    }

    function _withdrawableEth(Patron storage p) internal view returns (uint256) {
        uint256 value = rETH.getEthValue(p.rethBalance);
        return value < p.principalEth ? value : p.principalEth;
    }

    function _requireActive(uint256 causeId) internal view {
        Cause storage c = _getCause(causeId);
        if (!c.active) revert InactiveCause(causeId);
    }

    function _getCause(uint256 causeId) internal view returns (Cause storage c) {
        c = causes[causeId];
        if (c.recipient == address(0)) revert UnknownCause(causeId);
    }

    function _getCauseAsOwner(uint256 causeId) internal view returns (Cause storage c) {
        c = _getCause(causeId);
        if (msg.sender != c.owner) revert NotCauseOwner();
    }
}
