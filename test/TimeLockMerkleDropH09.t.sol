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

    /// @dev The application exactly as built, with the launch root.
    TimeLockMerkleDropH09 private drop;
    /// @dev The same runtime with only its embedded root replaced by the four-leaf test tree below.
    ///      The launch tree's leaves are not in this repository, so no non-empty proof exists for `ROOT`.
    TimeLockMerkleDropH09 private treeDrop;
    bytes32[4] private leaves;
    bytes32 private node01;
    bytes32 private node23;
    bytes32 private treeRoot;
    bytes32 private leaf0;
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

        for (uint256 i; i < 4; ++i) {
            leaves[i] = keccak256(abi.encode("TLMD09 test leaf", i));
        }
        leaf0 = leaves[0];
        node01 = _hashPair(leaves[0], leaves[1]);
        node23 = _hashPair(leaves[2], leaves[3]);
        treeRoot = _hashPair(node01, node23);
        // Constructed normally, so storage is the constructor's; then only the embedded roots change.
        treeDrop = new TimeLockMerkleDropH09();
        (bytes memory patched, uint256 replaced) = _replaceRoot(address(treeDrop).code, ROOT, treeRoot);
        assertGt(replaced, 0, "root not found in runtime");
        vm.etch(address(treeDrop), patched);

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

    function test_treeFixtureIsTheBuiltRuntimeWithOnlyTheRootReplaced() public view {
        bytes memory built = address(drop).code;
        bytes memory fixture = address(treeDrop).code;
        assertEq(fixture.length, built.length);
        (bytes memory restored, uint256 replaced) = _replaceRoot(fixture, treeRoot, ROOT);
        assertGt(replaced, 0);
        assertEq(keccak256(restored), keccak256(built));
        assertEq(treeDrop.MERKLE_ROOT(), treeRoot);
        assertEq(treeDrop.DROP_HOUR(), 9);
        assertEq(treeDrop.UNLOCK_AT(), UNLOCK);
        assertEq(treeDrop.EXPIRES_AT(), EXPIRY);
        assertEq(treeDrop.owner(), OWNER);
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
        bytes32[] memory proof = _proof(0);
        assertTrue(treeDrop.verifyLeaf(leaf0, proof));
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        _assertUnclaimed(treeDrop, 9);

        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        _assertUnclaimed(drop, 9);
    }

    function test_claimSucceedsAtUnlockAndEmitsExactEvent() public {
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK);
        vm.expectEmit(true, true, true, true, address(treeDrop));
        emit DropClaimed(9, 9, alice, leaf0, uint64(UNLOCK));
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        _assertClaim(9, alice, leaf0, uint64(UNLOCK));
        assertEq(treeDrop.totalSupply(), 0);
    }

    function test_claimSucceedsOneSecondBeforeExpiry() public {
        bytes32[] memory proof = _proof(3);
        vm.warp(EXPIRY - 1);
        vm.expectEmit(true, true, true, true, address(treeDrop));
        emit DropClaimed(9, 256, bob, leaves[3], uint64(EXPIRY - 1));
        vm.prank(bob);
        treeDrop.claim(256, leaves[3], proof);
        _assertClaim(256, bob, leaves[3], uint64(EXPIRY - 1));
    }

    function test_claimRevertsAtExpiry() public {
        bytes32[] memory proof = _proof(0);
        vm.warp(EXPIRY);
        assertTrue(treeDrop.verifyLeaf(leaf0, proof));
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        _assertUnclaimed(treeDrop, 9);

        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        vm.prank(alice);
        drop.claim(9, ROOT, _emptyProof());
        _assertUnclaimed(drop, 9);
    }

    function test_duplicateRevertsForSameAndDifferentCallerWithoutOverwriting() public {
        bytes32[] memory proof = _proof(0);
        bytes32[] memory otherProof = _proof(1);
        vm.warp(UNLOCK);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        vm.warp(UNLOCK + 1);

        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);

        // Another caller holding a different valid leaf cannot overwrite the index either.
        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        vm.prank(bob);
        treeDrop.claim(9, leaves[1], otherProof);
        _assertClaim(9, alice, leaf0, uint64(UNLOCK));
    }

    function test_claimErrorPrecedence() public {
        bytes32 invalidLeaf = bytes32(uint256(1));
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);

        // A claimed index takes precedence over an invalid or empty proof within the window.
        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        treeDrop.claim(9, invalidLeaf, proof);
        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        treeDrop.claim(9, invalidLeaf, _emptyProof());

        // Time checks take precedence over both duplicate and invalid-proof checks.
        vm.warp(UNLOCK - 1);
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        treeDrop.claim(9, invalidLeaf, _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        treeDrop.claim(10, invalidLeaf, _emptyProof());

        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        treeDrop.claim(9, invalidLeaf, _emptyProof());
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        treeDrop.claim(10, invalidLeaf, _emptyProof());
        _assertClaim(9, alice, leaf0, uint64(UNLOCK));
        _assertUnclaimed(treeDrop, 10);
    }

    function test_publicRootWithEmptyProofIsRejected() public {
        // OpenZeppelin's verifier accepts (root, []) for any tree; claim() must not, because the root is
        // a public constant and proves nothing about membership.
        uint256[4] memory timestamps = [UNLOCK, UNLOCK + 1, UNLOCK + 43200, EXPIRY - 1];
        uint256[4] memory indexes = [uint256(0), 9, 256, type(uint256).max];
        address stranger = makeAddr("stranger");
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            assertTrue(drop.isWindowOpen());
            assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
            vm.recordLogs();
            vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
            vm.prank(stranger);
            drop.claim(indexes[i], ROOT, _emptyProof());
            assertEq(vm.getRecordedLogs().length, 0);
            _assertUnclaimed(drop, indexes[i]);

            assertTrue(treeDrop.verifyLeaf(treeRoot, _emptyProof()));
            vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
            vm.prank(stranger);
            treeDrop.claim(indexes[i], treeRoot, _emptyProof());
            _assertUnclaimed(treeDrop, indexes[i]);
        }
    }

    function test_invalidLeafAndProofLeaveNoRecordOrEvent() public {
        vm.warp(UNLOCK);
        vm.recordLogs();
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        drop.claim(9, bytes32(uint256(ROOT) ^ 1), _emptyProof());
        assertEq(vm.getRecordedLogs().length, 0);
        _assertUnclaimed(drop, 9);

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = ROOT;
        assertFalse(drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        drop.claim(9, ROOT, proof);
        _assertUnclaimed(drop, 9);
    }

    function test_tamperedTreeProofsAreRejectedAndLeaveTheIndexFree() public {
        vm.warp(UNLOCK);
        bytes32[] memory proof = _proof(0);

        // A valid leaf with another leaf's proof.
        bytes32[] memory proofOfTwo = _proof(2);
        _expectInvalid(9, leaf0, proofOfTwo);
        // A leaf that is not in the tree.
        _expectInvalid(9, keccak256("not a leaf"), proof);
        // A truncated proof, and the same proof with a trailing element.
        bytes32[] memory truncated = new bytes32[](1);
        truncated[0] = proof[0];
        _expectInvalid(9, leaf0, truncated);
        bytes32[] memory extended = new bytes32[](3);
        (extended[0], extended[1], extended[2]) = (proof[0], proof[1], bytes32(0));
        _expectInvalid(9, leaf0, extended);
        // A proof whose siblings are in the wrong order.
        bytes32[] memory swapped = new bytes32[](2);
        (swapped[0], swapped[1]) = (proof[1], proof[0]);
        _expectInvalid(9, leaf0, swapped);
        // The launch root is nothing to the test tree, and the test tree's leaf nothing to the launch root.
        _expectInvalid(9, ROOT, proof);
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        drop.claim(9, leaf0, proof);
        _assertUnclaimed(drop, 9);

        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        _assertClaim(9, alice, leaf0, uint64(UNLOCK));
    }

    function test_everyTreeLeafClaimsWithItsOwnProof() public {
        vm.warp(UNLOCK + 7);
        for (uint256 i; i < 4; ++i) {
            bytes32[] memory proof = _proof(i);
            assertEq(proof.length, 2);
            assertTrue(treeDrop.verifyLeaf(leaves[i], proof));
            vm.expectEmit(true, true, true, true, address(treeDrop));
            emit DropClaimed(9, i, alice, leaves[i], uint64(UNLOCK + 7));
            vm.prank(alice);
            treeDrop.claim(i, leaves[i], proof);
            _assertClaim(i, alice, leaves[i], uint64(UNLOCK + 7));
        }
        _assertUnclaimed(treeDrop, 4);
    }

    function test_verifyLeafIsIndependentOfWindowAndClaimStatus() public {
        bytes32[] memory proof = _proof(0);
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
        assertFalse(drop.verifyLeaf(bytes32(0), _emptyProof()));
        assertTrue(treeDrop.verifyLeaf(leaf0, proof));
        vm.warp(UNLOCK);
        treeDrop.claim(9, leaf0, proof);
        assertTrue(treeDrop.verifyLeaf(leaf0, proof));
        vm.warp(EXPIRY);
        assertTrue(treeDrop.verifyLeaf(leaf0, proof));
        assertTrue(drop.verifyLeaf(ROOT, _emptyProof()));
        assertFalse(drop.verifyLeaf(bytes32(uint256(1)), _emptyProof()));
        assertFalse(treeDrop.verifyLeaf(leaves[1], proof));
    }

    function test_bitmapWordBoundariesAndMaximumIndex() public {
        uint256[8] memory indexes = [uint256(0), 1, 254, 255, 256, 257, 511, type(uint256).max];
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK);
        for (uint256 i; i < indexes.length; ++i) {
            _assertUnclaimed(treeDrop, indexes[i]);
            vm.prank(alice);
            treeDrop.claim(indexes[i], leaf0, proof);
            for (uint256 j; j <= i; ++j) {
                _assertClaim(indexes[j], alice, leaf0, uint64(UNLOCK));
            }
        }
        _assertUnclaimed(treeDrop, 2);
        _assertUnclaimed(treeDrop, 253);
        _assertUnclaimed(treeDrop, 258);
        _assertUnclaimed(treeDrop, 510);
        _assertUnclaimed(treeDrop, 512);
        _assertUnclaimed(treeDrop, type(uint256).max - 1);
    }

    function test_sameLeafMayBeRecordedAtDifferentIndexes() public {
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        vm.prank(bob);
        treeDrop.claim(10, leaf0, proof);
        _assertClaim(9, alice, leaf0, uint64(UNLOCK));
        _assertClaim(10, bob, leaf0, uint64(UNLOCK));
    }

    /// @dev Pins the documented limit of the requested interface: a leaf arrives already hashed and is
    ///      bound to neither index nor caller, so the verifier cannot tell a leaf from an interior node.
    function test_documentedLimitInteriorNodeVerifiesLikeALeaf() public {
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = node23;
        vm.warp(UNLOCK);
        vm.prank(bob);
        treeDrop.claim(11, node01, proof);
        _assertClaim(11, bob, node01, uint64(UNLOCK));
    }

    function test_claimIsNonpayableAndDoesNotDistributeETH() public {
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK);
        _fund(treeDrop, 3 ether);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool success,) = address(treeDrop).call{value: 1 wei}(
            abi.encodeCall(TimeLockMerkleDropH09.claim, (9, leaf0, proof))
        );
        assertFalse(success);
        _assertUnclaimed(treeDrop, 9);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        assertEq(alice.balance, 1 ether);
        assertEq(address(treeDrop).balance, 3 ether);
        assertEq(treeDrop.totalSupply(), 0);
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
        bytes32[] memory proof = _proof(0);
        _fund(treeDrop, 2 ether);
        vm.warp(UNLOCK);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        vm.warp(EXPIRY);
        vm.expectEmit(true, false, false, true, address(treeDrop));
        emit SweptAfterExpiry(recipient, 2 ether);
        vm.prank(OWNER);
        treeDrop.sweepAfterExpiry(recipient);
        assertEq(address(treeDrop).balance, 0);
        assertEq(recipient.balance, 2 ether);
        _assertClaim(9, alice, leaf0, uint64(UNLOCK));
        assertFalse(treeDrop.isWindowOpen());
        assertEq(treeDrop.totalSupply(), 0);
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
        bytes32[] memory proof = _proof(0);
        vm.warp(UNLOCK);
        vm.prank(alice);
        treeDrop.claim(9, leaf0, proof);
        _fund(treeDrop, 2 ether);
        vm.warp(EXPIRY);
        vm.expectRevert(TimeLockMerkleDropH09.SweepFailed.selector);
        vm.prank(OWNER);
        treeDrop.sweepAfterExpiry(payable(address(receiver)));
        // Check committed state: recordLogs also captures logs from reverted subcalls.
        assertEq(address(treeDrop).balance, 2 ether);
        assertEq(address(receiver).balance, 0);
        _assertClaim(9, alice, leaf0, uint64(UNLOCK));
        vm.prank(OWNER);
        treeDrop.sweepAfterExpiry(recipient);
        assertEq(address(treeDrop).balance, 0);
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

    function testFuzz_successfulClaimForAnyIndexDuringWindow(
        uint256 index,
        uint32 offset,
        uint8 leafSeed,
        bool useBob
    ) public {
        uint256 timestamp = UNLOCK + uint256(offset) % 86400;
        address claimant = useBob ? bob : alice;
        bytes32 leaf = leaves[leafSeed % 4];
        bytes32[] memory proof = _proof(leafSeed % 4);
        vm.warp(timestamp);
        _assertUnclaimed(treeDrop, index);
        vm.prank(claimant);
        treeDrop.claim(index, leaf, proof);
        _assertClaim(index, claimant, leaf, uint64(timestamp));
        _assertUnclaimed(treeDrop, index ^ 1);
        _assertUnclaimed(treeDrop, index ^ 256);
        vm.expectRevert(TimeLockMerkleDropH09.AlreadyClaimed.selector);
        vm.prank(useBob ? alice : bob);
        treeDrop.claim(index, leaf, proof);
        _assertClaim(index, claimant, leaf, uint64(timestamp));
    }

    function testFuzz_bitmapDoesNotClobberOtherIndexes(uint256 first, uint256 second) public {
        vm.assume(first != second);
        bytes32[] memory proof = _proof(0);
        bytes32[] memory proofOfOne = _proof(1);
        vm.warp(UNLOCK);
        vm.prank(alice);
        treeDrop.claim(first, leaf0, proof);
        _assertUnclaimed(treeDrop, second);
        vm.prank(bob);
        treeDrop.claim(second, leaves[1], proofOfOne);
        _assertClaim(first, alice, leaf0, uint64(UNLOCK));
        _assertClaim(second, bob, leaves[1], uint64(UNLOCK));
    }

    function testFuzz_tamperedTreeProofReverts(uint256 index, uint8 leafSeed, uint8 position, bytes32 noise)
        public
    {
        vm.assume(noise != bytes32(0));
        bytes32 leaf = leaves[leafSeed % 4];
        bytes32[] memory proof = _proof(leafSeed % 4);
        if (position % 3 == 2) leaf ^= noise;
        else proof[position % 3] ^= noise;
        vm.warp(UNLOCK);
        assertFalse(treeDrop.verifyLeaf(leaf, proof));
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        vm.prank(alice);
        treeDrop.claim(index, leaf, proof);
        _assertUnclaimed(treeDrop, index);
    }

    function testFuzz_claimBeforeUnlockReverts(uint256 timestamp, uint256 index) public {
        timestamp = bound(timestamp, 0, UNLOCK - 1);
        vm.warp(timestamp);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        drop.claim(index, ROOT, _emptyProof());
        _assertUnclaimed(drop, index);
        bytes32[] memory proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH09.NotYetUnlocked.selector);
        treeDrop.claim(index, leaf0, proof);
        _assertUnclaimed(treeDrop, index);
    }

    function testFuzz_claimAtOrAfterExpiryReverts(uint256 timestamp, uint256 index) public {
        timestamp = bound(timestamp, EXPIRY, type(uint256).max);
        vm.warp(timestamp);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        drop.claim(index, ROOT, _emptyProof());
        _assertUnclaimed(drop, index);
        bytes32[] memory proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH09.DropExpired.selector);
        treeDrop.claim(index, leaf0, proof);
        _assertUnclaimed(treeDrop, index);
    }

    function testFuzz_emptyProofNeverClaims(bytes32 leaf, uint256 index, uint32 offset, uint8 pick) public {
        // Steer a share of the runs onto the two inputs the plain verifier accepts with no proof.
        if (pick % 4 == 0) leaf = ROOT;
        if (pick % 4 == 1) leaf = treeRoot;
        vm.warp(UNLOCK + uint256(offset) % 86400);
        assertEq(drop.verifyLeaf(leaf, _emptyProof()), leaf == ROOT);
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(index, leaf, _emptyProof());
        _assertUnclaimed(drop, index);

        assertEq(treeDrop.verifyLeaf(leaf, _emptyProof()), leaf == treeRoot);
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        vm.prank(alice);
        treeDrop.claim(index, leaf, _emptyProof());
        _assertUnclaimed(treeDrop, index);

        // The rejected attempts consumed nothing: a real proof still records at that index.
        bytes32[] memory proof = _proof(0);
        vm.prank(alice);
        treeDrop.claim(index, leaf0, proof);
        _assertClaim(index, alice, leaf0, uint64(block.timestamp));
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
        assertEq(treeDrop.verifyLeaf(leaf, proof), computed == treeRoot);
        vm.warp(UNLOCK);
        // claim() additionally requires a non-empty proof.
        if (expected && proof.length != 0) {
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
            _assertUnclaimed(drop, 9);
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

    /// @dev OpenZeppelin's commutative pair hash: keccak256 of the two words in ascending order.
    function _hashPair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// @dev The two-element proof of `leaves[leafIndex]` in the four-leaf test tree.
    function _proof(uint256 leafIndex) private view returns (bytes32[] memory proof) {
        proof = new bytes32[](2);
        proof[0] = leaves[leafIndex ^ 1];
        proof[1] = leafIndex < 2 ? node23 : node01;
    }

    /// @dev Replaces every embedded copy of `from` with `to` and changes nothing else.
    ///      Matches the bytes, not a PUSH32: solc may keep a repeated constant in the data section.
    function _replaceRoot(bytes memory code, bytes32 from, bytes32 to)
        private
        pure
        returns (bytes memory, uint256 replaced)
    {
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == from) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), to)
                }
                ++replaced;
                i += 31;
            }
        }
        return (code, replaced);
    }

    function _expectInvalid(uint256 index, bytes32 leaf, bytes32[] memory proof) private {
        assertFalse(treeDrop.verifyLeaf(leaf, proof));
        vm.recordLogs();
        vm.expectRevert(TimeLockMerkleDropH09.InvalidProof.selector);
        vm.prank(alice);
        treeDrop.claim(index, leaf, proof);
        assertEq(vm.getRecordedLogs().length, 0);
        _assertUnclaimed(treeDrop, index);
    }

    function _fund(uint256 amount) private {
        _fund(drop, amount);
    }

    function _fund(TimeLockMerkleDropH09 target, uint256 amount) private {
        vm.deal(address(this), amount);
        (bool success,) = address(target).call{value: amount}("");
        assertTrue(success);
    }

    function _assertUnclaimed(TimeLockMerkleDropH09 target, uint256 index) private view {
        assertFalse(target.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }

    /// @dev Claims only ever succeed on the tree fixture; the launch root has no known proof.
    function _assertClaim(
        uint256 index,
        address expectedClaimant,
        bytes32 expectedLeaf,
        uint64 expectedTimestamp
    ) private view {
        assertTrue(treeDrop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = treeDrop.claimRecord(index);
        assertEq(claimant, expectedClaimant);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, expectedTimestamp);
    }
}
