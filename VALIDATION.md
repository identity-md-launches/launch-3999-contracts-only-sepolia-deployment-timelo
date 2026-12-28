# Local validation

Final result: **34 tests passed, zero failed, zero skipped** with Foundry 1.8.4
and Solidity `0.8.24+commit.e11b9ed9`. Ten fuzz tests each ran 1,024 cases with
seed `0xd76e82fb9f5ede85271a68e9cca5759939aab76dd4428ad0bcfea2c92a134649`.

The final test run used four worker threads and disabled Foundry's dynamic test
linking so constructor and CREATE2 tests execute ordinary creation bytecode.

## Checks completed

| Check | Result |
| --- | --- |
| Build with pinned Solidity version | Passed |
| Unit, fuzz, and warp tests | 34 passed |
| `forge fmt --check` | Passed |
| Vendored source SHA-256 checks | All 33 files matched |
| Constructor ABI | Zero arguments, nonpayable |
| Compiler metadata | Solidity 0.8.24, Shanghai, optimizer 200 runs, bytecode hash `none` |
| Application initcode | 2,344 bytes, no external library links |
| Application runtime | 2,311 bytes, below the 24,576-byte limit |
| Protected-style runtime opcode scan | Passed |
| Factory deployment and fixed owner | Passed |

The application ABI exposes only the requested constants, informational views,
claim methods, `owner()`, and `sweepAfterExpiry()`, plus the ETH receiver. Source
review found no environment-dependent tests, external services, initializer,
ownership mutation, token issuance, pause, or upgrade path.

## Local compiler-cache limitation

The first plain `forge build` attempt returned
`Error: Read-only file system (os error 30)`. An offline diagnostic confirmed that
the local compiler cache did not contain Solidity 0.8.24. For local checks only,
the official 0.8.24 binary was downloaded from `ethereum/solc-bin`, checked against
the release's SHA-256, and placed in disposable `test/scratch/`.

Successful commands used the identical compiler version pinned in the project:

```sh
forge build --use test/scratch/solc-0.8.24 --sizes
FOUNDRY_FUZZ_SEED=0xd76e82fb9f5ede85271a68e9cca5759939aab76dd4428ad0bcfea2c92a134649 forge test --use test/scratch/solc-0.8.24 --no-dynamic-test-linking --threads 4 -vv
forge fmt --check
sha256sum --check lib/SHA256SUMS
```

No compiler path or offline override is committed in `foundry.toml`, and no
compiler binary is part of the deliverable. The ordinary commands in the README
use the verifier's installed Solidity 0.8.24. Dependencies themselves are all
vendored and require no network.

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

Success tests use the documented `leaf == root`, empty-proof input. The supplied
interface's caller/index binding limitations and the absence of an organizer
tree fixture are documented in the README. These tests do not establish
identity authentication or an asset entitlement.

The pinned deployment-floor inputs were read. Their full network harness depends
on deployment-stage manifest values and was not executed here; local tests cover
CREATE2 construction, owner independence, runtime size, and the same opcode scan.
Slither, Mythril, a live Sepolia deployment, explorer verification, and an
independent security audit were not performed. Deployment and independent review
remain responsibilities of the launch process.
