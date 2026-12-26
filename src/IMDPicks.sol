// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Fixed-supply ERC-20 with 18 decimals. The deployer receives the entire supply.
contract IMDPicks is ERC20 {
    uint256 private constant SUPPLY = 1_000_000_000e18;

    constructor() ERC20("IMDPicks", "PICKS") {
        _mint(msg.sender, SUPPLY);
    }
}
