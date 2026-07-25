// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

import { IRocketDepositPool } from "./interfaces/IRocketDepositPool.sol";
import { IRocketStorage } from "./interfaces/IRocketStorage.sol";
import { IRocketTokenRETH } from "./interfaces/IRocketTokenRETH.sol";
import { Ownable } from "solady/auth/Ownable.sol";
import { ReentrancyGuard } from "solady/utils/ReentrancyGuard.sol";
import { SafeTransferLib } from "solady/utils/SafeTransferLib.sol";

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title Firstfruits
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "... that act probably caused God to reveal Himself to me and
    saved me."

  A charitable giving vault built on Rocket Pool. Patrons stake Ether, which is
  converted to rETH. Their principal (denominated in Ether) remains theirs and
  is withdrawable at any time; staking yield is directed to causes of their
  choosing, in percentages they choose.

  rETH does not rebase: balances are constant and the rETH:Ether exchange rate
  rises as rewards accrue. Each patron's position records the rETH held for them
  and their Ether-denominated principal. The permissionless harvest skims
  exactly the rETH no longer needed to back principal at the current rate and
  distributes it: each cause in the patron's designation receives its share in
  basis points of the skimmed yield, and the remainder (any undesignated
  percentage, plus rounding dust) goes to the patron's bank. The bank is yield
  held for the patron, in rETH so it keeps appreciating, until they either
  direct it to causes or reclaim it. Designating applies the new split to the
  banked pot exactly once: each newly designated cause immediately receives its
  basis points of the bank, and whatever the split does not cover stays banked.
  A split summing to 100% therefore drains the bank entirely. Use `deposit` (not
  `depositAndDesignate`) to add funds without touching the bank.

  Causes are permissionless: anyone may create one. Each cause has an owner
  (manages the cause, two-step transferable) and a recipient (receives claimed
  yield). The vault owner's only power is sweeping surplus rETH (from direct
  donations) to a cause.

  Principal is recorded as the Ether value of the rETH actually received, so the
  Rocket Pool deposit fee (if any) is borne by the patron at deposit time and
  the vault is always fully backed. If the exchange rate ever falls (e.g. a
  mass-slashing event), a patron's withdrawable principal is capped at the
  current Ether value of their rETH; losses are not socialised, and the bank is
  not raided to cover them (the patron may reclaim their bank themselves).

  @custom:date July 23rd, 2026.
