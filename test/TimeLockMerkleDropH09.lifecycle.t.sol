// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH09 as Drop} from "src/TimeLockMerkleDropH09.sol";
import {H09Fixture, UNLOCK, EXPIRY, OWNER, treeLeaf, treeProof} from "./H09Fixture.sol";
import {WalletGas} from "./WalletGas.sol";

/// @dev Make the recipient's work visible to the wallet-gas comparison as well as in storage.
contract SweepRecipient {
    uint256 private immutable giveBack;
    uint256 public received;

    event Receipt(address indexed sender, uint256 amount);

    constructor(uint256 donation) {
        giveBack = donation;
    }

    receive() external payable {
        received += msg.value;
        emit Receipt(msg.sender, msg.value);
        if (giveBack != 0) {
            (bool ok,) = msg.sender.call{value: giveBack}("");
            require(ok, "donation failed");
        }
    }
}

contract TimeLockMerkleDropH09LifecycleTest is H09Fixture, WalletGas {
    event SweptAfterExpiry(address indexed to, uint256 amount);

    function test_claimAndSweepWindowsMeetWithoutOverlap() public {
        _donate(1 wei);
        bytes32[] memory proof = treeProof(0);
        vm.expectRevert(Drop.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(255, treeLeaf(0), proof);
        assertFalse(drop.isClaimed(255));

        _claimAndCheckLog(255, alice, UNLOCK);
        _claimAndCheckLog(256, bob, EXPIRY - 1);
        vm.expectRevert(Drop.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(255, treeLeaf(0), proof);
        vm.expectRevert(Drop.NotYetExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(address(drop).balance, 1 wei);
        assertEq(bob.balance, 0);

        vm.warp(EXPIRY);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(Drop.DropExpired.selector);
        vm.prank(alice);
        drop.claim(257, treeLeaf(0), proof);
        assertFalse(drop.isClaimed(257));
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _assertRecord(255, alice, UNLOCK);
        _assertRecord(256, bob, EXPIRY - 1);
    }

    function test_deploymentAtExpiryCannotRestartTheClock() public {
        vm.warp(EXPIRY);
        drop = _deployTreeDrop();
        _donate(1 ether);
        assertFalse(drop.isWindowOpen());
        bytes32[] memory proof = treeProof(0);
        vm.expectRevert(Drop.DropExpired.selector);
        drop.claim(0, treeLeaf(0), proof);
        vm.expectRevert(Drop.NotOwner.selector);
        vm.prank(bob, OWNER);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(address(drop).balance, 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_emptySweepStillRequiresAnAcceptingRecipient() public {
        vm.warp(EXPIRY);
        // This test contract has no receive or fallback function.
        vm.expectRevert(Drop.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(this)));

        address payable to = payable(address(new SweepRecipient(0)));
        vm.expectEmit(true, false, false, true, to);
        emit SweepRecipient.Receipt(address(drop), 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(to);
        assertEq(to.balance, 0);
    }

    function test_sweepRejectsAttachedValueWithoutMovingExistingBalance() public {
        _donate(1 ether);
        vm.warp(EXPIRY);
        vm.deal(OWNER, 1 wei);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{value: 1 wei}(abi.encodeCall(drop.sweepAfterExpiry, (payable(alice))));
        assertFalse(ok);
        assertEq(OWNER.balance, 1 wei);
        assertEq(address(drop).balance, 1 ether);
        assertEq(alice.balance, 0);
    }

    function test_claimAtWalletGas() public {
        vm.warp(UNLOCK);
        bytes memory data = abi.encodeCall(drop.claim, (255, treeLeaf(3), treeProof(3)));
        assertSameAtWalletGas(alice, address(drop), data);
        assertFalse(drop.isClaimed(255));
        _claimAndCheckLog(255, alice, UNLOCK);
    }

    function test_fundedSweepAtWalletGasIncludesRecipientReceipt() public {
        SweepRecipient recipient = new SweepRecipient(0);
        _donate(1 ether);
        vm.warp(EXPIRY);
        address payable to = payable(address(recipient));
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (to)));
        assertEq(address(drop).balance, 1 ether);
        assertEq(recipient.received(), 0);
        vm.expectEmit(true, false, false, true, to);
        emit SweepRecipient.Receipt(address(drop), 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(to);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.received(), 1 ether);
        assertEq(to.balance, 1 ether);
    }

    function testFuzz_sweepAccountsForETHReturnedByRecipient(uint96 donation, uint256 returned) public {
        returned = bound(returned, 0, donation);
        SweepRecipient recipient = new SweepRecipient(returned);
        address payable to = payable(address(recipient));
        _donate(donation);
        vm.warp(EXPIRY);
        vm.expectEmit(true, false, false, true, address(drop));
        emit SweptAfterExpiry(to, donation);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(to);
        assertEq(recipient.received(), donation);
        assertEq(to.balance, donation - returned);
        assertEq(address(drop).balance, returned);

        _donate(1 wei);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, returned + 1 wei);
        assertEq(to.balance + bob.balance, uint256(donation) + 1 wei);
        assertEq(address(drop).balance, 0);
    }

    function testFuzz_claimsPackIntoOneWordWithoutChangingAdjacentWord(
        uint248 word,
        uint8 firstBit,
        uint8 secondBit,
        uint256 timestamp
    ) public {
        if (firstBit == secondBit) secondBit ^= 1;
        uint256 base = uint256(word) * 256;
        uint256 first = base + firstBit;
        uint256 second = base + secondBit;
        uint256 neighbor = first ^ 256;
        bytes32 slot = _bitmapSlot(first);
        assertEq(_bitmapSlot(second), slot);
        assertNotEq(_bitmapSlot(neighbor), slot);

        timestamp = bound(timestamp, UNLOCK, EXPIRY - 1);
        _claimAndCheckLog(first, alice, UNLOCK);
        _claimAndCheckLog(second, bob, timestamp);
        uint256 expected = (uint256(1) << firstBit) | (uint256(1) << secondBit);
        assertEq(uint256(vm.load(address(drop), slot)), expected);
        assertFalse(drop.isClaimed(neighbor));
        _claimAndCheckLog(neighbor, alice, EXPIRY - 1);
        assertEq(uint256(vm.load(address(drop), slot)), expected);
        _assertRecord(first, alice, UNLOCK);
        _assertRecord(second, bob, timestamp);
    }

    // Locate the word through the public view so the test does not depend on a fixed storage layout.
    function _bitmapSlot(uint256 index) private returns (bytes32) {
        vm.record();
        drop.isClaimed(index);
        (bytes32[] memory reads,) = vm.accesses(address(drop));
        assertEq(reads.length, 1);
        return reads[0];
    }

    function _claimAndCheckLog(uint256 index, address claimant, uint256 timestamp) private {
        vm.warp(timestamp);
        assertTrue(drop.isWindowOpen());
        bytes32 leaf = treeLeaf(index % 4);
        bytes32[] memory proof = treeProof(index % 4);
        vm.recordLogs();
        vm.prank(claimant, OWNER);
        drop.claim(index, leaf, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(9)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(claimant))));
        assertEq(logs[0].data, abi.encode(leaf, timestamp));
        _assertRecord(index, claimant, timestamp);
    }

    function _assertRecord(uint256 index, address expected, uint256 timestamp) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expected);
        assertEq(leaf, treeLeaf(index % 4));
        assertEq(claimedAt, timestamp);
    }

    function _donate(uint256 amount) private {
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok);
    }
}
