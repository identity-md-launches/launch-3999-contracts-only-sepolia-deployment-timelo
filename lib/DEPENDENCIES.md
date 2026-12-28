# Vendored dependencies

All dependencies are ordinary source files in this repository. No submodules,
package installation, external libraries, or network access are needed to build
once Foundry and Solidity 0.8.24 are available. Production library functions are
internal and compiled into the standalone vault's bytecode.

| Package | Pinned release | Included files | Licence |
| --- | --- | --- | --- |
| [OpenZeppelin Contracts](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.0.2) | v5.0.2 | `MerkleProof.sol`, `ReentrancyGuard.sol`, `LICENSE` | MIT |
| [forge-std](https://github.com/foundry-rs/forge-std/tree/v1.9.7) | v1.9.7 | `src/`, `LICENSE-MIT`, `LICENSE-APACHE` | MIT or Apache-2.0 |

These are unmodified upstream files. `SHA256SUMS` records their individual hashes
with paths relative to the project root. Verify them from that root with:

```sh
sha256sum --check lib/SHA256SUMS
```

Source archives used:

- `https://codeload.github.com/OpenZeppelin/openzeppelin-contracts/tar.gz/refs/tags/v5.0.2`
  SHA-256: `18c7b7e949b9a82dcd8cd394426c9c2636dfc263aa2317d4749dbfa0c7b3925a`
- `https://codeload.github.com/foundry-rs/forge-std/tar.gz/refs/tags/v1.9.7`
  SHA-256: `45157353ab49eab01d294565866731e599b32401757229689ee459aa26b7ee94`

Only the selected files listed above were extracted; upstream build outputs,
repository metadata, workflows, and package-manager dependencies are omitted.
