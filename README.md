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
The owner is the owner address the launch terms for this deployment name. The
brief requires zero constructor arguments, so it is a literal in the source rather
than a manifest value, independent of `msg.sender`, `tx.origin`, and the deploying
factory. Whoever releases the launch should compare it with the intended owner:
it cannot be corrected after deployment. Ownership cannot be transferred or renounced; its only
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
4. If `proof` is empty, or `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false:
   revert `InvalidProof()`.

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
| `verifyLeaf(leaf, proof)` | OpenZeppelin sorted-pair Merkle verification, independent of time or claim status. Plain `MerkleProof.verify`, so `(MERKLE_ROOT, [])` is true here although `claim` rejects it |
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

### Empty proofs are rejected

OpenZeppelin's verifier returns true for an empty proof exactly when the supplied
leaf equals the root. `MERKLE_ROOT` is a public constant, so that input proves no
membership: anyone could read it from the contract and record a claim at any
index. `claim` therefore reverts `InvalidProof()` for every empty proof.
`verifyLeaf` stays the plain verifier the brief specifies; a `true` from it is
necessary for a claim but, for the empty proof, not sufficient.

**The launch tree must have at least two leaves. The organizer must confirm this
before release.** In a single-leaf tree the root is the leaf and the empty proof
is the only valid one, so this vault would accept no claim at all, and the root
cannot be changed after deployment. The tree's shape cannot be determined from
the root; no leaf data was supplied with the brief. If the tree behind
`MERKLE_ROOT` has one leaf, rebuild it with at least two and replace the constant
before deploying.

What the guard does not do: it closes the path that needs no knowledge of the
tree. It does not bind a proof to an index or a caller. Once any valid
`(leaf, proof)` pair is public, through the organizer's proof data or the first
claim transaction, anyone can submit it at any unclaimed index, and an interior
node of the tree verifies like a leaf with a shorter proof.

### How the tests reach a successful claim

No leaf or proof of the launch tree is in this repository, so no claim can
succeed against the real root in a test. Tests of rejected claims, timing, views
and sweeping run against the application exactly as built. Tests of successful
claims run against a second instance whose runtime is the same compiled bytecode
with only the embedded root replaced by the root of a four-leaf test tree
(`vm.etch`); one test restores the root and checks the result is byte-for-byte the
built runtime. Nothing else is mocked.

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
- Before release, the organizer confirms the tree behind `MERKLE_ROOT` has at
  least two leaves (see "Empty proofs are rejected"); with one leaf nothing can
  be claimed.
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
rejection of the public root with an empty proof, valid and tampered proofs of a
four-leaf tree, invalid and duplicate claims, bitmap boundaries and maximum indexes, constructor
timestamps including zero and `uint256` maximum, factory ownership, runtime
opcode constraints, nonpayable claims, ETH conservation, sweep timing and access
control, rejected recipients, retry behavior, and guarded recursive sweeps. The
reentrancy test installs a test-only receiver at the owner address with `vm.etch`
so the recursive call is itself authorized and actually exercises the guard.

See [local validation notes](VALIDATION.md) for results and tool limitations.
