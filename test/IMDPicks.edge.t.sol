// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IMDPicks} from "../src/IMDPicks.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Test, Vm, boundTo} from "./utils/MiniTest.sol";

/// @notice The inputs `IMDPicks.t.sol` leaves out: boundaries, repeated calls, aliased accounts,
///         malformed calldata, ether, and callers with no business calling.
contract IMDPicksEdgeTest is Test {
    uint256 private constant SUPPLY = 1_000_000_000 * 10 ** 18;
    uint256 private constant MAX = type(uint256).max;
    address private constant HOLDER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    address private constant RECIPIENT = address(0xCA11);
    address private constant BYSTANDER = address(0xB157);

    IMDPicks private token;

    function setUp() public {
        token = new IMDPicks();
    }

    // ---- construction ----

    /// @dev A launch is sent by one account and deployed by another: the factory must get the supply.
    function test_supplyGoesToTheDeployerAndNotTheTransactionOrigin() public {
        vm.prank(HOLDER, BYSTANDER);
        IMDPicks deployed = new IMDPicks();
        assertEq(deployed.balanceOf(HOLDER), SUPPLY, "the deployer");
        assertEq(deployed.balanceOf(BYSTANDER), 0, "the origin");
        assertEq(deployed.balanceOf(address(this)), 0, "the test");
        assertEq(token.balanceOf(HOLDER), 0, "another deployment");
    }

    function test_constructorRefusesEther() public {
        vm.deal(address(this), 1 ether);
        bytes memory code = type(IMDPicks).creationCode;
        address refused;
        address accepted;
        assembly ("memory-safe") {
            refused := create(1, add(code, 32), mload(code))
            accepted := create(0, add(code, 32), mload(code))
        }
        assertEq(refused, address(0), "deployed with ether it could never return");
        assertTrue(accepted.code.length != 0, "the same code without ether");
    }

    // ---- the surface ----

    /// @dev Reads the selectors out of the dispatcher (PUSH4 then EQ), so an entry point added under
    ///      any name is caught, not only the names a test thinks to try.
    function test_dispatcherHasTheNineErc20FunctionsAndNothingElse() public view {
        bytes memory code = address(token).code;
        uint256 found;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op < 0x60 || op > 0x7f) continue;
            if (op == 0x63 && i + 5 < code.length && code[i + 5] == 0x14) {
                assertTrue(_isErc20(_selectorAt(code, i + 1)), "an entry point that is not ERC-20");
                ++found;
            }
            i += op - 0x5f;
        }
        assertEq(found, 9, "the number of entry points");
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_anyOtherSelectorIsRefused(bytes4 selector, bytes calldata args, bool asDeployer) public {
        if (_isErc20(selector)) selector = 0xffffffff;
        address caller = asDeployer ? address(this) : HOLDER;
        _refused(caller, 0, abi.encodePacked(selector, args), "");
        assertEq(token.totalSupply(), SUPPLY, "the supply");
        assertEq(token.balanceOf(address(this)), SUPPLY, "the deployer's balance");
    }

    function test_etherIsRefusedByEveryRoute() public {
        vm.deal(address(this), 1 ether);
        _refused(address(this), 1, "", "");
        _refused(address(this), 1, abi.encodeCall(token.transfer, (HOLDER, 1)), "");
        _refused(address(this), 1, abi.encodeCall(token.approve, (SPENDER, 1)), "");
        _refused(address(this), 1, abi.encodeCall(token.transferFrom, (address(this), HOLDER, 0)), "");
        _refused(address(this), 0, "", "");
        assertEq(address(token).balance, 0, "ether was kept");
        assertEq(token.balanceOf(HOLDER), 0, "tokens moved");
        assertEq(token.allowance(address(this), SPENDER), 0, "an approval was left");
    }

    function test_malformedCalldataIsRefused() public {
        bytes memory good = abi.encodeCall(token.transfer, (HOLDER, 256));
        // One byte short: must not be padded into a different amount.
        bytes memory short = new bytes(good.length - 1);
        for (uint256 i; i < short.length; ++i) {
            short[i] = good[i];
        }
        _refused(address(this), 0, short, "");
        // An address with bits above its 160: must not be truncated into a valid one.
        uint256 dirty = (1 << 160) | uint160(HOLDER);
        _refused(address(this), 0, abi.encodeWithSelector(token.transfer.selector, dirty, 1), "");
        _refused(address(this), 0, abi.encodeWithSelector(token.approve.selector, dirty, 1), "");
        assertEq(token.balanceOf(address(this)), SUPPLY, "tokens moved");
    }

    // ---- transfer ----

    function test_transferRefusesOneMoreThanTheSupplyAndTheMaximum() public {
        _refused(address(this), 0, abi.encodeCall(token.transfer, (HOLDER, SUPPLY + 1)), _short(SUPPLY, SUPPLY + 1));
        _refused(address(this), 0, abi.encodeCall(token.transfer, (HOLDER, MAX)), _short(SUPPLY, MAX));
        assertEq(token.balanceOf(HOLDER), 0, "tokens moved");
    }

    function test_selfTransferCannotCreateTokensOrExceedTheBalance() public {
        _refused(
            address(this), 0, abi.encodeCall(token.transfer, (address(this), SUPPLY + 1)), _short(SUPPLY, SUPPLY + 1)
        );
        token.transfer(address(this), 1);
        token.transfer(address(this), 0);
        assertEq(token.balanceOf(address(this)), SUPPLY, "a self transfer changed the balance");
    }

    function test_repeatingATransferOfEverythingFails() public {
        token.transfer(HOLDER, SUPPLY);
        _refused(address(this), 0, abi.encodeCall(token.transfer, (HOLDER, SUPPLY)), _short(0, SUPPLY));
        assertEq(token.balanceOf(HOLDER), SUPPLY, "the second transfer counted");
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_transferMovesExactlyTheAmountToAnyAddress(address to, uint256 amount) public {
        if (to == address(0) || to == address(this) || to == BYSTANDER) to = HOLDER;
        amount = boundTo(amount, 0, SUPPLY - 7);
        token.transfer(BYSTANDER, 7);

        vm.recordLogs();
        assertTrue(token.transfer(to, amount), "returned false");
        _oneTransferLogged(address(this), to, amount);
        assertEq(token.balanceOf(to), amount, "arrived");
        assertEq(token.balanceOf(address(this)), SUPPLY - 7 - amount, "left");
        assertEq(token.balanceOf(BYSTANDER), 7, "an uninvolved holder");
        assertEq(token.totalSupply(), SUPPLY, "the supply");
    }

    /// @dev Splitting a transfer gains and loses nothing, and sending it all back restores the start.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_splitTransfersAddUpAndRoundTrip(uint256 first, uint256 second) public {
        first = boundTo(first, 0, SUPPLY);
        second = boundTo(second, 0, SUPPLY - first);
        token.transfer(HOLDER, first);
        token.transfer(HOLDER, second);
        assertEq(token.balanceOf(HOLDER), first + second, "the parts");
        vm.prank(HOLDER);
        token.transfer(address(this), first + second);
        assertEq(token.balanceOf(HOLDER), 0, "left behind");
        assertEq(token.balanceOf(address(this)), SUPPLY, "the round trip");
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_transferAboveTheBalanceIsRefused(uint256 balance, uint256 amount) public {
        balance = boundTo(balance, 0, SUPPLY);
        amount = boundTo(amount, balance + 1, MAX);
        token.transfer(HOLDER, balance);
        bytes memory reason =
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, HOLDER, balance, amount);
        _refused(HOLDER, 0, abi.encodeCall(token.transfer, (RECIPIENT, amount)), reason);
        assertEq(token.balanceOf(HOLDER), balance, "the sender");
        assertEq(token.balanceOf(RECIPIENT), 0, "the recipient");
    }

    // ---- approve and transferFrom ----

    function test_anAllowanceIsSpentOnceAndReplacedNotAdded() public {
        token.approve(SPENDER, 100);
        _pull(address(this), RECIPIENT, 100);
        _refused(
            SPENDER, 0, abi.encodeCall(token.transferFrom, (address(this), RECIPIENT, 100)), _overAllowance(0, 100)
        );
        token.approve(SPENDER, 100);
        _pull(address(this), RECIPIENT, 40);
        token.approve(SPENDER, 50);
        assertEq(token.allowance(address(this), SPENDER), 50, "a new approval must replace what was left");
        assertEq(token.balanceOf(RECIPIENT), 140, "pulled");
    }

    /// @dev Only the maximum is unlimited; one below it is an ordinary allowance.
    function test_oneBelowTheMaximumIsAFiniteAllowance() public {
        token.approve(SPENDER, MAX - 1);
        _pull(address(this), RECIPIENT, 3);
        assertEq(token.allowance(address(this), SPENDER), MAX - 4, "the allowance");
    }

    function test_anUnlimitedAllowanceStopsAtTheBalance() public {
        token.approve(SPENDER, MAX);
        _refused(
            SPENDER,
            0,
            abi.encodeCall(token.transferFrom, (address(this), RECIPIENT, SUPPLY + 1)),
            _short(SUPPLY, SUPPLY + 1)
        );
        _refused(SPENDER, 0, abi.encodeCall(token.transferFrom, (address(this), RECIPIENT, MAX)), _short(SUPPLY, MAX));
        _pull(address(this), RECIPIENT, SUPPLY);
        _refused(SPENDER, 0, abi.encodeCall(token.transferFrom, (address(this), RECIPIENT, 1)), _short(0, 1));
        assertEq(token.balanceOf(RECIPIENT), SUPPLY, "pulled");
    }

    function test_anApprovalOutlivesAnEmptyBalanceAndNeverSpendsTheSpendersTokens() public {
        vm.prank(HOLDER);
        token.approve(SPENDER, 10);
        token.transfer(SPENDER, 5);
        bytes memory reason = abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, HOLDER, 0, 10);
        _refused(SPENDER, 0, abi.encodeCall(token.transferFrom, (HOLDER, RECIPIENT, 10)), reason);
        token.transfer(HOLDER, 10);
        _pull(HOLDER, RECIPIENT, 10);
        assertEq(token.balanceOf(SPENDER), 5, "the spender's own tokens");
        assertEq(token.balanceOf(RECIPIENT), 10, "pulled");
        assertEq(token.allowance(HOLDER, SPENDER), 0, "the allowance");
    }

    /// @dev Holding the tokens is not an approval: `transferFrom` on oneself needs one like any other.
    function test_transferFromOneselfNeedsAndSpendsAnAllowance() public {
        bytes memory data = abi.encodeCall(token.transferFrom, (address(this), HOLDER, 4));
        _refused(
            address(this),
            0,
            data,
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(this), 0, 4)
        );
        token.approve(address(this), 6);
        assertTrue(token.transferFrom(address(this), HOLDER, 4), "returned false");
        assertEq(token.allowance(address(this), address(this)), 2, "the allowance");
        assertEq(token.balanceOf(HOLDER), 4, "moved");
    }

    function test_transferFromBackToTheOwnerSpendsTheAllowanceOnly() public {
        token.approve(SPENDER, 9);
        _pull(address(this), address(this), 9);
        assertEq(token.allowance(address(this), SPENDER), 0, "the allowance");
        assertEq(token.balanceOf(address(this)), SUPPLY, "the balance");
    }

    function test_transferFromToZeroIsRefusedAndRestoresTheAllowance() public {
        token.approve(SPENDER, 9);
        _refused(
            SPENDER,
            0,
            abi.encodeCall(token.transferFrom, (address(this), address(0), 9)),
            abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0))
        );
        assertEq(token.allowance(address(this), SPENDER), 9, "the allowance");
        assertEq(token.balanceOf(address(this)), SUPPLY, "the balance");
        assertEq(token.balanceOf(address(0)), 0, "burned");
        assertEq(token.totalSupply(), SUPPLY, "the supply");
    }

    /// @dev Moving from the zero address would be a mint; even a zero amount must not log one.
    function test_transferFromTheZeroAddressIsRefusedForAnyAmount() public {
        _refused(
            SPENDER,
            0,
            abi.encodeCall(token.transferFrom, (address(0), RECIPIENT, 0)),
            abi.encodeWithSelector(IERC20Errors.ERC20InvalidApprover.selector, address(0))
        );
        _refused(SPENDER, 0, abi.encodeCall(token.transferFrom, (address(0), RECIPIENT, 1)), _overAllowance(0, 1));
        assertEq(token.totalSupply(), SUPPLY, "the supply");
    }

    /// @dev Any finite allowance and any amount within it: the event, both balances and the remainder.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_transferFromSpendsExactlyTheAmount(uint256 allowance, uint256 amount) public {
        allowance = boundTo(allowance, 0, MAX - 1);
        amount = boundTo(amount, 0, allowance < SUPPLY ? allowance : SUPPLY);
        token.approve(SPENDER, allowance);
        _pull(address(this), RECIPIENT, amount);
        assertEq(token.allowance(address(this), SPENDER), allowance - amount, "the allowance");
        assertEq(token.balanceOf(RECIPIENT), amount, "arrived");
        assertEq(token.balanceOf(address(this)), SUPPLY - amount, "left");
        assertEq(token.balanceOf(SPENDER), 0, "the spender");
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_transferFromAboveTheAllowanceIsRefused(uint256 allowance, uint256 amount) public {
        allowance = boundTo(allowance, 0, MAX - 1);
        amount = boundTo(amount, allowance + 1, MAX);
        token.approve(SPENDER, allowance);
        _refused(
            SPENDER,
            0,
            abi.encodeCall(token.transferFrom, (address(this), RECIPIENT, amount)),
            _overAllowance(allowance, amount)
        );
        assertEq(token.allowance(address(this), SPENDER), allowance, "the allowance");
        assertEq(token.balanceOf(RECIPIENT), 0, "tokens moved");
    }

    // ---- helpers ----

    /// @dev `SPENDER` pulls `amount`, which must return true and log one `Transfer` and nothing else.
    function _pull(address from, address to, uint256 amount) private {
        vm.recordLogs();
        vm.prank(SPENDER);
        assertTrue(token.transferFrom(from, to, amount), "transferFrom returned false");
        _oneTransferLogged(from, to, amount);
    }

    function _oneTransferLogged(address from, address to, uint256 amount) private {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "the number of events");
        assertEq(logs[0].emitter, address(token), "the emitter");
        assertEq(logs[0].topics.length, 3, "the indexed fields");
        assertEq(logs[0].topics[0], IERC20.Transfer.selector, "the event");
        assertEq(logs[0].topics[1], bytes32(uint256(uint160(from))), "from");
        assertEq(logs[0].topics[2], bytes32(uint256(uint160(to))), "to");
        assertEq(logs[0].data, abi.encode(amount), "the amount");
    }

    /// @dev The call must revert with exactly `reason`; empty means a revert without data.
    function _refused(address caller, uint256 value, bytes memory data, bytes memory reason) private {
        vm.prank(caller);
        (bool ok, bytes memory returned) = address(token).call{value: value}(data);
        assertFalse(ok, "the call was accepted");
        assertEq(returned, reason, "the revert reason");
    }

    function _short(uint256 balance, uint256 needed) private view returns (bytes memory) {
        return abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(this), balance, needed);
    }

    function _overAllowance(uint256 allowance, uint256 needed) private pure returns (bytes memory) {
        return abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, allowance, needed);
    }

    function _selectorAt(bytes memory code, uint256 at) private pure returns (bytes4 selector) {
        assembly ("memory-safe") {
            selector := mload(add(add(code, 32), at))
        }
    }

    function _isErc20(bytes4 selector) private view returns (bool) {
        return selector == token.name.selector || selector == token.symbol.selector
            || selector == token.decimals.selector || selector == token.totalSupply.selector
            || selector == token.balanceOf.selector || selector == token.allowance.selector
            || selector == token.transfer.selector || selector == token.approve.selector
            || selector == token.transferFrom.selector;
    }
}
