# TimeLockMerkleDropH09

Contracts-only Sepolia application for Hour 09 of 24 in the cee.wtf Secret Santa
(#simsanta) hourly Time-Lock Merkle Drop:
**“Hour 09 — DIDWord: 120 Bits Hiding Inside xb2urvqt5f4zzccjs46hysbf.”**

The vault records time-limited Merkle claims. It creates no token, distributes no
assets to claimants, charges no fees, and has no pause or upgrade mechanism.
`symbol()` is informational; `totalSupply()` always returns zero. This is not an
ERC-20 contract.

## Deployment parameters

| Parameter | Value |
| --- | --- |
| Target chain | Sepolia, chain ID `11155111` |
| Application | `src/TimeLockMerkleDropH09.sol:TimeLockMerkleDropH09` |
| Constructor arguments | None |
| Deployment value | `0` native ETH; constructor is nonpayable |
| Solidity compiler | `0.8.24` |
| EVM target | `shanghai` |
| Optimizer | Enabled, 200 runs |
| Bytecode metadata hash | `none` |
| `symbol()` | `TLMD09` |
| `totalSupply()` | `0` |
| `DROP_HOUR` | `9` |
| `UNLOCK_AT` | `1798682400` — 2026-12-31 02:00:00 UTC, inclusive |
| `EXPIRES_AT` | `1798768800` — 2027-01-01 02:00:00 UTC, exclusive for claims |
| Validity window | Exactly 86,400 seconds |
| `MERKLE_ROOT` | `0xf8bb0e476f5f3a25a28efc80259018f00f923f9b42171daf3ad5e9d156cbcefd` |
| Fixed owner | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |

The explicit task's Solidity 0.8.24 requirement takes precedence over the generic
0.8.26 reference template. All application constants are baked into the bytecode.
The owner is the supplied launch owner, independent of `msg.sender`, `tx.origin`,
and the deploying factory. Ownership cannot be transferred or renounced; its only
power is the post-expiry ETH sweep.

Deploy exactly one application from its compiled creation bytecode. There are no
external linked libraries, initializer calls, constructor dependencies, protocol
tokens, pools, proxies, or companion applications. Test helper contracts are not
deployment targets. The constructor never reads time or chain ID, so deployment
also succeeds during and after the window. A late deployment does not extend the
window. The deployer must select Sepolia; the contract does not impose a chain-ID
restriction.

This repository is the implementation handoff. The network's deployment stage
creates the launch manifest and broadcasts the deployment. No transaction has
been broadcast, and no deployed address is asserted here.

## Claim behavior

`claim(uint256 index, bytes32 leaf, bytes32[] proof)` is nonpayable and checks,
in this exact order:

1. Before `UNLOCK_AT`: revert `NotYetUnlocked()`.
2. At or after `EXPIRES_AT`: revert `DropExpired()`.
3. If this index is already claimed: revert `AlreadyClaimed()`.
4. If `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false: revert `InvalidProof()`.

On success, the contract sets the index's bit in a packed bitmap (256 indexes per
word), stores the caller, supplied leaf, and `uint64(block.timestamp)`, and emits:

```solidity
event DropClaimed(
    uint8 indexed dropHour,
    uint256 indexed index,
    address indexed claimant,
    bytes32 leaf,
    uint64 claimedAt
);
```

The timestamp conversion is lossless because successful claims are bounded by
`EXPIRES_AT`, which is well below the maximum `uint64`. There is no index limit;
even `type(uint256).max` is supported. Failed calls leave no record or claim event.
Claims make no external calls and transfer no ETH.

| View | Meaning |
| --- | --- |
| `isWindowOpen()` | `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT` |
| `isClaimed(index)` | Whether that index has a successful claim |
| `claimRecord(index)` | `(address claimant, bytes32 leaf, uint64 claimedAt)`; all zeros if unclaimed |
| `verifyLeaf(leaf, proof)` | OpenZeppelin sorted-pair Merkle verification, independent of time or claim status |
| `owner()` | The fixed launch owner |

Claim records persist after expiry and after sweeping.

## Proof and identity assumptions

The requested interface accepts a prehashed leaf. It does not derive the leaf
from an index, caller address, DIDWord, or secret. No leaf encoding or real tree
dataset was supplied, so none is invented here. The organizer is responsible for
publishing any intended leaf encoding, index assignments, and proofs off chain.

This API enforces uniqueness **per index only**. It does not enforce one claim per
leaf or address, or prove that a particular claimant is entitled to an index.
The same verified leaf may be recorded at multiple unclaimed indexes. A public
transaction can be copied and submitted by another caller before it is included.
Downstream consumers must not treat a recorded caller as authenticated identity
or automatically award assets based solely on these records.

The specified OpenZeppelin verifier also returns true for an empty proof when
the supplied leaf equals `MERKLE_ROOT`. The contract retains that behavior without
adding an unspecified proof-length or leaf-encoding requirement. Success tests
exercise this accepted input against the real, unchanged root. No test mocks
verification or replaces the application's root. Nonempty proof handling is
checked against sorted-pair folding, but no real tree's nonempty valid proof was
provided for end-to-end testing.

## Optional ETH and owner responsibilities

Anyone may send native ETH through `receive()` at any time. Such ETH is not
allocated to claimants and creates no refund or payout entitlement. Claims and
other application methods are nonpayable. There is no token recovery function.

Only the fixed owner can call `sweepAfterExpiry(address payable to)`, and only at
or after `EXPIRES_AT`. It sends the entire current ETH balance to the recipient,
with no fee. The recipient cannot be the zero address or the vault itself.
The function uses OpenZeppelin `ReentrancyGuard`; an unsuccessful recipient call
reverts atomically with `SweepFailed()`, allowing the owner to retry elsewhere.
`NotOwner()`, `NotYetExpired()`, and `InvalidSweepRecipient()` identify failed
preconditions. A successful sweep emits `SweptAfterExpiry(to, amount)`.

An empty-balance sweep is allowed and calls the recipient with zero value, so a
rejecting recipient can still cause it to revert. Subsequent donations can be
swept again. A recipient may send ETH back during its callback; any balance then
remaining can be recovered in a later sweep. There is no per-user fund ledger.

After launch:

- The deployment operator records the confirmed address and verifies the source
  using the compiler settings above; there are no post-deployment setters.
- The organizer distributes the intended proof data, explains the identity
  limitations, and monitors the fixed claim window using chain timestamps.
- The owner maintains control of the supplied address and selects an ETH-capable
  recipient for any post-expiry sweep. Loss of owner access leaves ETH stranded.
- The launch process performs its independent review before release. Local tests
  are functional verification, not an independent security audit.

## Build and tests

With Foundry and Solidity 0.8.24 available, run from the repository root:

```sh
forge build
FOUNDRY_FUZZ_SEED=0xd76e82fb9f5ede85271a68e9cca5759939aab76dd4428ad0bcfea2c92a134649 forge test
forge fmt --check
```

`foundry.toml` pins the same fuzz seed and 1,024 runs per fuzz test. Tests use
local chain state and `vm.warp`, with no RPC, environment reads, FFI, filesystem
permissions, or external accounts. All dependency sources and licences are
vendored; see [dependency provenance](lib/DEPENDENCIES.md).

The suite covers exact window boundaries, revert ordering, records and events,
invalid and duplicate claims, bitmap boundaries and maximum indexes, constructor
timestamps including zero and `uint256` maximum, factory ownership, runtime
opcode constraints, nonpayable claims, ETH conservation, sweep timing and access
control, rejected recipients, retry behavior, and guarded recursive sweeps. The
reentrancy test installs a test-only receiver at the owner address with `vm.etch`
so the recursive call is itself authorized and actually exercises the guard.

See [local validation notes](VALIDATION.md) for results and tool limitations.
