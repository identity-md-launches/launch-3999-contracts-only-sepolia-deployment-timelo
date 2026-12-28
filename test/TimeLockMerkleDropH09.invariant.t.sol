// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {CommonBase} from "forge-std/Base.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {TimeLockMerkleDropH09 as Drop} from "src/TimeLockMerkleDropH09.sol";
import {H09Fixture, UNLOCK, EXPIRY, OWNER, LEAF_COUNT, treeLeaf, treeProof, treeRoot} from "./H09Fixture.sol";

uint256 constant INDEX_COUNT = 8;

contract H09Handler is CommonBase, StdUtils {
    Drop private immutable drop;
    address[2] private actors;
    address payable[2] private recipients;

    // Revisit the same indexes often, including both sides of a word boundary and the final word.
    uint256[INDEX_COUNT] public indexes =
        [uint256(0), 1, 254, 255, 256, 257, type(uint256).max - 1, type(uint256).max];

    struct FirstClaim {
        address claimant;
        uint256 timestamp;
        bytes32 leaf;
    }
    mapping(uint256 => FirstClaim) public firstClaim;

    uint256 public donated;
    uint256 public pending;
    uint256[2] public paid;

    // The invariant runner may discard a reverting handler. Keep unexpected outcomes until checked.
    bool public donationFailed;
    bool public claimMismatch;
    bool public sweepMismatch;

    constructor(Drop vault, address[2] memory callers, address payable[2] memory payees) {
        drop = vault;
        actors = callers;
        recipients = payees;
    }

    function advanceTime(uint256 step) external {
        uint256 current = vm.getBlockTimestamp();
        if (current < UNLOCK) {
            vm.warp(UNLOCK);
        } else if (current == EXPIRY - 1) {
            vm.warp(EXPIRY);
        } else {
            uint256 next = current + _bound(step, 1 hours, 8 hours);
            if (current < EXPIRY && next >= EXPIRY) next = EXPIRY - 1;
            vm.warp(next);
        }
    }

    function donate(bool fromBob, uint256 amount) external {
        amount = _bound(amount, 0, 10 ether);
        vm.prank(actors[fromBob ? 1 : 0]);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) {
            donationFailed = true;
            return;
        }
        donated += amount;
        pending += amount;
    }

    function claim(uint256 indexSeed, bool fromBob, bool valid, uint256 proofSeed) external {
        uint256 index = indexes[_bound(indexSeed, 0, indexes.length - 1)];
        address caller = actors[fromBob ? 1 : 0];
        (bytes32 leaf, bytes32[] memory proof) = valid ? _member(proofSeed) : _nonMember(proofSeed);
        bytes4 expectedError;
        if (block.timestamp < UNLOCK) expectedError = Drop.NotYetUnlocked.selector;
        else if (block.timestamp >= EXPIRY) expectedError = Drop.DropExpired.selector;
        else if (firstClaim[index].timestamp != 0) expectedError = Drop.AlreadyClaimed.selector;
        else if (!valid) expectedError = Drop.InvalidProof.selector;

        bytes memory data = abi.encodeCall(drop.claim, (index, leaf, proof));
        if (!_matches(caller, data, expectedError)) {
            claimMismatch = true;
        } else if (expectedError == 0) {
            firstClaim[index] = FirstClaim(caller, block.timestamp, leaf);
        }
    }

    function sweep(bool toSecond) external {
        uint256 id = toSecond ? 1 : 0;
        bytes4 expectedError = block.timestamp < EXPIRY ? Drop.NotYetExpired.selector : bytes4(0);
        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (recipients[id]));
        if (!_matches(OWNER, data, expectedError)) {
            sweepMismatch = true;
        } else if (expectedError == 0) {
            paid[id] += pending;
            pending = 0;
        }
    }

    function rejectedSweep(uint256 reasonSeed, bool useBob) external {
        uint256 reason = _bound(reasonSeed, 0, 3);
        uint256 id = useBob ? 1 : 0;
        // The handler itself has no payable receiver, so even a zero-value sweep to it fails.
        address payable[4] memory targets =
            [recipients[id], payable(address(0)), payable(address(drop)), payable(address(this))];
        address caller = reason == 0 ? actors[id] : OWNER;
        bytes4 expectedError;
        if (caller != OWNER) expectedError = Drop.NotOwner.selector;
        else if (block.timestamp < EXPIRY) expectedError = Drop.NotYetExpired.selector;
        else if (reason == 3) expectedError = Drop.SweepFailed.selector;
        else expectedError = Drop.InvalidSweepRecipient.selector;

        bytes memory data = abi.encodeCall(drop.sweepAfterExpiry, (targets[reason]));
        if (!_matches(caller, data, expectedError)) sweepMismatch = true;
    }

    function _member(uint256 seed) private pure returns (bytes32, bytes32[] memory) {
        uint256 id = seed % LEAF_COUNT;
        return (treeLeaf(id), treeProof(id));
    }

    /// @dev The public root without a proof, a foreign leaf, a truncated proof, or an altered proof.
    function _nonMember(uint256 seed) private pure returns (bytes32 leaf, bytes32[] memory proof) {
        (leaf, proof) = _member(seed / 4);
        uint256 kind = seed % 4;
        if (kind == 0) {
            return (treeRoot(), new bytes32[](0));
        } else if (kind == 1) {
            leaf = bytes32(0);
        } else if (kind == 2) {
            bytes32[] memory truncated = new bytes32[](1);
            truncated[0] = proof[0];
            proof = truncated;
        } else {
            proof[1] ^= bytes32(uint256(1));
        }
    }

    function _matches(address caller, bytes memory data, bytes4 expectedError) private returns (bool) {
        vm.prank(caller);
        (bool ok, bytes memory result) = address(drop).call(data);
        if (expectedError == 0) return ok && result.length == 0;
        return !ok && result.length == 4 && bytes4(result) == expectedError;
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract TimeLockMerkleDropH09InvariantTest is H09Fixture {
    H09Handler private handler;
    address payable[2] private recipients;
    uint256 private constant STARTING_BALANCE = 1000 ether;

    function setUp() public override {
        super.setUp();
        recipients = [payable(makeAddr("first recipient")), payable(makeAddr("second recipient"))];
        handler = new H09Handler(drop, [alice, bob], recipients);
        vm.deal(alice, STARTING_BALANCE);
        vm.deal(bob, STARTING_BALANCE);
        handler.donate(false, 1 wei);
        targetContract(address(handler));
    }

    function invariant_onlyAuthorizedSweepsMoveDonationsToSelectedRecipients() public view {
        assertFalse(handler.donationFailed(), "receive rejected a donation");
        assertFalse(handler.sweepMismatch(), "wrong sweep outcome");
        assertEq(drop.owner(), OWNER);
        assertEq(drop.totalSupply(), 0);
        assertEq(alice.balance + bob.balance + handler.donated(), 2 * STARTING_BALANCE);
        assertEq(address(drop).balance, handler.pending());
        assertEq(recipients[0].balance, handler.paid(0));
        assertEq(recipients[1].balance, handler.paid(1));
        assertEq(address(drop).balance + recipients[0].balance + recipients[1].balance, handler.donated());
        if (block.timestamp < EXPIRY) assertEq(address(drop).balance, handler.donated());
    }

    function invariant_onlyFirstValidInWindowClaimsPersist() public view {
        assertFalse(handler.claimMismatch(), "wrong claim outcome");
        assertEq(drop.isWindowOpen(), block.timestamp >= UNLOCK && block.timestamp < EXPIRY);
        for (uint256 i; i < INDEX_COUNT; ++i) {
            uint256 index = handler.indexes(i);
            (address expected, uint256 timestamp, bytes32 expectedLeaf) = handler.firstClaim(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            assertEq(drop.isClaimed(index), timestamp != 0, "unexpected bitmap bit");
            assertEq(claimant, expected, "claimant changed");
            assertEq(claimedAt, timestamp, "wrong claim time");
            assertEq(leaf, expectedLeaf, "wrong recorded leaf");
        }
    }

    // The owner must still be able to recover every remaining wei after any sequence of calls.
    function afterInvariant() public {
        if (vm.getBlockTimestamp() < EXPIRY) vm.warp(EXPIRY);
        assertFalse(drop.isWindowOpen());
        uint256 beforeSweep = recipients[0].balance;
        uint256 remaining = address(drop).balance;
        handler.sweep(false);
        assertEq(address(drop).balance, 0);
        assertEq(recipients[0].balance, beforeSweep + remaining);
        invariant_onlyAuthorizedSweepsMoveDonationsToSelectedRecipients();
        invariant_onlyFirstValidInWindowClaimsPersist();
    }
}
