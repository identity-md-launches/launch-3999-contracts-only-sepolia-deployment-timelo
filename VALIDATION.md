# Local validation

Final result of this revision: **40 tests passed, zero failed, zero skipped** with
Foundry 1.8.3 and Solidity 0.8.24. Eleven fuzz tests each ran 1,024 cases with
seed `0xd76e82fb9f5ede85271a68e9cca5759939aab76dd4428ad0bcfea2c92a134649`.

## Revision: empty proofs

A reviewer showed that `claim(index, MERKLE_ROOT, [])` succeeded for any caller.
Reproduced with the reviewer's test, which failed on the previous tree with
`next call did not revert as expected`. `claim` now reverts `InvalidProof()` for an
empty proof; the reviewer's test passes. The consequence for a single-leaf tree
and the limits of the guard are in the README under "Empty proofs are rejected".
Whether the launch tree has at least two leaves was not and cannot be checked
here: it is an open item for the organizer.

Success-path tests previously used the root as the leaf. They now use real
two-element proofs against a four-leaf test tree, on the built runtime with only
its root replaced, as the README describes.

## Checks completed

| Check | Result |
| --- | --- |
| Build with pinned Solidity version | Passed |
| Unit, fuzz, and warp tests | 40 passed |
| Reviewer's root-as-leaf proof test | Failed before the change, passes after |
| `forge fmt --check` | Passed |
| `sha256sum --check lib/SHA256SUMS` | All 33 files match the repository's bytes |
| Vendored files against upstream archives | 13 byte-identical, 20 whitespace-only differences, 0 content differences |
| Constructor ABI | Zero arguments, nonpayable |
| Compiler metadata | Solidity 0.8.24, Shanghai, optimizer 200 runs, bytecode hash `none` |
| Application initcode | 2,355 bytes, no external library links |
| Application runtime | 2,322 bytes, below the 24,576-byte limit |
| Protected-style runtime opcode scan | Passed |
| Factory deployment and fixed owner | Passed |

The application ABI exposes only the requested constants, informational views,
claim methods, `owner()`, and `sweepAfterExpiry()`, plus the ETH receiver. Source
review found no environment-dependent tests, external services, initializer,
ownership mutation, token issuance, pause, or upgrade path.

## Vendored sources

The previous version of this file said all 33 vendored files matched their
recorded hashes. That was wrong for the committed tree: the recorded hashes were
upstream's, and `forge fmt` had re-wrapped twenty of the files, so
`sha256sum --check lib/SHA256SUMS` failed for them. In this revision both upstream
archives were downloaded again (their SHA-256 match `lib/DEPENDENCIES.md`), every
upstream hash in the old list was confirmed against them, and each of the 33
files was compared: 13 byte-identical, 20 identical once whitespace is removed,
none different in content. `lib/SHA256SUMS` now records the repository's bytes
and passes; the upstream hashes are kept as `lib/SHA256SUMS.upstream`.

## Commands

```sh
forge build
FOUNDRY_FUZZ_SEED=0xd76e82fb9f5ede85271a68e9cca5759939aab76dd4428ad0bcfea2c92a134649 forge test
forge fmt --check
sha256sum --check lib/SHA256SUMS
```

These ran with the pinned compiler from the machine's installed versions. No
compiler path or offline override is in `foundry.toml`, and no compiler binary is
part of the deliverable. Dependencies are all vendored and need no network.

## Review notes and limits

Foundry's build linter reports heuristic warnings. They were reviewed without
disabling the detectors:

- Timestamp comparisons are the specified access boundaries. This application
  intentionally uses chain time and does not use timestamps for randomness.
- The `uint64` cast follows the expiry check, which bounds every successful
  timestamp below `1798768800`.
- The claim-event warning does not correspond to an external interaction:
  `isClaimed` is called internally and OpenZeppelin Merkle verification is an
  internal library operation. The claim path makes no external calls.
- The ETH-call warning is covered by OpenZeppelin's storage reentrancy guard,
  entered before the call. An authorized recursive-sweep test verifies the exact
  guard error. A rejected receiver preserves the balance and claim records;
  another recipient can subsequently receive the entire balance.

Success tests use a four-leaf test tree, not the launch tree, whose leaves were
not supplied; no claim against the real root is exercised end to end. The
interface's caller/index binding limits are documented in the README and pinned
by two tests (the same pair recorded at two indexes by two callers, and an
interior node accepted as a leaf). These tests do not establish identity
authentication or an asset entitlement.

The pinned deployment-floor inputs were read. Their full network harness depends
on deployment-stage manifest values and was not executed here; local tests cover
CREATE2 construction, owner independence, runtime size, and the same opcode scan.
Slither, Mythril, a live Sepolia deployment, explorer verification, and an
independent security audit were not performed. Deployment and independent review
remain responsibilities of the launch process.
