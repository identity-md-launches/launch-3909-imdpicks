// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IMDPicks} from "../src/IMDPicks.sol";
import {Test} from "./utils/MiniTest.sol";
import {PicksHandler} from "./invariant/PicksHandler.sol";

/// @notice What must hold for PICKS after any sequence of valid and refused calls by its holders.
contract IMDPicksInvariantTest is Test {
    uint256 private constant SUPPLY = 1_000_000_000 * 10 ** 18;

    IMDPicks private token;
    PicksHandler private handler;

    function setUp() public {
        token = new IMDPicks();
        handler = new PicksHandler(token, address(this), SUPPLY);
    }

    /// @dev Read by forge: only the handler is called at random.
    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_supplyIsFixedAndFullyHeld() public view {
        assertEq(token.totalSupply(), SUPPLY, "the supply changed");
        (address[] memory where,,) = handler.ledger();
        uint256 sum;
        for (uint256 i; i < where.length; ++i) {
            sum += token.balanceOf(where[i]);
        }
        assertEq(sum, SUPPLY, "the balances do not add up to the supply");
    }

    /// @dev So nobody gains or loses a unit except by a transfer they made, approved or received.
    ///      Each assertion is a cheatcode call, so it is made only for a difference: this runs after
    ///      every step.
    /// forge-config: default.invariant.runs = 128
    function invariant_balancesAndAllowancesMatchTheLedger() public view {
        (address[] memory where, uint256[] memory balances, uint256[] memory allowances) = handler.ledger();
        for (uint256 i; i < where.length; ++i) {
            uint256 balance = token.balanceOf(where[i]);
            if (balance != balances[i]) {
                assertEq(balance, balances[i], "a balance is not what its transfers made it");
            }
        }
        // The actors are every place but the last, which is the token itself.
        uint256 count = where.length - 1;
        for (uint256 i; i < allowances.length; ++i) {
            uint256 left = token.allowance(where[i / count], where[i % count]);
            if (left != allowances[i]) {
                assertEq(left, allowances[i], "an allowance is not what was approved less what was spent");
            }
        }
    }

    /// @dev Tokens cannot be frozen, overspent, minted or burned: every valid call works, every other
    ///      one is refused with the right error, whatever came before.
    /// forge-config: default.invariant.runs = 128
    function invariant_validCallsWorkAndOthersAreRefused() public view {
        assertEq(handler.violation(), "", "a call did not do what it should");
    }

    /// @dev The invariants mean something only if the handler does its work: one pass over its actions
    ///      must land each of them.
    function test_theHandlerReachesEveryAction() public {
        handler.transfer(0, 1, 1_000);
        handler.transferEverything(1, 2);
        assertEq(handler.transfers(), 2, "transfers did not move tokens");
        handler.approve(2, 3, 3, 600);
        handler.approve(0, 1, 1, 0);
        handler.approve(3, 1, 2, 0);
        assertEq(handler.approvals(), 3, "approvals did not land");
        handler.transferFrom(2 * 4 + 3, 1, 250);
        handler.transferFrom(1, 4, 7);
        assertEq(handler.pulls(), 2, "allowances were not spent");
        assertEq(token.allowance(handler.actors(2), handler.actors(3)), 350, "the finite allowance");
        assertEq(token.allowance(handler.actors(0), handler.actors(1)), type(uint256).max, "the unlimited allowance");
        assertEq(token.balanceOf(address(token)), 7, "the token's own balance");

        handler.transferMoreThanHeld(1, 2, 0);
        handler.pullMoreThanAllowed(2, 3, 0, 0);
        handler.pullMoreThanHeld(1, 2, 0);
        handler.sendToZero(0, 1);
        for (uint256 i; i < 8; ++i) {
            handler.callPrivileged(i, i + 1, i, 1);
        }
        assertEq(handler.refusals(), 12, "refusals were not exercised");

        invariant_supplyIsFixedAndFullyHeld();
        invariant_balancesAndAllowancesMatchTheLedger();
        invariant_validCallsWorkAndOthersAreRefused();
    }
}
