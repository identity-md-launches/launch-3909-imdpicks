// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IMDPicks} from "../src/IMDPicks.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @notice PICKS reads no `gasleft()`, forwards no fixed gas and catches no failed call. These tests
///         show the consequence: every state-changing entry point does its whole work at the lowest
///         gas limit at which it does not revert, which is what a wallet sends.
contract IMDPicksWalletGasTest is WalletGas {
    address private constant HOLDER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    address private constant RECIPIENT = address(0xCA11);

    IMDPicks private token;

    function setUp() public {
        token = new IMDPicks();
        token.transfer(HOLDER, 1_000e18);
        vm.prank(HOLDER);
        token.approve(SPENDER, 100e18);
    }

    function test_transferToANewHolder() public {
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(token.transfer, (RECIPIENT, 1e18)));
    }

    /// @dev Clearing the sender's balance earns a refund, so the limit exceeds the gas charged.
    function test_transferOfTheWholeBalance() public {
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(token.transfer, (RECIPIENT, 1_000e18)));
    }

    function test_transferOfZero() public {
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(token.transfer, (RECIPIENT, 0)));
    }

    function test_approveAndRevoke() public {
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(token.approve, (RECIPIENT, 5)));
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(token.approve, (SPENDER, 0)));
    }

    function test_transferFromPartAndAllOfAnAllowance() public {
        assertSameAtWalletGas(SPENDER, address(token), abi.encodeCall(token.transferFrom, (HOLDER, RECIPIENT, 1)));
        assertSameAtWalletGas(SPENDER, address(token), abi.encodeCall(token.transferFrom, (HOLDER, RECIPIENT, 100e18)));
    }

    function test_transferFromWithAnUnlimitedAllowance() public {
        vm.prank(HOLDER);
        token.approve(SPENDER, type(uint256).max);
        assertSameAtWalletGas(SPENDER, address(token), abi.encodeCall(token.transferFrom, (HOLDER, RECIPIENT, 1e18)));
    }
}
