# Vendored dependencies

All dependencies are ordinary source files in this repository. No submodules,
package installation, external libraries, or network access are needed to build
once Foundry and Solidity 0.8.24 are available. Production library functions are
internal and compiled into the standalone vault's bytecode.

| Package | Pinned release | Included files | Licence |
| --- | --- | --- | --- |
| [OpenZeppelin Contracts](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.0.2) | v5.0.2 | `MerkleProof.sol`, `ReentrancyGuard.sol`, `LICENSE` | MIT |
| [forge-std](https://github.com/foundry-rs/forge-std/tree/v1.9.7) | v1.9.7 | `src/`, `LICENSE-MIT`, `LICENSE-APACHE` | MIT or Apache-2.0 |

The sources are upstream's, but not all of them are upstream's bytes. Thirteen of
the 33 files are byte-identical to the archives below, including
`ReentrancyGuard.sol` and all three licence files. The other twenty, the production
`MerkleProof.sol` and nineteen files under `forge-std/src`, were re-wrapped by
`forge fmt` with this project's `line_length = 110`. They differ from upstream in
whitespace and line breaks only: with all whitespace removed, each is identical
to its upstream file. No vendored file was edited by hand.

Two hash lists are kept, with paths relative to the project root:

- `SHA256SUMS` — the files as they are in this repository. This is the check to run:

  ```sh
  sha256sum --check lib/SHA256SUMS
  ```

- `SHA256SUMS.upstream` — the same files as they are in the upstream archives. It
  is a reference for comparing against a fresh download and is expected to fail
  for the twenty reformatted files when run against this tree.

The reformatted files are `lib/openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol`
and, under `lib/forge-std/src/`: `StdAssertions.sol`, `StdChains.sol`,
`StdCheats.sol`, `StdConstants.sol`, `StdInvariant.sol`, `StdJson.sol`,
`StdMath.sol`, `StdStorage.sol`, `StdToml.sol`, `StdUtils.sol`, `Vm.sol`,
`console.sol`, and `interfaces/` `IERC1155.sol`, `IERC4626.sol`, `IERC6909.sol`,
`IERC721.sol`, `IERC7540.sol`, `IERC7575.sol`, `IMulticall3.sol`.

To confirm a reformatted file against upstream, extract the archive and compare
with whitespace removed, for example:

```sh
tr -d '[:space:]' < lib/openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol | sha256sum
tr -d '[:space:]' < openzeppelin-contracts-5.0.2/contracts/utils/cryptography/MerkleProof.sol | sha256sum
```

`forge fmt --check lib` passes on this tree, so formatting it again changes nothing.

Source archives used:

- `https://codeload.github.com/OpenZeppelin/openzeppelin-contracts/tar.gz/refs/tags/v5.0.2`
  SHA-256: `18c7b7e949b9a82dcd8cd394426c9c2636dfc263aa2317d4749dbfa0c7b3925a`
- `https://codeload.github.com/foundry-rs/forge-std/tar.gz/refs/tags/v1.9.7`
  SHA-256: `45157353ab49eab01d294565866731e599b32401757229689ee459aa26b7ee94`

Only the selected files listed above were extracted; upstream build outputs,
repository metadata, workflows, and package-manager dependencies are omitted.
