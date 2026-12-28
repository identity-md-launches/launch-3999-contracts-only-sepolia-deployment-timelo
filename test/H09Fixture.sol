// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH09} from "src/TimeLockMerkleDropH09.sol";

uint256 constant UNLOCK = 1798682400;
uint256 constant EXPIRY = 1798768800;
bytes32 constant ROOT = 0xf8bb0e476f5f3a25a28efc80259018f00f923f9b42171daf3ad5e9d156cbcefd;
address constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

abstract contract H09Fixture is Test {
    TimeLockMerkleDropH09 internal drop;
    address internal alice;
    address internal bob;

    function setUp() public virtual {
        vm.chainId(11155111);
        vm.warp(UNLOCK - 1);
        drop = new TimeLockMerkleDropH09();
        alice = makeAddr("alice");
        bob = makeAddr("bob");
    }
}
