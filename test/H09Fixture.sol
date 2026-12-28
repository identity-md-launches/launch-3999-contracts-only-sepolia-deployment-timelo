// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH09} from "src/TimeLockMerkleDropH09.sol";

uint256 constant UNLOCK = 1798682400;
uint256 constant EXPIRY = 1798768800;
bytes32 constant ROOT = 0xf8bb0e476f5f3a25a28efc80259018f00f923f9b42171daf3ad5e9d156cbcefd;
address constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

// The launch tree's leaves are not in this repository, so no non-empty proof is known for `ROOT`.
// Claims are exercised against the built runtime with only its embedded root replaced by this tree's.
uint256 constant LEAF_COUNT = 4;

function treeLeaf(uint256 id) pure returns (bytes32) {
    return keccak256(abi.encode("TLMD09 test leaf", id));
}

function hashPair(bytes32 a, bytes32 b) pure returns (bytes32) {
    return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
}

function treeRoot() pure returns (bytes32) {
    return hashPair(hashPair(treeLeaf(0), treeLeaf(1)), hashPair(treeLeaf(2), treeLeaf(3)));
}

function treeProof(uint256 id) pure returns (bytes32[] memory proof) {
    proof = new bytes32[](2);
    proof[0] = treeLeaf(id ^ 1);
    proof[1] = id < 2 ? hashPair(treeLeaf(2), treeLeaf(3)) : hashPair(treeLeaf(0), treeLeaf(1));
}

abstract contract H09Fixture is Test {
    /// @dev Rooted at `treeRoot()`; see `_deployTreeDrop`.
    TimeLockMerkleDropH09 internal drop;
    address internal alice;
    address internal bob;

    function setUp() public virtual {
        vm.chainId(11155111);
        vm.warp(UNLOCK - 1);
        drop = _deployTreeDrop();
        alice = makeAddr("alice");
        bob = makeAddr("bob");
    }

    /// @dev Constructed normally, so storage is the constructor's; then only the embedded roots change.
    ///      Match the bytes, not a PUSH32: solc may keep a repeated constant in the data section.
    function _deployTreeDrop() internal returns (TimeLockMerkleDropH09 deployed) {
        deployed = new TimeLockMerkleDropH09();
        bytes memory code = address(deployed).code;
        bytes32 root = treeRoot();
        uint256 replaced;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word != ROOT) continue;
            assembly ("memory-safe") {
                mstore(add(add(code, 32), i), root)
            }
            ++replaced;
        }
        assertGt(replaced, 0, "root not found in runtime");
        vm.etch(address(deployed), code);
        assertEq(deployed.MERKLE_ROOT(), root);
    }
}
