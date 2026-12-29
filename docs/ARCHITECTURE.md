# AgentPermit-8004 architecture

[Quick start](../README.md) · [Wire fields](../src/libraries/PermitTypes.sol) · [Execution gateway](../src/ExecutionPermitGateway.sol) · [Measured receipts](evidence/M5-demo.json)

## Roles and trust assumptions

| Boundary | Responsibility | What the gateway still checks |
|---|---|---|
| Funds owner | Signs the root scope and controls local authorization versions | Root signer, debit account, target, amount, recipient or minimum output |
| Intermediate agents | Each signs the next hop as the preceding delegatee | Previous hash, signer, identity, current authority and monotonic scope |
| Executor | Directly submits the transaction | Caller equals the signed executor and final delegatee |
| Proposal source | Emits an untrusted business object | Has no ability to set a nonce, use keys, choose calldata or submit through the adapter |
| Authorization service | Loads trusted configuration, checks the entire chain and signs a single exact call | Gateway independently rechecks signed rules and live state |
| Registry admin, guardian and reviewers | Manage identity shutdown, policy versions, capability pauses and approvals | A user's revocation survives a review recovery |
| Vault initializer | Selects a trusted gateway once and seeds a closed local ledger | Both addresses point at each other. This pairing assumes honest setup |

