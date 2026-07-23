// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev Minimal stand-in for Rocket Pool's eternal storage.
contract MockRocketStorage {
    mapping(bytes32 => address) internal addresses;

    function setAddress(bytes32 key, address value) external {
        addresses[key] = value;
    }

    function getAddress(bytes32 key) external view returns (address) {
        return addresses[key];
    }
}

/// @dev Mock rETH mirroring the real token's semantics: non-rebasing, with a
///      settable exchange rate, floor-division value math identical in shape
///      to RocketTokenRETH, and burn() paying out with a 2300-gas `transfer`
///      exactly like the real contract — so tests catch receive() functions
///      that are too expensive.
contract MockRETH is ERC20 {
    /// @dev ETH per 1e18 rETH.
    uint256 public rate = 1e18;

    constructor() ERC20("Rocket Pool ETH", "rETH") {}

    function setRate(uint256 newRate) external {
        rate = newRate;
    }

    function getExchangeRate() external view returns (uint256) {
        return rate;
    }

    function getEthValue(uint256 rethAmount) public view returns (uint256) {
        return rethAmount * rate / 1e18;
    }

    function getRethValue(uint256 ethAmount) public view returns (uint256) {
        return ethAmount * 1e18 / rate;
    }

    function getTotalCollateral() external view returns (uint256) {
        return address(this).balance;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function burn(uint256 rethAmount) external {
        uint256 ethAmount = getEthValue(rethAmount);
        _burn(msg.sender, rethAmount);
        payable(msg.sender).transfer(ethAmount);
    }

    receive() external payable {}
}

/// @dev Mock deposit pool: mints rETH at the current rate less a configurable
///      deposit fee, and forwards the ETH to the rETH contract so burns are
///      funded (as in the real protocol, fee value accrues to existing holders).
contract MockRocketDepositPool {
    MockRETH public immutable rETH;
    /// @dev Fee in 1e18 terms; Rocket Pool mainnet currently uses 5e14 (0.05%).
    uint256 public depositFee;

    constructor(MockRETH reth) {
        rETH = reth;
    }

    function setDepositFee(uint256 fee) external {
        depositFee = fee;
    }

    function deposit() external payable {
        require(msg.value > 0, "invalid deposit");
        uint256 fee = msg.value * depositFee / 1e18;
        rETH.mint(msg.sender, rETH.getRethValue(msg.value - fee));
        (bool ok,) = address(rETH).call{value: msg.value}("");
        require(ok, "forward failed");
    }

    function getBalance() external view returns (uint256) {
        return address(rETH).balance;
    }

    function getMaximumDepositAmount() external pure returns (uint256) {
        return type(uint256).max;
    }
}
