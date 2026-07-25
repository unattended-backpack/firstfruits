// SPDX-License-Identifier: LicenseRef-VPL WITH AGPL-3.0-only
pragma solidity 0.8.36;

import { ERC20 } from "solady/tokens/ERC20.sol";

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title MockRocketStorage
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  A minimal test stand-in for Rocket Pool's eternal storage.

  @custom:date July 23rd, 2026.
*/
contract MockRocketStorage {

  /**
    A mapping of stored addresses.

    @custom:param _key The key an address is stored under.
    @custom:return _value The address stored under `_key`.
  */
  mapping (
    bytes32 _key => address _value
  ) internal addresses;

  /**
    Store an address under a particular key.

    @param _key The key to store `_value` under.
    @param _value The address to store.
  */
  function setAddress (
    bytes32 _key,
    address _value
  ) external {
    addresses[_key] = _value;
  }

  /**
    Retrieve the address stored under a particular key.

    @param _key The key to look up.

    @return _ The address stored under `_key`.
  */
  function getAddress (
    bytes32 _key
  ) external view returns (address) {
    return addresses[_key];
  }
}

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title MockRETH
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  A mock rETH mirroring the real token's semantics: non-rebasing, with a
  settable exchange rate, floor-division value math identical in shape to
  RocketTokenRETH, and a burn paying out with a 2300-gas `transfer` exactly like
  the real contract, so tests catch receive functions that are too expensive.

  @custom:date July 23rd, 2026.
*/
contract MockRETH is
  ERC20 {

  /// The Ether value of one full rETH.
  uint256 public rate = 1e18;

  /**
    Retrieve the name of this token.

    @return _ The name of this token.
  */
  function name () public pure override returns (string memory) {
    return "Rocket Pool ETH";
  }

  /**
    Retrieve the symbol of this token.

    @return _ The symbol of this token.
  */
  function symbol () public pure override returns (string memory) {
    return "rETH";
  }

  /**
    Set the exchange rate of this token.

    @param _newRate The new Ether value of one full rETH.
  */
  function setRate (
    uint256 _newRate
  ) external {
    rate = _newRate;
  }

  /**
    Retrieve the current Ether value of one full rETH.

    @return _ The Ether value of one full rETH.
  */
  function getExchangeRate () external view returns (uint256) {
    return rate;
  }

  /**
    Convert an amount of rETH into its current Ether value.

    @param _rethAmount The amount of rETH to value.

    @return _ The Ether value of `_rethAmount`.
  */
  function getEthValue (
    uint256 _rethAmount
  ) public view returns (uint256) {
    return _rethAmount * rate / 1e18;
  }

  /**
    Convert an amount of Ether into its current rETH value.

    @param _etherAmount The amount of Ether to value.

    @return _ The rETH value of `_etherAmount`.
  */
  function getRethValue (
    uint256 _etherAmount
  ) public view returns (uint256) {
    return _etherAmount * 1e18 / rate;
  }

  /**
    Retrieve the amount of liquid Ether collateral available for burns.

    @return _ The amount of liquid Ether collateral available.
  */
  function getTotalCollateral () external view returns (uint256) {
    return address(this).balance;
  }

  /**
    Mint rETH to an account.

    @param _to The account to mint to.
    @param _amount The amount of rETH to mint.
  */
  function mint (
    address _to,
    uint256 _amount
  ) external {
    _mint(_to, _amount);
  }

  /**
    Burn an amount of the caller's rETH, redeeming it for Ether at the current
    exchange rate. The Ether is sent with a 2300-gas `transfer`, as in the real
    rETH contract.

    @param _rethAmount The amount of rETH to burn.
  */
  function burn (
    uint256 _rethAmount
  ) external {
    uint256 _etherAmount = getEthValue(_rethAmount);
    _burn(msg.sender, _rethAmount);
    payable(msg.sender).transfer(_etherAmount);
  }

  /// Accept Ether deposits of collateral.
  receive () external payable { }
}

/**
  @custom:benediction DEVS BENEDICAT ET PROTEGAT CONTRACTVM MEVM
  @title MockRocketDepositPool
  @author Tim Clancy <tim-clancy.gwei>
  @custom:terry "Is this too much voodoo for the next ten centuries?"

  A mock deposit pool: it mints rETH at the current rate less a configurable
  deposit fee, and forwards the Ether to the rETH contract so burns are funded
  (as
  in the real protocol, where fee value accrues to existing holders).

  @custom:date July 23rd, 2026.
*/
contract MockRocketDepositPool {

  /// The mock rETH token minted by this pool.
  MockRETH public immutable rETH;

  /// The deposit fee in 1e18 terms; Rocket Pool mainnet uses 5e14 (0.05%).
  uint256 public depositFee;

  /**
    Construct the pool against a mock rETH token.

    @param _reth The mock rETH token to mint.
  */
  constructor (
    MockRETH _reth
  ) {
    rETH = _reth;
  }

  /**
    Set the deposit fee.

    @param _fee The new deposit fee in 1e18 terms.
  */
  function setDepositFee (
    uint256 _fee
  ) external {
    depositFee = _fee;
  }

  /**
    Deposit the Ether sent with this call, minting rETH to the caller at the
    current exchange rate, less the deposit fee.
  */
  function deposit () external payable {
    require(msg.value > 0, "invalid deposit");
    uint256 _fee = msg.value * depositFee / 1e18;
    rETH.mint(msg.sender, rETH.getRethValue(msg.value - _fee));
    (bool _ok, ) = address(rETH).call{ value: msg.value }("");
    require(_ok, "forward failed");
  }

  /**
    Retrieve the current Ether balance available in the pool.

    @return _ The Ether held by the mock rETH contract.
  */
  function getBalance () external view returns (uint256) {
    return address(rETH).balance;
  }

  /**
    Retrieve the maximum additional Ether deposit the pool will accept.

    @return _ The maximum additional Ether deposit the pool will accept.
  */
  function getMaximumDepositAmount () external pure returns (uint256) {
    return type(uint256).max;
  }
}

