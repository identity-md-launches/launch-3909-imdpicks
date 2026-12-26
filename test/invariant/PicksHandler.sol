// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {VM, boundTo} from "../utils/MiniTest.sol";

/// @notice Drives PICKS with a few holders and keeps its own ledger of what each one should hold and
///         have approved. The token must agree with that ledger after every call.
/// @dev forge ignores a handler that reverts, so nothing here relies on a revert to report a problem:
///      calls are made at low level and the first surprise is kept in `violation`, which an invariant
///      reads.
contract PicksHandler {
    IERC20 public immutable token;

    /// @dev Everyone who acts. The deployer is the first, with no more rights than the others.
    address[] public actors;
    /// @dev Everywhere tokens can go: the actors and the token contract itself.
    address[] public places;

    mapping(address => uint256) public held;
    mapping(address => mapping(address => uint256)) public allowed;

    string public violation;

    uint256 public transfers;
    uint256 public pulls;
    uint256 public approvals;
    uint256 public refusals;

    constructor(IERC20 token_, address deployer, uint256 supply) {
        token = token_;
        actors.push(deployer);
        actors.push(address(0xA11CE));
        actors.push(address(0xB0B));
        actors.push(address(0xCA11));
        for (uint256 i; i < actors.length; ++i) {
            places.push(actors[i]);
        }
        places.push(address(token_));
        held[deployer] = supply;
    }

    /// @dev The whole ledger in one call; the invariants read it after every step.
    /// @return where Every address tokens can be at, the actors first.
    /// @return balances What each of `where` should hold.
    /// @return allowances What each actor should have approved to each, owner by owner.
    function ledger()
        external
        view
        returns (address[] memory where, uint256[] memory balances, uint256[] memory allowances)
    {
        where = places;
        balances = new uint256[](where.length);
        for (uint256 i; i < where.length; ++i) {
            balances[i] = held[where[i]];
        }
        uint256 count = actors.length;
        allowances = new uint256[](count * count);
        for (uint256 i; i < allowances.length; ++i) {
            allowances[i] = allowed[where[i / count]][where[i % count]];
        }
    }

    // ---- calls that must succeed ----

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _holder(fromSeed);
        _transfer(from, _place(toSeed), boundTo(amount, 0, held[from]));
    }

    function transferEverything(uint256 fromSeed, uint256 toSeed) external {
        address from = _holder(fromSeed);
        _transfer(from, _place(toSeed), held[from]);
    }

    function approve(uint256 ownerSeed, uint256 spenderSeed, uint256 kind, uint256 amount) external {
        address owner = _actor(ownerSeed);
        address spender = _actor(spenderSeed);
        kind %= 6;
        // Zero, unlimited and one below unlimited are the edges; the rest is of the order of a balance.
        if (kind == 0) amount = 0;
        else if (kind == 1) amount = type(uint256).max;
        else if (kind == 2) amount = type(uint256).max - 1;
        else amount = boundTo(amount, 1, held[owner] + 1);
        if (_succeeds(owner, abi.encodeCall(IERC20.approve, (spender, amount)), "a valid approve failed")) {
            allowed[owner][spender] = amount;
            ++approvals;
        }
    }

    function transferFrom(uint256 pairSeed, uint256 toSeed, uint256 amount) external {
        (address owner, address spender) = _approvedPair(pairSeed);
        address to = _place(toSeed);
        uint256 allowance = allowed[owner][spender];
        amount = boundTo(amount, 0, allowance < held[owner] ? allowance : held[owner]);
        bytes memory data = abi.encodeCall(IERC20.transferFrom, (owner, to, amount));
        if (_succeeds(spender, data, "a valid transferFrom failed")) {
            if (allowance != type(uint256).max) allowed[owner][spender] = allowance - amount;
            held[owner] -= amount;
            held[to] += amount;
            if (amount != 0) ++pulls;
        }
    }

    // ---- calls that must fail and change nothing ----

    function transferMoreThanHeld(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _actor(fromSeed);
        amount = boundTo(amount, held[from] + 1, type(uint256).max);
        _refused(
            from,
            abi.encodeCall(IERC20.transfer, (_place(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, from, held[from], amount),
            "a transfer above the balance"
        );
    }

    function pullMoreThanAllowed(uint256 ownerSeed, uint256 spenderSeed, uint256 toSeed, uint256 amount) external {
        address owner = _actor(ownerSeed);
        address spender = _actor(spenderSeed);
        uint256 allowance = allowed[owner][spender];
        if (allowance == type(uint256).max) return;
        amount = boundTo(amount, allowance + 1, type(uint256).max);
        _refused(
            spender,
            abi.encodeCall(IERC20.transferFrom, (owner, _place(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, spender, allowance, amount),
            "a transferFrom above the allowance"
        );
    }

    function pullMoreThanHeld(uint256 pairSeed, uint256 toSeed, uint256 amount) external {
        (address owner, address spender) = _approvedPair(pairSeed);
        uint256 allowance = allowed[owner][spender];
        if (allowance <= held[owner]) return;
        amount = boundTo(amount, held[owner] + 1, allowance);
        _refused(
            spender,
            abi.encodeCall(IERC20.transferFrom, (owner, _place(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, owner, held[owner], amount),
            "a transferFrom above the balance"
        );
    }

    /// @dev Burning by sending to zero would shrink a supply that is meant to be fixed.
    function sendToZero(uint256 fromSeed, uint256 amount) external {
        address from = _holder(fromSeed);
        _refused(
            from,
            abi.encodeCall(IERC20.transfer, (address(0), boundTo(amount, 0, held[from]))),
            abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)),
            "a transfer to the zero address"
        );
    }

    /// @dev PICKS has no entry point beyond ERC-20, so each of these must be refused for everybody.
    function callPrivileged(uint256 callerSeed, uint256 victimSeed, uint256 which, uint256 amount) external {
        string[8] memory signatures = [
            "mint(address,uint256)",
            "burn(address,uint256)",
            "burnFrom(address,uint256)",
            "seize(address,uint256)",
            "setBalance(address,uint256)",
            "increaseAllowance(address,uint256)",
            "transferOwnership(address)",
            "freeze(address)"
        ];
        _refused(
            _actor(callerSeed),
            abi.encodeWithSignature(signatures[which % 8], _actor(victimSeed), amount),
            "",
            "a call outside ERC-20"
        );
    }

    // ---- helpers ----

    function _transfer(address from, address to, uint256 amount) private {
        if (_succeeds(from, abi.encodeCall(IERC20.transfer, (to, amount)), "a valid transfer failed")) {
            held[from] -= amount;
            held[to] += amount;
            if (amount != 0) ++transfers;
        }
    }

    function _succeeds(address from, bytes memory data, string memory reason) private returns (bool) {
        VM.prank(from);
        (bool ok, bytes memory returned) = address(token).call(data);
        if (ok && keccak256(returned) == keccak256(abi.encode(true))) return true;
        _report(reason);
        return false;
    }

    function _refused(address from, bytes memory data, bytes memory expected, string memory what) private {
        VM.prank(from);
        (bool ok, bytes memory returned) = address(token).call(data);
        if (ok) _report(string.concat(what, " was accepted"));
        else if (keccak256(returned) != keccak256(expected)) _report(string.concat(what, " gave the wrong error"));
        else ++refusals;
    }

    function _report(string memory reason) private {
        if (bytes(violation).length == 0) violation = reason;
    }

    function _actor(uint256 seed) private view returns (address) {
        return actors[seed % actors.length];
    }

    function _place(uint256 seed) private view returns (address) {
        return places[seed % places.length];
    }

    /// @dev The first actor from `seed` on that holds something; the one at `seed` if none does.
    function _holder(uint256 seed) private view returns (address) {
        uint256 count = actors.length;
        for (uint256 i; i < count; ++i) {
            address candidate = actors[(seed % count + i) % count];
            if (held[candidate] != 0) return candidate;
        }
        return actors[seed % count];
    }

    /// @dev The first pair from `seed` on with an allowance over a balance; otherwise the one at `seed`.
    function _approvedPair(uint256 seed) private view returns (address owner, address spender) {
        uint256 count = actors.length;
        uint256 pairs = count * count;
        for (uint256 i; i < pairs; ++i) {
            uint256 pair = (seed % pairs + i) % pairs;
            (owner, spender) = (actors[pair / count], actors[pair % count]);
            if (allowed[owner][spender] != 0 && held[owner] != 0) return (owner, spender);
        }
        return (actors[seed % pairs / count], actors[seed % pairs % count]);
    }
}
