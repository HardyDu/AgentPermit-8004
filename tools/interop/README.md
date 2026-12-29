# ERC-8004 identity fixture

The offline [integration test](../../test/IdentityInterop.t.sol) deploys three upstream contracts from [erc-8004/erc-8004-contracts at b9e466c](https://github.com/erc-8004/erc-8004-contracts/tree/b9e466c250744a7e06b13dff9d3c2844ed64f825/contracts). The [fixture](../../test/fixtures/identity/creation.json) holds their creation bytecode before constructor arguments. No external RPC, funded account, private key or FFI is used by the test.

1. Deploy the upstream `HardhatMinimalUUPS` test implementation and initialize an `ERC1967Proxy` with it. This sets up the proxy owner.
2. Deploy `IdentityRegistryUpgradeable`, then call `upgradeToAndCall` on the proxy with the registry's owner-only initializer. Check that the implementation reports version `2.0.0`.
3. Register an identity, use the returned token ID and compare the local controller check with the external owner before and after transfer. Test an approved operator and a local revocation separately. The first ID in this particular release is zero.

These tests exercise one pinned implementation in the local Forge EVM. They establish no claim about the state of a public deployment or the behavior of another revision.

## Reproduction

After the normal project bootstrap, run the following from the repository root in PowerShell.

```powershell
. ./tools/Use-Foundry.ps1
python tools/interop/rebuild.py --solc $env:FOUNDRY_SOLC
forge test --match-contract IdentityInteropTest -vvv
```

The optional rebuild uses the Python standard library and native solc 0.8.24+commit.e11b9ed9. It downloads five inputs into `.local/interop/` on first use. It checks all source SHA-256 and archive SHA-512 digests on every run, compiles unmodified sources and compares all three creation byte sequences. Pass `--write` only when intentionally regenerating the fixture. A normal `forge test` uses the checked-in JSON directly.

The compiler settings follow the [upstream configuration](https://github.com/erc-8004/erc-8004-contracts/blob/b9e466c250744a7e06b13dff9d3c2844ed64f825/hardhat.config.ts#L478-L490) with Shanghai, IR and 200 optimizer runs. OpenZeppelin Contracts and Contracts Upgradeable are both 5.4.0 per the [upstream lockfile](https://github.com/erc-8004/erc-8004-contracts/blob/b9e466c250744a7e06b13dff9d3c2844ed64f825/package-lock.json). The separate standard JSON compilation keeps these versions isolated from the application dependencies. The local source-unit paths and metadata are defined by `rebuild.py`.

| Contract | Creation bytes | SHA-256 of raw bytes |
|---|---:|---|
| ERC1967Proxy | 690 | `37324f01d4e49e553b733201332312e7a2deceb6a7a96b27a0ec59dba0d2ca4f` |
| HardhatMinimalUUPS | 2,327 | `11c49b2196389c8a5b65aa11f330f340cf375f5db4eced00679fd5bc1874148e` |
| IdentityRegistryUpgradeable | 14,688 | `d88ee306e473605d957d6fe2ebb67fe57a511069a8c8eedccb7977d5424d895f` |

The three upstream Solidity files carry SPDX identifier MIT. Their OpenZeppelin dependencies use the [MIT license](../../test/fixtures/identity/LICENSE-OpenZeppelin.txt).
