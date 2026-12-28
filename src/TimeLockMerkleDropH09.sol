// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH09
/// @notice Hour 09 of the cee.wtf Secret Santa time-locked Merkle drop.
/// @dev Records claims only: no token, fees, payout, pause, upgrade, or ownership transfer.
///      Leaves are supplied already hashed; the protocol does not bind them to a caller or index.
contract TimeLockMerkleDropH09 is ReentrancyGuard {
    uint8 public constant DROP_HOUR = 9;
    uint256 public constant UNLOCK_AT = 1798682400;
    uint256 public constant EXPIRES_AT = 1798768800;
    bytes32 public constant MERKLE_ROOT = 0xf8bb0e476f5f3a25a28efc80259018f00f923f9b42171daf3ad5e9d156cbcefd;

    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    mapping(uint256 wordIndex => uint256 bits) private _claimedBitmap;
    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error NotYetExpired();
    error InvalidSweepRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour,
        uint256 indexed index,
        address indexed claimant,
        bytes32 leaf,
        uint64 claimedAt
    );

    event SweptAfterExpiry(address indexed to, uint256 amount);

    /// @dev Deployment is valid before, during, and after the claim window.
    constructor() {}

    /// @notice Accepts optional native ETH, recoverable only by the owner after expiry.
    receive() external payable {}

    function symbol() external pure returns (string memory) {
        return "TLMD09";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice The launch owner, fixed independently of the deploying factory or transaction origin.
    function owner() public pure returns (address) {
        return OWNER;
    }

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) public view returns (bool) {
        return (_claimedBitmap[index >> 8] & (uint256(1) << (index & 255))) != 0;
    }

    /// @notice Returns zeros for an index with no successful claim.
    function claimRecord(uint256 index)
        external
        view
        returns (address claimant, bytes32 leaf, uint64 claimedAt)
    {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Checks membership independently of time and claim status.
    /// @dev Plain OpenZeppelin verification, so it is true for `(MERKLE_ROOT, [])`. `claim` is stricter:
    ///      it also requires a non-empty proof.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    /// @notice Records the first successful claim for an index during the half-open claim window.
    /// @dev Checks intentionally run in time, duplicate, then proof order. No external calls occur.
    ///      An empty proof is rejected: OpenZeppelin's verifier accepts it exactly when the leaf equals
    ///      the public root, which proves no membership. A tree therefore needs at least two leaves.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index)) revert AlreadyClaimed();
        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        // The entire claim window is below type(uint64).max, so the timestamp cast is lossless.
        uint64 claimedAt = uint64(block.timestamp);
        _claimedBitmap[index >> 8] |= uint256(1) << (index & 255);
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sweeps the entire optional ETH balance to an owner-selected recipient after expiry.
    /// @dev A failed transfer reverts atomically; the owner can retry with a different recipient.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0) || to == address(this)) revert InvalidSweepRecipient();

        uint256 amount = address(this).balance;
        // A failed call also rolls back this event.
        emit SweptAfterExpiry(to, amount);
        (bool success,) = to.call{value: amount}("");
        if (!success) revert SweepFailed();
    }
}