*/
contract Firstfruits is
  Ownable,
  ReentrancyGuard {

  using SafeTransferLib for address;

  /**
    One entry of a patron's yield designation.

    @param causeId The ID of the cause receiving this share of yield.
    @param bps The share of yield in basis points (1/10_000).
  */
  struct Allocation {
    uint256 causeId;
    uint256 bps;
  }

  /**
    The position of a single patron.

    @param rethBalance The rETH currently held for this patron (principal plus
      unharvested yield).
    @param principalEther The patron's withdrawable claim, denominated in Ether.
    @param bankedReth Harvested but undesignated yield, in rETH. Directed to
      causes on (re)designation, or reclaimable by the patron at any time.
    @param allocations The patron's yield designation. Empty means fully
      undesignated: all yield accrues to the bank. Entries are unique, ascending
      by cause ID, with bps summing to at most BPS_DENOMINATOR.
  */
  struct Patron {
    uint256 rethBalance;
    uint256 principalEther;
    uint256 bankedReth;
    Allocation[] allocations;
  }

  /**
    A cause to which patrons may direct their yield.

    @param owner The account managing the cause: its recipient, active flag, and
      ownership transfer.
    @param pendingOwner The next owner in a pending two-step ownership transfer.
    @param recipient The account where claimed yield is sent.
    @param active Whether the cause may appear in new designations. Inactive
      causes keep any yield already accrued and remain claimable.
    @param name A human-readable label, fixed at creation.
    @param claimableReth Harvested yield awaiting claim, in rETH.
    @param totalHarvestedReth Lifetime harvested yield, in rETH.
  */
  struct Cause {
    address owner;
    address pendingOwner;
    address recipient;
    bool active;
    string name;
    uint256 claimableReth;
    uint256 totalHarvestedReth;
  }

  /// An amount was zero where a nonzero amount is required.
  error ZeroAmount ();

  /// An address was the zero address where a real address is required.
  error ZeroAddress ();

  /**
    A cause ID does not correspond to any created cause.

    @param causeId The unknown cause ID.
  */
  error UnknownCause (
    uint256 causeId
  );

  /**
    A cause is inactive and may not appear in new designations.

    @param causeId The inactive cause ID.
  */
  error InactiveCause (
    uint256 causeId
  );

  /// The caller is not the owner of the cause.
  error NotCauseOwner ();

  /// The caller is not the pending owner of the cause.
  error NotPendingCauseOwner ();

  /// The caller is neither the owner nor the recipient of the cause.
  error NotCauseOwnerOrRecipient ();

  /// The patron has no position to act on.
  error NoPosition ();

  /**
    A withdrawal was requested for more than is available.

    @param requested The amount requested.
    @param withdrawable The amount actually available.
  */
  error ExceedsWithdrawable (
    uint256 requested,
    uint256 withdrawable
  );

  /**
    A designation contains more entries than MAX_ALLOCATIONS.

    @param count The number of entries provided.
  */
  error TooManyAllocations (
    uint256 count
  );

  /// A designation's entries are not strictly ascending by cause ID.
  error UnsortedAllocations ();

  /**
    A designation entry carries zero basis points.

    @param causeId The cause ID of the offending entry.
  */
  error ZeroBps (
    uint256 causeId
  );

  /**
    A designation's basis points sum to more than BPS_DENOMINATOR.

    @param totalBps The offending total.
  */
  error TotalBpsExceeded (
    uint256 totalBps
  );

  /// The cause has no claimable yield.
  error NothingToClaim ();

  /// There is no surplus rETH to sweep.
  error NoSurplus ();

  /// Ether arrived from a sender other than the rETH contract.
  error UnexpectedEther ();

  /**
    Emitted when a cause is created.

    @param causeId The ID of the new cause.
    @param owner The owner managing the new cause.
    @param recipient The recipient of the new cause's claimed yield.
    @param name The human-readable label of the new cause.
  */
  event CauseCreated (
    uint256 indexed causeId,
    address indexed owner,
    address indexed recipient,
    string name
  );

  /**
    Emitted when a cause's recipient is changed.

    @param causeId The ID of the cause.
    @param recipient The new recipient.
  */
  event CauseRecipientSet (
    uint256 indexed causeId,
    address indexed recipient
  );

  /**
    Emitted when a cause is activated or deactivated.

    @param causeId The ID of the cause.
    @param active The new active flag.
  */
  event CauseActiveSet (
    uint256 indexed causeId,
    bool active
  );

  /**
    Emitted when a two-step cause ownership transfer is started or cancelled.

    @param causeId The ID of the cause.
    @param owner The current owner of the cause.
    @param pendingOwner The proposed next owner, or the zero address on
      cancellation.
  */
  event CauseOwnershipTransferStarted (
    uint256 indexed causeId,
    address indexed owner,
    address indexed pendingOwner
  );

  /**
    Emitted when a cause ownership transfer completes.

    @param causeId The ID of the cause.
    @param previousOwner The previous owner of the cause.
    @param newOwner The new owner of the cause.
  */
  event CauseOwnershipTransferred (
    uint256 indexed causeId,
    address indexed previousOwner,
    address indexed newOwner
  );

  /**
    Emitted when a patron stakes into the vault.

    @param patron The depositing patron.
    @param rethAmount The rETH credited to the patron.
    @param principalAdded The Ether-denominated principal added.
  */
  event Deposited (
    address indexed patron,
    uint256 rethAmount,
    uint256 principalAdded
  );

  /**
    Emitted when a patron withdraws principal as Ether.

    @param patron The withdrawing patron.
    @param etherAmount The Ether sent to the patron.
    @param rethBurned The rETH burned to redeem it.
  */
  event Withdrawn (
    address indexed patron,
    uint256 etherAmount,
    uint256 rethBurned
  );

  /**
    Emitted when a patron withdraws principal as rETH.

    @param patron The withdrawing patron.
    @param rethAmount The rETH sent to the patron.
    @param principalReduced The Ether-denominated principal removed.
  */
  event WithdrawnReth (
    address indexed patron,
    uint256 rethAmount,
    uint256 principalReduced
  );

  /**
    Emitted when a patron sets their yield designation.

    @param patron The designating patron.
    @param allocations The new designation.
  */
  event Designated (
    address indexed patron,
    Allocation[] allocations
  );

  /**
    Emitted when a patron's accrued yield is skimmed.

    @param patron The harvested patron.
    @param rethAmount The total rETH skimmed.
  */
  event Harvested (
    address indexed patron,
    uint256 rethAmount
  );

  /**
    Emitted when yield is credited to a cause.

    @param patron The patron whose yield was allocated.
    @param causeId The cause receiving the yield.
    @param rethAmount The rETH credited to the cause.
  */
  event YieldAllocated (
    address indexed patron,
    uint256 indexed causeId,
    uint256 rethAmount
  );

  /**
    Emitted when undesignated yield is banked for a patron.

    @param patron The patron whose yield was banked.
    @param rethAmount The rETH banked.
  */
  event YieldBanked (
    address indexed patron,
    uint256 rethAmount
  );

  /**
    Emitted when a patron reclaims banked yield as Ether.

    @param patron The reclaiming patron.
    @param rethAmount The rETH debited from the bank and burned.
    @param etherAmount The Ether sent to the patron.
  */
  event BankWithdrawn (
    address indexed patron,
    uint256 rethAmount,
    uint256 etherAmount
  );

  /**
    Emitted when a patron reclaims banked yield as rETH.

    @param patron The reclaiming patron.
    @param rethAmount The rETH sent to the patron.
  */
  event BankWithdrawnReth (
    address indexed patron,
    uint256 rethAmount
  );

  /**
    Emitted when a cause's yield is claimed as rETH.

    @param causeId The claimed cause.
    @param recipient The recipient of the claim.
    @param rethAmount The rETH sent to the recipient.
  */
  event ClaimedReth (
    uint256 indexed causeId,
    address indexed recipient,
    uint256 rethAmount
  );

  /**
    Emitted when a cause's yield is claimed as Ether.

    @param causeId The claimed cause.
    @param recipient The recipient of the claim.
    @param rethBurned The rETH burned to redeem the claim.
    @param etherAmount The Ether sent to the recipient.
  */
  event ClaimedEther (
    uint256 indexed causeId,
    address indexed recipient,
    uint256 rethBurned,
    uint256 etherAmount
  );

  /**
    Emitted when the vault owner sweeps surplus rETH to a cause.

    @param causeId The cause receiving the surplus.
    @param rethAmount The rETH swept.
  */
  event SurplusSwept (
    uint256 indexed causeId,
    uint256 rethAmount
  );

  /**
    The RocketStorage key of the rETH token contract. Rocket Pool contract
    addresses are resolved through RocketStorage, as the protocol upgrades
    contracts by re-pointing these keys.
  */
  bytes32 internal constant RETH_ADDRESS_KEY =
    keccak256("contract.addressrocketTokenRETH");

  /// The RocketStorage key of the Rocket Pool deposit pool contract.
  bytes32 internal constant DEPOSIT_POOL_KEY =
    keccak256("contract.addressrocketDepositPool");

  /// A sentinel for "my full balance" in withdraw functions.
  uint256 public constant WITHDRAW_ALL = type(uint256).max;

  /**
    The basis-point denominator: a designation summing to this gives 100% of
    yield away.
  */
  uint256 public constant BPS_DENOMINATOR = 10_000;

  /**
    The maximum number of entries in a designation. Every patron operation
    settles yield across the current splits before doing anything else, so
    this loop must always fit comfortably in a block; an unbounded list could
    brick the patron's own exits.
  */
  uint256 public constant MAX_ALLOCATIONS = 32;

  /// The Rocket Pool eternal storage contract.
  IRocketStorage public immutable rocketStorage;

  /**
    The rETH token contract. rETH holds user balances and is never redeployed,
    so it is safe to cache.
  */
  IRocketTokenRETH public immutable rETH;

  /**
    A mapping of patron positions.

    @custom:param _patron The address of the patron.
    @custom:return _position The position of the patron.
  */
  mapping (
    address _patron => Patron _position
  ) public patrons;

  /**
    A mapping of created causes.

    @custom:param _causeId The ID of the cause.
    @custom:return _cause The cause.
  */
  mapping (
    uint256 _causeId => Cause _cause
  ) public causes;

  /// The next cause ID; IDs are 1-based so that 0 unambiguously means "none".
  uint256 public nextCauseId = 1;

  /// The sum of all patrons' rETH balances (backing principal).
  uint256 public totalPatronReth;

  /// The sum of all patrons' Ether-denominated principal.
  uint256 public totalPrincipalEther;

  /// The sum of all patrons' banked rETH.
  uint256 public totalBankedReth;

  /// The sum of all causes' unclaimed harvested rETH.
  uint256 public totalClaimableReth;

  /**
    Construct the vault against a Rocket Pool deployment.

    @param _rocketStorage The address of the RocketStorage contract.
    @param _initialOwner The initial vault owner.
  */
  constructor (
    address _rocketStorage,
    address _initialOwner
  ) {
    if (_rocketStorage == address(0) || _initialOwner == address(0)) {
      revert ZeroAddress();
    }
    _initializeOwner(_initialOwner);
    rocketStorage = IRocketStorage(_rocketStorage);
    address _reth = rocketStorage.getAddress(RETH_ADDRESS_KEY);
    if (_reth == address(0)) {
      revert ZeroAddress();
    }
    rETH = IRocketTokenRETH(_reth);
  }

  /**
    Accept Ether only from rETH burns. This must stay within the 2300-gas
    stipend, as rETH pays out with `transfer`; hence no event here.
  */
  receive () external payable {
    if (msg.sender != address(rETH)) {
      revert UnexpectedEther();
    }
  }

  /**
    Resolve the Rocket Pool deposit pool through RocketStorage.

    @return _ The current Rocket Pool deposit pool.
  */
  function _rocketDepositPool () internal view returns (IRocketDepositPool) {
    return IRocketDepositPool(rocketStorage.getAddress(DEPOSIT_POOL_KEY));
  }

  /**
    Compute the smallest rETH amount whose Ether value (per rETH's own floor
    math) is at least a given amount of Ether. Rounding up here keeps harvests
    from ever eating into principal.

    @param _etherAmount The amount of Ether to back.

    @return _ The smallest amount of rETH worth at least `_etherAmount`.
  */
  function _rethNeededFor (
    uint256 _etherAmount
  ) internal view returns (uint256) {
    if (_etherAmount == 0) {
      return 0;
    }
    uint256 _rethAmount = rETH.getRethValue(_etherAmount);
    if (rETH.getEthValue(_rethAmount) < _etherAmount) {
      ++_rethAmount;
    }
    return _rethAmount;
  }

  /**
    Compute the Ether a patron could withdraw as principal right now.

    @param _p The position of the patron.

    @return _ The patron's principal, capped at the current Ether value of their
      rETH.
  */
  function _withdrawableEther (
    Patron storage _p
  ) internal view returns (uint256) {
    uint256 _value = rETH.getEthValue(_p.rethBalance);
    return _value < _p.principalEther ? _value : _p.principalEther;
  }

  /**
    Burn an amount of rETH and measure the Ether redeemed.

    @param _rethAmount The amount of rETH to burn.

    @return _ The amount of Ether received from the burn.
  */
  function _burnForEther (
    uint256 _rethAmount
  ) internal returns (uint256) {
    uint256 _etherBefore = address(this).balance;
    rETH.burn(_rethAmount);
    return address(this).balance - _etherBefore;
  }

  /**
    Book newly received rETH against a patron's position. Principal grows by the
    current Ether value of the rETH.

    @param _p The position of the depositing patron.
    @param _rethAmount The amount of rETH received.
  */
  function _credit (
    Patron storage _p,
    uint256 _rethAmount
  ) internal {
    uint256 _principalAdded = rETH.getEthValue(_rethAmount);
    _p.rethBalance += _rethAmount;
    _p.principalEther += _principalAdded;
    totalPatronReth += _rethAmount;
    totalPrincipalEther += _principalAdded;
    emit Deposited(msg.sender, _rethAmount, _principalAdded);
  }

  /**
    Convert the Ether sent with this call to rETH via the Rocket Pool deposit
    pool and credit it against a patron's position.

    @param _p The position of the depositing patron.
  */
  function _depositEther (
    Patron storage _p
  ) internal {
    if (msg.value == 0) {
      revert ZeroAmount();
    }
    uint256 _balanceBefore = rETH.balanceOf(address(this));
    _rocketDepositPool().deposit{ value: msg.value }();
    uint256 _minted = rETH.balanceOf(address(this)) - _balanceBefore;
    if (_minted == 0) {
      revert ZeroAmount();
    }
    _credit(_p, _minted);
  }

  /**
    Pull rETH from the caller and credit it against a patron's position.

    @param _p The position of the depositing patron.
    @param _rethAmount The amount of rETH to pull.
  */
  function _depositReth (
    Patron storage _p,
    uint256 _rethAmount
  ) internal {
    if (_rethAmount == 0) {
      revert ZeroAmount();
    }
    address(rETH).safeTransferFrom(msg.sender, address(this), _rethAmount);
    _credit(_p, _rethAmount);
  }

  /**
    Retrieve a cause, reverting if it does not exist.

    @param _causeId The ID of the cause to retrieve.

    @return _ The cause.
  */
  function _getCause (
    uint256 _causeId
  ) internal view returns (Cause storage) {
    Cause storage c = causes[_causeId];
    if (c.recipient == address(0)) {
      revert UnknownCause(_causeId);
    }
    return c;
  }

  /**
    Retrieve a cause, reverting if it does not exist or if the caller is not its
    owner.

    @param _causeId The ID of the cause to retrieve.

    @return _ The cause.
  */
  function _getCauseAsOwner (
    uint256 _causeId
  ) internal view returns (Cause storage) {
    Cause storage c = _getCause(_causeId);
    if (msg.sender != c.owner) {
      revert NotCauseOwner();
    }
    return c;
  }

  /**
    Revert unless a cause exists and is active.

    @param _causeId The ID of the cause to check.
  */
  function _requireActive (
    uint256 _causeId
  ) internal view {
    Cause storage c = _getCause(_causeId);
    if (!c.active) {
      revert InactiveCause(_causeId);
    }
  }

  /**
    Validate a proposed designation: no more than MAX_ALLOCATIONS entries,
    strictly ascending by cause ID, every entry carrying nonzero bps for an
    active cause, and bps summing to at most BPS_DENOMINATOR.

    @param _splits The proposed designation.
  */
  function _validateSplits (
    Allocation[] calldata _splits
  ) internal view {
    if (_splits.length > MAX_ALLOCATIONS) {
      revert TooManyAllocations(_splits.length);
    }
    uint256 _totalBps;
    uint256 _prevCauseId;
    for (uint256 i = 0; i < _splits.length; ++i) {
      Allocation calldata a = _splits[i];
      if (a.bps == 0) {
        revert ZeroBps(a.causeId);
      }
      if (a.causeId <= _prevCauseId) {
        revert UnsortedAllocations();
      }
      _requireActive(a.causeId);
      _totalBps += a.bps;
      _prevCauseId = a.causeId;
    }
    if (_totalBps > BPS_DENOMINATOR) {
      revert TotalBpsExceeded(_totalBps);
    }
  }

  /**
    Pay each cause in a patron's designation its bps share of an amount of rETH.
    Floor-division dust and any undesignated percentage are the caller's to keep
    banked.

    @param _patron The patron whose yield is being allocated.
    @param _p The position of the patron.
    @param _amount The amount of rETH to allocate.

    @return _ The total rETH distributed to causes.
  */
  function _allocate (
    address _patron,
    Patron storage _p,
    uint256 _amount
  ) internal returns (uint256) {
    uint256 _distributed;
    uint256 _count = _p.allocations.length;
    for (uint256 i = 0; i < _count; ++i) {
      Allocation storage a = _p.allocations[i];
      uint256 _share = _amount * a.bps / BPS_DENOMINATOR;
      if (_share == 0) {
        continue;
      }
      Cause storage c = causes[a.causeId];
      c.claimableReth += _share;
      c.totalHarvestedReth += _share;
      _distributed += _share;
      emit YieldAllocated(_patron, a.causeId, _share);
    }
    totalClaimableReth += _distributed;
    return _distributed;
  }

  /**
    Skim the rETH a patron holds beyond what backs their principal at the
    current exchange rate; distribute it per their designation, banking the
    remainder. This is a no-op (returning zero) when there is no excess,
    including when the rate has fallen below the patron's principal.

    @param _patron The patron to harvest.

    @return _ The total rETH skimmed.
  */
  function _harvest (
    address _patron
  ) internal returns (uint256) {
    Patron storage p = patrons[_patron];
    uint256 _needed = _rethNeededFor(p.principalEther);
    if (p.rethBalance <= _needed) {
      return 0;
    }
    uint256 _excess = p.rethBalance - _needed;
    p.rethBalance = _needed;
    totalPatronReth -= _excess;
    uint256 _distributed = _allocate(_patron, p, _excess);
    uint256 _toBank = _excess - _distributed;
    if (_toBank > 0) {
      p.bankedReth += _toBank;
      totalBankedReth += _toBank;
      emit YieldBanked(_patron, _toBank);
    }
    emit Harvested(_patron, _excess);
    return _excess;
  }

  /**
    Replace a patron's designation, settling accrued yield under the old
    designation first, then applying the new split to the bank exactly once.

    @param _patron The designating patron.
    @param _splits The new designation, as (cause ID, bps) pairs.
  */
  function _designate (
    address _patron,
    Allocation[] calldata _splits
  ) internal {
    _validateSplits(_splits);
    Patron storage p = patrons[_patron];

    // Settle accrued yield under the old designation first.
    if (p.rethBalance > 0) {
      _harvest(_patron);
    }
    delete p.allocations;
    for (uint256 i = 0; i < _splits.length; ++i) {
      p.allocations.push(_splits[i]);
    }
    emit Designated(_patron, _splits);

    // Apply the new split to the bank exactly once; the rest stays banked.
    uint256 _bank = p.bankedReth;
    if (_bank > 0 && _splits.length > 0) {
      uint256 _distributed = _allocate(_patron, p, _bank);
      if (_distributed > 0) {
        p.bankedReth = _bank - _distributed;
        totalBankedReth -= _distributed;
      }
    }
  }

  /**
    Settle pending yield, then deduct an amount (or the whole bank for
    `WITHDRAW_ALL`) from a patron's bank.

    @param _p The position of the patron.
    @param _rethAmount The amount of rETH to debit, or `WITHDRAW_ALL`.

    @return _ The amount of rETH actually debited.
  */
  function _debitBank (
    Patron storage _p,
    uint256 _rethAmount
  ) internal returns (uint256) {
    if (_p.rethBalance > 0) {
      _harvest(msg.sender);
    }
    uint256 _bank = _p.bankedReth;
    if (_rethAmount == WITHDRAW_ALL) {
      _rethAmount = _bank;
    }

    if (_rethAmount == 0) {
      revert ZeroAmount();
    }

    if (_rethAmount > _bank) {
      revert ExceedsWithdrawable(_rethAmount, _bank);
    }
    _p.bankedReth = _bank - _rethAmount;
    totalBankedReth -= _rethAmount;
    return _rethAmount;
  }

  /**
    Retrieve the rETH held by this contract that is not owed to patrons or
    causes (e.g. from direct rETH transfers).

    @return _ The surplus rETH held by this contract.
  */
  function surplusReth () public view returns (uint256) {
    return rETH.balanceOf(address(this)) - totalPatronReth - totalBankedReth -
    totalClaimableReth;
  }

  /**
    Retrieve the current address of the Rocket Pool deposit pool.

    @return _ The current address of the Rocket Pool deposit pool.
  */
  function rocketDepositPool () external view returns (address) {
    return address(_rocketDepositPool());
  }

  /**
    Retrieve the Ether a patron could withdraw as principal right now: their
    principal, capped at the current Ether value of their rETH. Banked yield is
    separate (see `patrons`).

    @param _patron The patron to look up.

    @return _ The Ether withdrawable by `_patron`.
  */
  function withdrawableEther (
    address _patron
  ) external view returns (uint256) {
    return _withdrawableEther(patrons[_patron]);
  }

  /**
    Retrieve a patron's yield accrued since the last harvest (not yet
    distributed to causes or banked).

    @param _patron The patron to look up.

    @return _ The pending yield in rETH and its current Ether value.
  */
  function pendingYield (
    address _patron
  ) external view returns (uint256, uint256) {
    Patron storage p = patrons[_patron];
    uint256 _needed = _rethNeededFor(p.principalEther);
    uint256 _rethAmount;
    uint256 _etherValue;
    if (p.rethBalance > _needed) {
      _rethAmount = p.rethBalance - _needed;
      _etherValue = rETH.getEthValue(_rethAmount);
    }
    return (_rethAmount, _etherValue);
  }

  /**
    Retrieve a patron's current designation.

    @param _patron The patron to look up.

    @return _ The patron's current designation.
  */
  function allocationsOf (
    address _patron
  ) external view returns (Allocation[] memory) {
    return patrons[_patron].allocations;
  }

  /**
    Stake Ether; it is converted to rETH via the Rocket Pool deposit pool. The
    current designation (possibly none) is kept, and the bank is untouched.
    Principal is credited as the Ether value of the rETH received (i.e. net of
    Rocket Pool's deposit fee).
  */
  function deposit () external payable nonReentrant {
    Patron storage p = patrons[msg.sender];
    if (p.rethBalance > 0) {
      _harvest(msg.sender);
    }
    _depositEther(p);
  }

  /**
    Designate, then stake Ether, in one transaction. Note that designating
    applies the new split to the banked pot once (see `designate`); use
    `deposit` to top up without touching it.

    @param _splits The new designation, as (cause ID, bps) pairs.
  */
  function depositAndDesignate (
    Allocation[] calldata _splits
  ) external payable nonReentrant {
    _designate(msg.sender, _splits);
    _depositEther(patrons[msg.sender]);
  }

  /**
    Stake rETH directly (requires prior approval). Useful when the Rocket Pool
    deposit pool is at capacity.

    @param _rethAmount The amount of rETH to stake.
  */
  function depositReth (
    uint256 _rethAmount
  ) external nonReentrant {
    Patron storage p = patrons[msg.sender];
    if (p.rethBalance > 0) {
      _harvest(msg.sender);
    }
    _depositReth(p, _rethAmount);
  }

  /**
    Designate, then stake rETH, in one transaction.

    @param _rethAmount The amount of rETH to stake.
    @param _splits The new designation, as (cause ID, bps) pairs.
  */
  function depositRethAndDesignate (
    uint256 _rethAmount,
    Allocation[] calldata _splits
  ) external nonReentrant {
    _designate(msg.sender, _splits);
    _depositReth(patrons[msg.sender], _rethAmount);
  }

  /**
    Set how future yield is split across causes, as (cause ID, bps) pairs
    summing to at most 100%. An empty array returns the patron to the fully
    undesignated state, where all yield accrues to their bank. Yield accrued so
    far is settled under the old designation first. Then the new split is
    applied to the banked pot exactly once: each cause receives its bps of the
    bank, and the remainder stays banked. May be called before ever depositing.

    @param _splits The new designation, as (cause ID, bps) pairs.
  */
  function designate (
    Allocation[] calldata _splits
  ) external {
    _designate(msg.sender, _splits);
  }

  /**
    Skim a patron's accrued yield and distribute it per their designation
    (remainder to their bank). Permissionless: anyone may harvest for anyone.

    @param _patron The patron to harvest.

    @return _ The total rETH skimmed.
  */
  function harvest (
    address _patron
  ) external returns (uint256) {
    if (patrons[_patron].rethBalance == 0) {
      revert NoPosition();
    }
    return _harvest(_patron);
  }

  /**
    Harvest many patrons in one call, skipping any without positions.

    @param _patronList The patrons to harvest.
  */
  function harvestMany (
    address[] calldata _patronList
  ) external {
    for (uint256 i = 0; i < _patronList.length; ++i) {
      if (patrons[_patronList[i]].rethBalance != 0) {
        _harvest(_patronList[i]);
      }
    }
  }

  /**
    Withdraw principal as Ether by burning rETH at the current rate. Pending
    yield is settled first. Burning requires Rocket Pool to hold enough liquid
    Ether; if it reverts, use `withdrawReth` instead.

    @param _etherAmount The amount of Ether to withdraw, or `WITHDRAW_ALL` for
      the full withdrawable balance.
  */
  function withdraw (
    uint256 _etherAmount
  ) external nonReentrant {
    Patron storage p = patrons[msg.sender];
    if (p.rethBalance == 0) {
      revert NoPosition();
    }
    _harvest(msg.sender);
    uint256 _maxEther = _withdrawableEther(p);
    if (_etherAmount == WITHDRAW_ALL) {
      _etherAmount = _maxEther;
    }

    if (_etherAmount == 0) {
      revert ZeroAmount();
    }

    if (_etherAmount > _maxEther) {
      revert ExceedsWithdrawable(_etherAmount, _maxEther);
    }

    /*
      Withdrawing one's entire withdrawable balance is a full exit: burn the
      whole rETH balance so no dust position is left behind.
    */
    uint256 _rethToBurn;
    if (_etherAmount == _maxEther) {
      _rethToBurn = p.rethBalance;
    } else {

      /*
        This cannot exceed the balance: `_rethNeededFor` is monotonic, and
        the harvest above left rETH covering the full withdrawable amount.
      */
      _rethToBurn = _rethNeededFor(_etherAmount);
    }
    p.rethBalance -= _rethToBurn;
    uint256 _principalReduced =
      p.rethBalance == 0 ? p.principalEther : _etherAmount;
    p.principalEther -= _principalReduced;
    totalPatronReth -= _rethToBurn;
    totalPrincipalEther -= _principalReduced;
    uint256 _received = _burnForEther(_rethToBurn);
    emit Withdrawn(msg.sender, _received, _rethToBurn);
    msg.sender.safeTransferETH(_received);
  }

  /**
    Withdraw principal as rETH (no burn, so it works even when the protocol has
    no liquid Ether). Pending yield is settled first.

    @param _rethAmount The amount of rETH to withdraw, or `WITHDRAW_ALL` for the
      full balance.
  */
  function withdrawReth (
    uint256 _rethAmount
  ) external nonReentrant {
    Patron storage p = patrons[msg.sender];
    if (p.rethBalance == 0) {
      revert NoPosition();
    }
    _harvest(msg.sender);
    if (_rethAmount == WITHDRAW_ALL) {
      _rethAmount = p.rethBalance;
    }

    if (_rethAmount == 0) {
      revert ZeroAmount();
    }

    if (_rethAmount > p.rethBalance) {
      revert ExceedsWithdrawable(_rethAmount, p.rethBalance);
    }
    p.rethBalance -= _rethAmount;
    uint256 _principalReduced;
    if (p.rethBalance == 0) {
      _principalReduced = p.principalEther;
    } else {

      /*
        The rETH retained by a harvest to back principal is minimal, so a
        partial withdrawal is always worth less than the remaining principal.
      */
      _principalReduced = rETH.getEthValue(_rethAmount);
    }
    p.principalEther -= _principalReduced;
    totalPatronReth -= _rethAmount;
    totalPrincipalEther -= _principalReduced;
    emit WithdrawnReth(msg.sender, _rethAmount, _principalReduced);
    address(rETH).safeTransfer(msg.sender, _rethAmount);
  }

  /**
    Reclaim banked yield as Ether by burning rETH at the current rate. Pending
    yield is settled first (so the bank is up to date). Principal accounting is
    unaffected.

    @param _rethAmount The amount of rETH to reclaim from the bank, or
      `WITHDRAW_ALL` for the whole bank.
  */
  function withdrawBank (
    uint256 _rethAmount
  ) external nonReentrant {
    Patron storage p = patrons[msg.sender];
    uint256 _debited = _debitBank(p, _rethAmount);
    uint256 _received = _burnForEther(_debited);
    emit BankWithdrawn(msg.sender, _debited, _received);
    msg.sender.safeTransferETH(_received);
  }

  /**
    Reclaim banked yield as rETH. Pending yield is settled first (so the bank is
    up to date). Principal accounting is unaffected.

    @param _rethAmount The amount of rETH to reclaim from the bank, or
      `WITHDRAW_ALL` for the whole bank.
  */
  function withdrawBankReth (
    uint256 _rethAmount
  ) external nonReentrant {
    Patron storage p = patrons[msg.sender];
    uint256 _debited = _debitBank(p, _rethAmount);
    emit BankWithdrawnReth(msg.sender, _debited);
    address(rETH).safeTransfer(msg.sender, _debited);
  }

  /**
    Create a cause. Permissionless: anyone may create one. The cause owner
    manages it; the recipient receives claimed yield.

    @param _causeOwner The owner managing the new cause.
    @param _recipient The recipient of the new cause's claimed yield.
    @param _name A human-readable label for the new cause.

    @return _ The ID of the new cause.
  */
  function createCause (
    address _causeOwner,
    address _recipient,
    string calldata _name
  ) external returns (uint256) {
    if (_causeOwner == address(0) || _recipient == address(0)) {
      revert ZeroAddress();
    }
    uint256 _causeId = nextCauseId++;
    Cause storage c = causes[_causeId];
    c.owner = _causeOwner;
    c.recipient = _recipient;
    c.active = true;
    c.name = _name;
    emit CauseCreated(_causeId, _causeOwner, _recipient, _name);
    return _causeId;
  }

  /**
    Change the recipient of a cause. Only the cause owner may do this.

    @param _causeId The ID of the cause to modify.
    @param _recipient The new recipient.
  */
  function setCauseRecipient (
    uint256 _causeId,
    address _recipient
  ) external {
    Cause storage c = _getCauseAsOwner(_causeId);
    if (_recipient == address(0)) {
      revert ZeroAddress();
    }
    c.recipient = _recipient;
    emit CauseRecipientSet(_causeId, _recipient);
  }

  /**
    Activate or deactivate a cause. Only the cause owner may do this. Inactive
    causes cannot appear in new designations, but keep receiving yield from
    existing ones and remain claimable.

    @param _causeId The ID of the cause to modify.
    @param _active The new active flag.
  */
  function setCauseActive (
    uint256 _causeId,
    bool _active
  ) external {
    _getCauseAsOwner(_causeId).active = _active;
    emit CauseActiveSet(_causeId, _active);
  }

  /**
    Start a two-step cause ownership transfer. Only the cause owner may do this.
    Pass the zero address to cancel a pending transfer.

    @param _causeId The ID of the cause to transfer.
    @param _newOwner The proposed next owner.
  */
  function transferCauseOwnership (
    uint256 _causeId,
    address _newOwner
  ) external {
    Cause storage c = _getCauseAsOwner(_causeId);
    c.pendingOwner = _newOwner;
    emit CauseOwnershipTransferStarted(_causeId, c.owner, _newOwner);
  }

  /**
    Complete a two-step cause ownership transfer. Only the pending owner may do
    this.

    @param _causeId The ID of the cause to accept ownership of.
  */
  function acceptCauseOwnership (
    uint256 _causeId
  ) external {
    Cause storage c = _getCause(_causeId);
    if (msg.sender != c.pendingOwner) {
      revert NotPendingCauseOwner();
    }
    emit CauseOwnershipTransferred(_causeId, c.owner, msg.sender);
    c.owner = msg.sender;
    c.pendingOwner = address(0);
  }

  /**
    Send a cause's harvested yield to its recipient as rETH. Permissionless:
    funds can only ever move to the recipient.

    @param _causeId The ID of the cause to claim for.
  */
  function claimReth (
    uint256 _causeId
  ) external nonReentrant {
    Cause storage c = _getCause(_causeId);
    uint256 _amount = c.claimableReth;
    if (_amount == 0) {
      revert NothingToClaim();
    }
    c.claimableReth = 0;
    totalClaimableReth -= _amount;
    emit ClaimedReth(_causeId, c.recipient, _amount);
    address(rETH).safeTransfer(c.recipient, _amount);
  }

  /**
    Burn a cause's harvested rETH and send the recipient Ether. Restricted to
    the cause owner or recipient (burning is subject to Rocket Pool liquidity,
    so the choice of form is theirs).

    @param _causeId The ID of the cause to claim for.
  */
  function claimEther (
    uint256 _causeId
  ) external nonReentrant {
    Cause storage c = _getCause(_causeId);
    if (msg.sender != c.recipient && msg.sender != c.owner) {
      revert NotCauseOwnerOrRecipient();
    }
    uint256 _amount = c.claimableReth;
    if (_amount == 0) {
      revert NothingToClaim();
    }
    c.claimableReth = 0;
    totalClaimableReth -= _amount;
    uint256 _received = _burnForEther(_amount);
    emit ClaimedEther(_causeId, c.recipient, _amount, _received);
    c.recipient.safeTransferETH(_received);
  }

  /**
    Credit any rETH held by this contract beyond patron balances, banks, and
    unclaimed yield (e.g. direct rETH donations) to a cause. The vault owner's
    only power.

    @param _causeId The ID of the cause receiving the surplus.

    @return _ The amount of surplus rETH swept.
  */
  function sweepSurplus (
    uint256 _causeId
  ) external onlyOwner returns (uint256) {
    Cause storage c = _getCause(_causeId);
    uint256 _surplus = surplusReth();
    if (_surplus == 0) {
      revert NoSurplus();
    }
    c.claimableReth += _surplus;
    c.totalHarvestedReth += _surplus;
    totalClaimableReth += _surplus;
    emit SurplusSwept(_causeId, _surplus);
    return _surplus;
  }
}