The [ERC-8004 identity model](https://eips.ethereum.org/EIPS/eip-8004#identity-registry) supplies a token ID within a particular registry and chain. The gateway has a fixed local registry, which in turn pins one ERC-8004 address. The application interprets current `ownerOf(id)` as the controller. Delegation, spending, guardian review, policy versions and receipts here are project-specific extensions. ERC-721 approvals, `agentWallet`, metadata, reputation and validation records grant no spending power in this prototype.

Most Solidity units use a mock ERC-721. [Interop tests](../test/GatewayIdentityInterop.t.sol) and the [local deployment](../script/DeployLocal.s.sol) deploy the upstream bootstrap, proxy and implementation from [a pinned reference revision](../tools/interop/README.md). These checks are local. They do not establish the state of an existing public registry. Identity transfer away and back to the same address is invisible to a current-ownership query. Additional transfer history or owner-initiated revocation is needed for permanent invalidation in that case.

## Signed messages

The domain is `EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)`. Its name is `AgentPermit-8004`, version `1`, chain ID is read from the EVM and the verifying contract is the gateway. The ledger address is a signed target. The fields below appear in exactly this order. The separate transported `bytes signature` and `bytes gatewaySignature` are excluded from their own signed structures.

```text
DelegationHop(uint8 hopIndex,address delegator,address delegatee,uint256 agentId,uint256 allowedCapsMask,uint256 maxValuePerCall,address allowedTarget,address allowedRecipient,uint256 minOutFloor,uint64 swapAuthVersion,uint64 transferAuthVersion,bytes32 prevHopHash,uint64 deadline)
ExecutionPermit(bytes32 delegationTipHash,address owner,address executor,uint256 agentId,uint8 capabilityId,address target,bytes32 calldataHash,uint256 value,uint64 authVersion,uint64 policyVersion,uint256 nonce,uint64 deadline)
```

For either static-field message, `typeHash = keccak256(UTF8(typeString))` and `structHash = keccak256(abi.encode(typeHash, fields...))`. The signed digest is `keccak256(0x1901 || domainSeparator || structHash)`. This follows [EIP-712](https://eips.ethereum.org/EIPS/eip-712). [OpenZeppelin EIP712 and ECDSA](https://docs.openzeppelin.com/contracts/5.x/api/utils/cryptography) implement domain separation and EOA recovery. Signatures in the tests are 65 bytes, in `r || s || v` order.

The first previous hash is zero. The second signs the first struct hash, and the final struct hash is the permit's `delegationTipHash`. The signature bytes do not participate in the links. Submitting another transaction in the same domain does not change a valid signature. Replay protection is provided by `usedNonces[owner][nonce]`.

### Fixed vectors

[Hop 0](../test/fixtures/eip712/hop-0.json), [hop 1](../test/fixtures/eip712/hop-1.json) and [transfer](../test/fixtures/eip712/transfer.json) use synthetic addresses and nonzero versions on chain 31337. They deliberately differ from generated deployment addresses. Compare [Solidity checks](../test/PermitHashing.t.sol) with [Python checks](../demo/tests/test_vectors.py). Both check exact type hashes, domain, message hashes and final digests. The local Anvil runs additionally exercise Python-generated signatures against the deployed Solidity verifier.

```text
domainSeparator  0xc91e8e28f664d786c9b89e5ad050c44018575f4fe2b0f46a38ad069557d3a08c
hop typeHash     0xe476b7ee4600fc0865f1c72578eec5d26049416abb7559d80e1a455b8585239b
permit typeHash  0xe1944fa0912abc4ca90822cac6bf66db9c4d9759a746ed70f597f901c4b49d15
hop 0 struct     0x01fa73643e9528cb8ff4633dda94feef2b7d524104a6254c1eb05443cff7e5f9
hop 0 digest     0x964ddcb85670b89efcdbfbec097855a64a28e88b4664362ee87debb0e2277e1b
hop 1 struct     0x82ea622695c92a9e82effee0a99c248a9ea15172518b8e719dd8d6262285e79f
hop 1 digest     0x887e2afe515e0a3251d48d5ca830e45da7374aa9c3ef9551139af146b96d4164
calldata hash    0x4f0252d9f17173058fa47078898034b6e7181a85f4d8ad4736b4b7ca5c067667
permit struct    0x7b8ea448ed3fca4575deee1658e82dff0f1bf6d216b41761311f4e41c70e0834
permit digest    0x53a37815b01c71b7a744251f0f3eaf227c0abae88e698d4da942a0fcaa1ef350
```

## Execution path

1. Accept 1–4 indexed hops. Every agent ID must be distinct. ID 0 is legal. The grantor must be the owner on hop zero or the previous delegatee thereafter. Each hop must carry a valid signature, nonzero limit, allowed mask and target.
2. The child mask must be a subset, its amount ceiling no higher and deadline no later. Target, recipient and output floor remain unchanged across all hops. Equality is allowed, including at the deadline. The mask is `1` for swap, `2` for transfer or `3` for both. Capability IDs are 0 and 1 respectively. Lending is reserved and rejected.
3. Check the signed tip, final agent, caller, vault, capability, positive value and expiry. Verify the hash of the exact inner call, then the permit signature. Decode the allowed [ABI calls](https://docs.soliditylang.org/en/latest/abi-spec.html) with exactly three 32-byte words and one selector. Address words must be canonical.
4. For each agent, check current identity and local activity, pause, owner-specific revocation and the relevant signed capability version. Check the final permit version and target policy version. All checks refer to execution-time state.
5. Check and mark the owner-scoped nonce. Under the reentrancy guard, call only the immutable vault. Emit `PermitExecuted` on success. A bubbled vault error reverts both the ledger operation and this nonce write. The Ethereum transaction itself can still be mined and consume gas.

| Call | Selector | Accounting rule |
|---|---|---|
| `transferOut(address,address,uint256)` | `0x078d3b79` | Signed owner loses exactly `value`, signed recipient receives it |
| `swap(address,uint256,uint256)` | `0x9f1d0f59` | Signed owner loses `value` input atoms and receives `value × 500,000,000` output atoms. Both the grant floor and actual minimum output must pass |
| `executeWithPermit` | `0x994450ef` | Nonpayable gateway entry point. Only the inner bytes are committed by `calldataHash` |

## Independent state dimensions

```mermaid
stateDiagram-v2
    [*] --> Active
    Active --> Paused: guardian pauses capability
    Paused --> OneVote: eligible reviewer passes
    OneVote --> Active: second distinct eligible reviewer passes
    OneVote --> Paused: failed review or required restart
    Paused --> Paused: failure opens next round
    Active --> Disabled: admin revokes agent
    Paused --> Disabled: admin revokes agent
    OneVote --> Disabled: admin revokes agent
```

The diagram shows the pause/recovery state for one agent capability and the overriding permanent shutdown. Separately, an owner may withdraw and reauthorize a capability. Both changes increment the `(owner, agentId, cap)` version. Clearing a pause never clears that revocation. A policy manager can invalidate previous permits by incrementing the vault's policy version. A fresh permit cannot repair a stale signed grant.

Review receipt IDs must be unique across the registry. Passing votes require different approved reviewers. Controller changes or loss of the first reviewer's eligibility require a guardian restart. A failed vote resets the count and begins a new round. The original and current controllers cannot review their own pause. Different addresses can belong to one person. Neither permanent local shutdown nor reviewer decisions modify the external identity NFT.

## Proposal boundary and evidence

[Policy](../demo/policy.py) enforces an exact field set. Addresses must match local policy, money must be positive integer atoms and a swap must supply a minimum. The service checks signatures, scope and current registry state independently before it encodes and signs the call. The [signer](../demo/signer.py) reserves successive nonces in memory, skipping spent values. This assumes a single process for a fresh local deployment. A production service needs durable, concurrent allocation and isolated signing. Off-chain preferences that were never encoded or signed depend on the service.

The default source is [fixed JSON](../demo/fixtures/proposals.json). The optional [Ollama adapter](../demo/providers/ollama.py) receives an instruction and four public addresses. It has no wallet or tool interface. Its JSON is treated as untrusted. A model error produces no fallback permit. This design does not establish general immunity to prompt injection or guarantee a favorable price.

[Receipt decoding](../demo/receipts.py) checks the actual sender's transaction count, transaction hash, receipt status, event emitters, balances and application nonce in conjunction with [the scenarios](../demo/scenarios.py). For failed transactions, the harness requires a single transaction in that block and replays its input via `eth_call` against the parent state. The recorded failures are independent of a one-block time difference. Time-dependent failures would need an exact block-context trace. [Independent evidence checks](../tools/check_demo.py) replay ledger expectations from the saved JSON, check the exact error bytes, track issued permits and compare the two reviewers. The saved artifacts support inspection. A fresh local run is needed for independent execution.

## Deployment and reproducibility

The default is a loopback-only Cancun Anvil at chain ID 31337. [The script](../script/DeployLocal.s.sol) bootstraps a fresh reference registry, registers four identities, transfers each to its controller, configures the admin/guardian/reviewers, seeds 500 mock USDC for Alice and binds both sides once. [The harness](../demo/local.py) confirms 19 setup transactions one at a time, checks the hashes against the local receipts, then checks the configuration. Publicly reproducible test keys and local balances are disposable. Never use these roles on a public network.

| Component | Version or scope |
|---|---|
| Foundry / native solc | 1.7.1 / 0.8.24, optimizer 200, via IR, Cancun |
| forge-std / OpenZeppelin | 1.9.7 / 5.1.0, [locked archives](../tools/dependencies.lock.json) |
| Reference identity | `2.0.0`, OpenZeppelin 5.4.0, separate Shanghai compilation, [rebuild steps](../tools/interop/README.md) |
| Python signing and ABI | eth-account 0.13.7, eth-abi 5.2.0, [complete constraints](../demo/requirements.txt) |

For a future separately authorized testnet deployment, keep different RPC configuration, funded test-only accounts, role keys, identity addresses and verifying domains per network. Ethereum Sepolia uses chain ID 11155111 and Base Sepolia uses 84532. [Ethereum networks](https://ethereum.org/en/developers/docs/networks/) · [Base network settings](https://docs.base.org/base-chain/quickstart/connecting-to-base). The local script rejects other chain IDs. There are no public deployment addresses or public-network receipts in this repository.
