// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IMDPicks} from "../src/IMDPicks.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

/// @dev Only the Foundry cheatcodes used by this suite.
interface Vm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes calldata reason) external;
}

contract IMDPicksTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant SUPPLY = 10 ** 27;
    address private constant HOLDER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    address private constant RECIPIENT = address(0xCA11);

    IMDPicks private token;

    function setUp() public {
        token = new IMDPicks();
    }

    function testMetadataAndInitialBalances() public view {
        assert(keccak256(bytes(token.name())) == keccak256("IMDPicks"));
        assert(keccak256(bytes(token.symbol())) == keccak256("PICKS"));
        assert(token.decimals() == 18);
        assert(token.totalSupply() == SUPPLY);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(HOLDER) == 0);
        assert(token.balanceOf(address(token)) == 0);
    }

    function testCreate2EmitsExactlyOneMintToDeployingContract() public {
        vm.recordLogs();
        IMDPicks deployed = new IMDPicks{salt: keccak256("factory test")}();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assert(logs.length == 1);
        assert(logs[0].emitter == address(deployed));
        assert(logs[0].topics.length == 3);
        assert(logs[0].topics[0] == IERC20.Transfer.selector);
        assert(logs[0].topics[1] == bytes32(0));
        assert(logs[0].topics[2] == bytes32(uint256(uint160(address(this)))));
        assert(abi.decode(logs[0].data, (uint256)) == SUPPLY);
        assert(deployed.balanceOf(address(this)) == SUPPLY);
        assert(deployed.totalSupply() == SUPPLY);
    }

    function testNeitherDeployerNorHolderCanMintAgain() public {
        assert(token.transfer(HOLDER, 1));
        bytes memory mint = abi.encodeWithSignature("mint(address,uint256)", HOLDER, 1);
        (bool minted,) = address(token).call(mint);
        assert(!minted);
        vm.prank(HOLDER);
        (minted,) = address(token).call(mint);
        assert(!minted);
        assert(token.balanceOf(HOLDER) == 1);
        assert(token.totalSupply() == SUPPLY);
    }

    // Exercise the token transfers only. The launch factory and the pool handle their own accounting.
    function testDistributionClaimAndPoolTransfersAreExact() public {
        address distributor = address(0xD157);
        address poolManager = address(0x9001);
        uint256 swarm = 100_000_000e18;
        uint256 pool = 800_000_000e18;
        uint256 remainder = 100_000_000e18;

        assert(token.transfer(distributor, swarm));
        assert(token.transfer(poolManager, pool));
        assert(token.transfer(RECIPIENT, remainder));
        assert(token.balanceOf(address(this)) == 0);
        assert(token.balanceOf(distributor) == swarm);
        assert(token.balanceOf(poolManager) == pool);
        assert(token.balanceOf(RECIPIENT) == remainder);

        vm.prank(distributor);
        assert(token.transfer(HOLDER, swarm));
        assert(token.balanceOf(distributor) == 0);
        assert(token.balanceOf(HOLDER) == swarm);

        uint256 trade = 17e18 + 1;
        vm.prank(poolManager);
        assert(token.transfer(SPENDER, trade));
        assert(token.balanceOf(SPENDER) == trade);
        assert(token.balanceOf(poolManager) == pool - trade);
        vm.prank(SPENDER);
        assert(token.transfer(poolManager, trade));
        assert(token.balanceOf(SPENDER) == 0);
        assert(token.balanceOf(poolManager) == pool);
        assert(token.totalSupply() == SUPPLY);
    }

    function testZeroAndSelfTransfersEmitEventsAndPreserveBalances() public {
        vm.expectEmit(true, true, false, true, address(token));
        emit IERC20.Transfer(HOLDER, RECIPIENT, 0);
        vm.prank(HOLDER);
        assert(token.transfer(RECIPIENT, 0));

        vm.expectEmit(true, true, false, true, address(token));
        emit IERC20.Transfer(address(this), address(this), SUPPLY);
        assert(token.transfer(address(this), SUPPLY));
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(RECIPIENT) == 0);
        assert(token.balanceOf(HOLDER) == 0);
    }

    function testDeployerCannotTakeTokensBackWithoutApproval() public {
        assert(token.transfer(HOLDER, SUPPLY));
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(this), 0, 1));
        token.transferFrom(HOLDER, address(this), 1);
        assert(token.balanceOf(HOLDER) == SUPPLY);
        vm.prank(HOLDER);
        assert(token.transfer(RECIPIENT, SUPPLY));
        assert(token.balanceOf(RECIPIENT) == SUPPLY);
    }

    function testApprovalReplacementAndRevocation() public {
        vm.expectEmit(true, true, false, true, address(token));
        emit IERC20.Approval(address(this), SPENDER, 20);
        assert(token.approve(SPENDER, 20));
        assert(token.approve(SPENDER, 8));
        assert(token.allowance(address(this), SPENDER) == 8);
        assert(token.approve(SPENDER, 0));

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, 0, 1));
        vm.prank(SPENDER);
        token.transferFrom(address(this), RECIPIENT, 1);
        assert(token.allowance(address(this), SPENDER) == 0);
        assert(token.balanceOf(address(this)) == SUPPLY);
    }

    function testApprovalIsSpecificToBothHolderAndSpender() public {
        assert(token.transfer(HOLDER, 10));
        vm.prank(HOLDER);
        assert(token.approve(SPENDER, 5));

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, RECIPIENT, 0, 5));
        vm.prank(RECIPIENT);
        token.transferFrom(HOLDER, RECIPIENT, 5);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, 0, 5));
        vm.prank(SPENDER);
        token.transferFrom(address(this), RECIPIENT, 5);

        assert(token.allowance(HOLDER, SPENDER) == 5);
        assert(token.balanceOf(HOLDER) == 10);
        assert(token.balanceOf(RECIPIENT) == 0);
    }

    function testMaximumAllowanceIsNotDecremented() public {
        assert(token.approve(SPENDER, type(uint256).max));
        vm.prank(SPENDER);
        assert(token.transferFrom(address(this), HOLDER, 1));
        assert(token.allowance(address(this), SPENDER) == type(uint256).max);
        assert(token.balanceOf(HOLDER) == 1);
    }

    function testRejectsZeroRecipientAndSpender() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)));
        token.transfer(address(0), 1);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSpender.selector, address(0)));
        token.approve(address(0), 1);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.totalSupply() == SUPPLY);
    }

    function testInsufficientBalanceRevertsAndRestoresAllowance() public {
        bytes memory reason = abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, HOLDER, 0, 1);
        vm.expectRevert(reason);
        vm.prank(HOLDER);
        token.transfer(RECIPIENT, 1);

        vm.prank(HOLDER);
        assert(token.approve(SPENDER, 1));
        vm.expectRevert(reason);
        vm.prank(SPENDER);
        token.transferFrom(HOLDER, RECIPIENT, 1);
        assert(token.allowance(HOLDER, SPENDER) == 1);
        assert(token.balanceOf(RECIPIENT) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function testFuzzTransfersConserveSupply(uint256 amount, uint256 spent) public {
        amount %= SUPPLY + 1;
        spent %= amount + 1;
        assert(token.transfer(HOLDER, amount));
        vm.prank(HOLDER);
        assert(token.approve(SPENDER, amount));

        vm.expectEmit(true, true, false, true, address(token));
        emit IERC20.Transfer(HOLDER, RECIPIENT, spent);
        vm.prank(SPENDER);
        assert(token.transferFrom(HOLDER, RECIPIENT, spent));
        assert(token.allowance(HOLDER, SPENDER) == amount - spent);
        assert(token.balanceOf(address(this)) == SUPPLY - amount);
        assert(token.balanceOf(HOLDER) == amount - spent);
        assert(token.balanceOf(RECIPIENT) == spent);
        assert(token.balanceOf(SPENDER) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function testFuzzCannotOverspendAllowance(uint256 approved) public {
        approved %= SUPPLY;
        assert(token.approve(SPENDER, approved));
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, approved, approved + 1)
        );
        vm.prank(SPENDER);
        token.transferFrom(address(this), RECIPIENT, approved + 1);
        assert(token.allowance(address(this), SPENDER) == approved);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(RECIPIENT) == 0);
    }
}
