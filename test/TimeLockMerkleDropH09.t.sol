// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH09} from "../src/TimeLockMerkleDropH09.sol";

contract DeploymentProbe {
    function deploy(bytes32 salt) external returns (TimeLockMerkleDropH09) {
        return new TimeLockMerkleDropH09{salt: salt}();
    }
}

contract RejectingReceiver {
    receive() external payable {
        revert("receiver rejected ETH");
    }
}

/// @dev Test-only receiver installed at the fixed owner to exercise an authorized recursive sweep.
contract ReenteringOwner {
    TimeLockMerkleDropH09 private immutable _drop;
    bool public attempted;
    bytes4 public rejection;
    uint256 public received;

    constructor(TimeLockMerkleDropH09 drop) {
        _drop = drop;
    }

    receive() external payable {
        received += msg.value;
        attempted = true;
        try _drop.sweepAfterExpiry(payable(address(this))) {
            revert("recursive sweep succeeded");
        } catch (bytes memory reason) {
            rejection = bytes4(reason);
        }
    }
}

contract TimeLockMerkleDropH09Test is Test {
    uint256 private constant UNLOCK = 1798682400;
    uint256 private constant EXPIRY = 1798768800;
    bytes32 private constant ROOT = 0xf8bb0e476f5f3a25a28efc80259018f00f923f9b42171daf3ad5e9d156cbcefd;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH09 private drop;
    address private alice;
    address private bob;
    address payable private recipient;

    event DropClaimed(
        uint8 indexed dropHour,
        uint256 indexed index,
        address indexed claimant,
        bytes32 leaf,
        uint64 claimedAt
    );

    event SweptAfterExpiry(address indexed to, uint256 amount);

    function setUp() public {
        vm.chainId(11155111);
        vm.warp(UNLOCK - 100);
        drop = new TimeLockMerkleDropH09();
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        recipient = payable(makeAddr("sweep recipient"));
    }

    function test_launchParametersAndMetadata() public view {
        assertEq(drop.DROP_HOUR(), 9);
        assertEq(drop.UNLOCK_AT(), UNLOCK);
        assertEq(drop.EXPIRES_AT(), EXPIRY);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 86400);
        assertEq(drop.MERKLE_ROOT(), ROOT);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.symbol(), "TLMD09");
        assertEq(drop.totalSupply(), 0);
        assertGt(address(drop).code.length, 0);
        assertLe(address(drop).code.length, 24576);
    }

    function test_factoryDeploymentKeepsTheLaunchOwner() public {
        DeploymentProbe factory = new DeploymentProbe();
        vm.prank(alice, bob);
        TimeLockMerkleDropH09 deployed = factory.deploy(keccak256("hour 09 deployment"));
        assertEq(deployed.owner(), OWNER);
        assertNotEq(deployed.owner(), address(factory));
        assertNotEq(deployed.owner(), bob);
        assertNotEq(deployed.owner(), alice);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.NotOwner.selector);
        vm.prank(address(factory));
        deployed.sweepAfterExpiry(recipient);
    }

    function test_runtimeMatchesProtectedOpcodeFloor() public view {
        bytes memory code = address(drop).code;
        bool reachable = true;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                i += op - 0x5f;
                continue;
            }
            if (reachable) {
                assertTrue(op != 0xf4 && op != 0xf2 && op != 0xff, "forbidden runtime opcode");
            }
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) {
                reachable = false;
            }
        }
    }

    function test_constructorSucceedsAtAllWindowBoundaries() public {
        uint256[7] memory timestamps =
            [uint256(0), UNLOCK - 1, UNLOCK, EXPIRY - 1, EXPIRY, EXPIRY + 1, type(uint256).max];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            TimeLockMerkleDropH09 deployed = new TimeLockMerkleDropH09();
            assertEq(deployed.owner(), OWNER);
            assertEq(deployed.MERKLE_ROOT(), ROOT);
        }
    }

    function test_windowBoundaries() public {
        vm.warp(UNLOCK - 1);
        assertFalse(drop.isWindowOpen());
        vm.warp(UNLOCK);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRY - 1);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRY);
        assertFalse(drop.isWindowOpen());
    }

    function test_claimRevertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        _assertUnclaimed(9);
    }

    function test_claimSucceedsAtUnlockAndEmitsExactEvent() public {
        vm.warp(UNLOCK);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(9, 9, alice, ROOT, uint64(UNLOCK));
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        _assertClaim(9, alice, uint64(UNLOCK));
        assertEq(drop.totalSupply(), 0);
    }

    function test_claimSucceedsOneSecondBeforeExpiry() public {
        vm.warp(EXPIRY - 1);
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(9, 256, bob, ROOT, uint64(EXPIRY - 1));
        vm.prank(bob);
        drop.claim(256, ROOT, _emptyProof());
        _assertClaim(256, bob, uint64(EXPIRY - 1));
    }

    function test_claimRevertsAtExpiry() public {
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        _assertUnclaimed(9);
    }

    function test_duplicateRevertsForSameAndDifferentCallerWithoutOverwriting() public {
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        vm.warp(UNLOCK + 1);

        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());

        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(9, ROOT, _emptyProof());
        _assertClaim(9, alice, uint64(UNLOCK));
    }

    function test_claimErrorPrecedence() public {
        bytes32 invalidLeaf = bytes32(uint256(1));
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());

        // A claimed index takes precedence over an invalid proof within the window.
        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        drop.claim(9, invalidLeaf, _emptyProof());

        // Time checks take precedence over both duplicate and invalid-proof checks.
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        drop.claim(9, invalidLeaf, _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        drop.claim(10, invalidLeaf, _emptyProof());

        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        drop.claim(9, invalidLeaf, _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        drop.claim(10, invalidLeaf, _emptyProof());
        _assertClaim(9, alice, uint64(UNLOCK));
        _assertUnclaimed(10);
    }

    function test_invalidLeafAndProofLeaveNoRecordOrEvent() public {
        vm.warp(UNLOCK);
        vm.recordLogs();
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        drop.claim(9, bytes32(uint256(ROOT) ^ 1), _emptyProof());
        assertEq(vm.getRecordedLogs().length, 0);
        _assertUnclaimed(9);

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = ROOT;
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        drop.claim(9, ROOT, proof);
        _assertUnclaimed(9);

        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        _assertClaim(9, alice, uint64(UNLOCK));
    }

    function test_verifyLeafIsIndependentOfWindowAndClaimStatus() public {
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
        assertFalse(drop.verifyLeaf(bytes32(0), _emptyProof()));
        vm.warp(UNLOCK);
        drop.claim(9, ROOT, _emptyProof());
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
        vm.warp(EXPIRY);
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
        assertFalse(drop.verifyLeaf(bytes32(uint256(1)), _emptyProof()));
    }

    function test_bitmapWordBoundariesAndMaximumIndex() public {
        uint256[8] memory indexes = [uint256(0), 1, 254, 255, 256, 257, 511, type(uint256).max];
        vm.warp(UNLOCK);
        for (uint256 i; i < indexes.length; ++i) {
            _assertUnclaimed(indexes[i]);
            vm.prank(alice);
            drop.claim(indexes[i], ROOT, _emptyProof());
            for (uint256 j; j <= i; ++j) {
                _assertClaim(indexes[j], alice, uint64(UNLOCK));
            }
        }
        _assertUnclaimed(2);
        _assertUnclaimed(253);
        _assertUnclaimed(258);
        _assertUnclaimed(510);
        _assertUnclaimed(512);
        _assertUnclaimed(type(uint256).max - 1);
    }

    function test_sameLeafMayBeRecordedAtDifferentIndexes() public {
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        vm.prank(bob);
        drop.claim(10, ROOT, _emptyProof());
        _assertClaim(9, alice, uint64(UNLOCK));
        _assertClaim(10, bob, uint64(UNLOCK));
    }

    function test_claimIsNonpayableAndDoesNotDistributeETH() public {
        vm.warp(UNLOCK);
        _fund(3 ether);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool success,) = address(drop).call{value: 1 wei}(
            abi.encodeCall(TimeLockMerkleDropH09.claim, (9, ROOT, _emptyProof()))
        );
        assertFalse(success);
        _assertUnclaimed(9);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        assertEq(alice.balance, 1 ether);
        assertEq(address(drop).balance, 3 ether);
        assertEq(drop.totalSupply(), 0);
    }

    function test_ownerCannotSweepBeforeExpiry() public {
        _fund(2 ether);
        uint256[4] memory timestamps = [uint256(0), UNLOCK - 1, UNLOCK, EXPIRY - 1];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            vm.expectRevert(TimeLockMerkleDropH09.NotYetExpired.selector);
            vm.prank(OWNER);
            drop.sweepAfterExpiry(recipient);
            assertEq(address(drop).balance, 2 ether);
            assertEq(recipient.balance, 0);
        }
    }

    function test_unauthorizedSweepAtAndAfterExpiry() public {
        _fund(2 ether);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.NotOwner.selector);
        vm.prank(alice);
        drop.sweepAfterExpiry(recipient);
        vm.warp(EXPIRY + 1 days);
        vm.expectRevert(TimeLockMerkleDropH09.NotOwner.selector);
        vm.prank(bob);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 2 ether);
        assertEq(recipient.balance, 0);
    }

    function test_sweepAtExactExpiryEmitsAndPreservesClaims() public {
        _fund(2 ether);
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        vm.warp(EXPIRY);
        vm.expectEmit(true, false, false, true, address(drop));
        emit SweptAfterExpiry(recipient, 2 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 2 ether);
        _assertClaim(9, alice, uint64(UNLOCK));
        assertFalse(drop.isWindowOpen());
        assertEq(drop.totalSupply(), 0);
    }

    function test_sweepAfterExpiryIncludingEmptyBalanceAndLaterDonations() public {
        vm.warp(EXPIRY + 1);
        vm.expectEmit(true, false, false, true, address(drop));
        emit SweptAfterExpiry(recipient, 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        _fund(3 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        _fund(1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 4 ether);
    }

    function test_sweepRejectsZeroAndSelfRecipients() public {
        _fund(2 ether);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.InvalidSweepRecipient.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH09.InvalidSweepRecipient.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(drop)));
        assertEq(address(drop).balance, 2 ether);
    }

    function test_failedSweepIsAtomicAndOwnerCanRetry() public {
        RejectingReceiver receiver = new RejectingReceiver();
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        _fund(2 ether);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        // Check committed state: recordLogs also captures logs from reverted subcalls.
        assertEq(address(drop).balance, 2 ether);
        assertEq(address(receiver).balance, 0);
        _assertClaim(9, alice, uint64(UNLOCK));
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 2 ether);
    }

    function test_reentrancyGuardBlocksEvenAnAuthorizedRecursiveSweep() public {
        ReenteringOwner implementation = new ReenteringOwner(drop);
        vm.etch(OWNER, address(implementation).code);
        ReenteringOwner ownerReceiver = ReenteringOwner(payable(OWNER));
        _fund(2 ether);
        vm.warp(EXPIRY);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertTrue(ownerReceiver.attempted());
        assertEq(ownerReceiver.rejection(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(ownerReceiver.received(), 2 ether);
        assertEq(address(drop).balance, 0);

        // The guard resets after success, so a later independent sweep still works.
        _fund(1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 1 ether);
    }

    function test_noPauseUpgradeOwnershipTransferOrTokenEntrypoints() public {
        bytes[] memory calls = new bytes[](7);
        calls[0] = abi.encodeWithSignature("pause()");
        calls[1] = abi.encodeWithSignature("unpause()");
        calls[2] = abi.encodeWithSignature("upgradeTo(address)", alice);
        calls[3] = abi.encodeWithSignature("transferOwnership(address)", alice);
        calls[4] = abi.encodeWithSignature("renounceOwnership()");
        calls[5] = abi.encodeWithSignature("mint(address,uint256)", alice, 1);
        calls[6] = abi.encodeWithSignature("transfer(address,uint256)", alice, 1);
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(OWNER);
            (bool success,) = address(drop).call(calls[i]);
            assertFalse(success);
        }
        assertEq(drop.owner(), OWNER);
        assertEq(drop.totalSupply(), 0);
    }

    function testFuzz_constructorHasNoTimestampRestriction(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH09 deployed = new TimeLockMerkleDropH09();
        assertEq(deployed.owner(), OWNER);
        assertEq(deployed.MERKLE_ROOT(), ROOT);
        assertEq(deployed.isWindowOpen(), timestamp >= UNLOCK && timestamp < EXPIRY);
    }

    function testFuzz_successfulClaimForAnyIndexDuringWindow(uint256 index, uint32 offset, bool useBob)
        public
    {
        uint256 timestamp = UNLOCK + uint256(offset) % 86400;
        address claimant = useBob ? bob : alice;
        vm.warp(timestamp);
        _assertUnclaimed(index);
        vm.prank(claimant);
        drop.claim(index, ROOT, _emptyProof());
        _assertClaim(index, claimant, uint64(timestamp));
        _assertUnclaimed(index ^ 1);
        _assertUnclaimed(index ^ 256);
        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        vm.prank(useBob ? alice : bob);
        drop.claim(index, ROOT, _emptyProof());
        _assertClaim(index, claimant, uint64(timestamp));
    }

    function testFuzz_bitmapDoesNotClobberOtherIndexes(uint256 first, uint256 second) public {
        vm.assume(first != second);
        vm.warp(UNLOCK);
        vm.prank(alice);
        drop.claim(first, ROOT, _emptyProof());
        _assertUnclaimed(second);
        vm.prank(bob);
        drop.claim(second, ROOT, _emptyProof());
        _assertClaim(first, alice, uint64(UNLOCK));
        _assertClaim(second, bob, uint64(UNLOCK));
    }

    function testFuzz_claimBeforeUnlockReverts(uint256 timestamp, uint256 index) public {
        timestamp = bound(timestamp, 0, UNLOCK - 1);
        vm.warp(timestamp);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        drop.claim(index, ROOT, _emptyProof());
        _assertUnclaimed(index);
    }

    function testFuzz_claimAtOrAfterExpiryReverts(uint256 timestamp, uint256 index) public {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        drop.claim(index, ROOT, _emptyProof());
        _assertUnclaimed(index);
    }

    function testFuzz_invalidEmptyProofDoesNotConsumeIndex(bytes32 leaf, uint256 index) public {
        vm.assume(leaf != ROOT);
        vm.warp(UNLOCK);
        assertFalse(drop.verifyLeaf(leaf, _emptyProof()));
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        drop.claim(index, leaf, _emptyProof());
        _assertUnclaimed(index);
        vm.prank(alice);
        drop.claim(index, ROOT, _emptyProof());
        _assertClaim(index, alice, uint64(UNLOCK));
    }

    function testFuzz_verifyLeafMatchesSortedPairFolding(bytes32 leaf, bytes32[] memory proof) public {
        bytes32 computed = leaf;
        for (uint256 i; i < proof.length; ++i) {
            bytes32 sibling = proof[i];
            computed = computed < sibling
                ? keccak256(abi.encode(computed, sibling))
                : keccak256(abi.encode(sibling, computed));
        }
        bool expected = computed == ROOT;
        assertEq(drop.verifyLeaf(leaf, proof), expected);
        vm.warp(UNLOCK);
        if (expected) {
            vm.prank(alice);
            drop.claim(9, leaf, proof);
            (address claimant, bytes32 recordedLeaf, uint64 claimedAt) = drop.claimRecord(9);
            assertTrue(drop.isClaimed(9));
            assertEq(claimant, alice);
            assertEq(recordedLeaf, leaf);
            assertEq(claimedAt, UNLOCK);
        } else {
            vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
            drop.claim(9, leaf, proof);
            _assertUnclaimed(9);
        }
    }

    function testFuzz_sweepBeforeExpiryAlwaysReverts(uint256 timestamp, uint96 amount) public {
        timestamp = bound(timestamp, 0, EXPIRY - 1);
        vm.warp(timestamp);
        _fund(amount);
        vm.expectRevert(TimeLockMerkleDropH09.NotYetExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, amount);
        assertEq(recipient.balance, 0);
    }

    function testFuzz_sweepAfterExpiryConservesETH(uint256 timestamp, uint96 amount) public {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        _fund(amount);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, amount);
        assertEq(drop.totalSupply(), 0);
    }

    function testFuzz_onlyFixedOwnerCanSweep(address caller, uint256 timestamp) public {
        vm.assume(caller != OWNER);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH09.NotOwner.selector);
        vm.prank(caller);
        drop.sweepAfterExpiry(recipient);
    }

    function _emptyProof() private pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    function _fund(uint256 amount) private {
        vm.deal(address(this), amount);
        (bool success,) = address(drop).call{value: amount}("");
        assertTrue(success);
    }

    function _assertUnclaimed(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    function _assertClaim(uint256 index, address expectedClaimant, uint64 expectedTimestamp) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, expectedClaimant);
        assertEq(leaf, ROOT);
        assertEq(claimedAt, expectedTimestamp);
    }
}
