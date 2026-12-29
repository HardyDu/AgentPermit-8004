# AgentPermit-8004

[![Verify](https://github.com/HardyDu/AgentPermit-8004/actions/workflows/verify.yml/badge.svg?branch=main)](https://github.com/HardyDu/AgentPermit-8004/actions/workflows/verify.yml)
**Solidity 0.8.24** · **Foundry 1.7.1** · **Python 3.10+** · **Local research prototype**

Alice lets a planning agent spend up to 100 USDC per call. The planner delegates up to 60 to an executor. A separate service approves one transfer of 40 to Bob. What happens if the executor changes the recipient after signing?

The gateway rejects the transaction with `CalldataHashMismatch()`. The ledger and permit nonce stay unchanged. Submitting the original bytes still works. You can [inspect the recorded outcomes](docs/evidence/M5-demo.json) or reproduce both transactions on a disposable Anvil chain. All assets are simulated.

[Architecture](docs/ARCHITECTURE.md) · [Chinese walkthrough / 中文分步讲解](docs/learning/从零走读AgentPermit.md) · [Receipt viewer preview](docs/evidence/M5-preview.png) · [Release report](docs/M5-验收报告.md) · [Test evidence](docs/evidence/M5-python.txt)

## How it works

```mermaid
flowchart LR
    Alice["Alice · funds owner"] -->|"signed hop · 100 / 30 min"| Plan["Planner"]
    Plan -->|"signed hop · 60 / 10 min"| Exec["Executor"]
    Input["Fixture or local model"] -->|"untrusted proposal"| Policy["Policy + permit signer"]
    Policy -->|"one exact call · 40 / 5 min"| Exec
    Exec -->|"chain + permit + calldata"| GW["ExecutionPermitGateway"]
    GW -->|"check each identity and capability"| Registry["AgentDelegationRegistry"]
    Registry -->|"live ownerOf"| ID["ERC-8004 Identity Registry"]
    GW -->|"consume nonce and call"| Vault["MockDeFiVault"]
```

- [ERC-8004](https://eips.ethereum.org/EIPS/eip-8004) provides identity. This prototype uses current token ownership as the controller rule. The project's own delegation format defines spending authority.
- [EIP-712](https://eips.ethereum.org/EIPS/eip-712) binds the typed messages to a chain and a gateway. Every hop signs independently. The gateway also checks the actual caller, live versions, exact call bytes and decoded arguments.
- A local policy service validates proposals and builds calldata itself. The model receives public context only. Neither the default demo nor CI needs an API key, wallet extension, paid RPC or real assets.

## Quick start

Clone `HardyDu/AgentPermit-8004` with an account that can read the repository. Run from the project root. Use x64 Windows with PowerShell or x64 Linux with Bash. Python 3.12 or 3.13 is recommended. The first setup needs internet access to download the [pinned tools and libraries](tools/dependencies.lock.json) and [Python packages](demo/requirements.txt). Later runs use local files.

**Windows**

```powershell
git clone https://github.com/HardyDu/AgentPermit-8004.git
cd AgentPermit-8004
python tools/bootstrap.py
. ./tools/Use-Foundry.ps1
python -m venv .local/py
.\.local\py\Scripts\python.exe -m pip install --only-binary=:all: -r demo/requirements.txt
forge build
.\.local\py\Scripts\python.exe -m demo --report .local/demo.json --html .local/demo.html
```

**Linux**

```bash
git clone https://github.com/HardyDu/AgentPermit-8004.git
cd AgentPermit-8004
python3 tools/bootstrap.py
source tools/use-foundry.sh
python3 -m venv .local/py
source .local/py/bin/activate
python -m pip install --only-binary=:all: -r demo/requirements.txt
forge build
python -m demo --report .local/demo.json --html .local/demo.html
```

Open `.local/demo.html` in a browser. Each row expands into before/after balances, the permit number, receipt, events and any decoded revert. The viewer contains no JavaScript or external resources. A [saved HTML copy](docs/evidence/M5-demo.html) is available for download. GitHub's file viewer shows the source, so open the file locally to use it.

The demo starts a new loopback-only Anvil on a free port, deploys the [pinned reference proxy](tools/interop/README.md), waits for each of 19 initialization transactions and checks its receipt, and stops its child process. It never connects to your existing chain. Run one deployment at a time per checkout because Forge uses a shared broadcast log. Every scenario starts from its own restored snapshot. The same transaction hash can therefore appear in more than one scenario.

## Read the results

| Scenario | What to verify | Permit signatures | Executor transactions |
|---|---|---:|---:|
| Transfer and replay | Alice moves from 500 to 460, Bob gets 40. The second submission reverts with `NonceAlreadyUsed`. | 1 | 2 |
| Policy denials | The wrong recipient and an amount of 80 are denied before signing. Neither request has a receipt. | 0 | 0 |
| Tamper and retry | Altered bytes revert. The unchanged signed call succeeds with the original nonce. | 1 | 2 |
| Selective revocation | Revoking the planner's transfer capability leaves an already signed swap usable. Reauthorization requires a new delegation version. | 3 | 4 |
| Pause and recovery | One review cannot clear a pause. A second distinct approval restores execution of the still-current permit. | 1 | 3 |

The five scenarios produce **22 steps**, including 11 executor transactions and five separate governance transactions. The six permit signatures exclude the original delegation signatures. A failed transaction consumes an Ethereum account nonce and gas. Its application-level permit nonce rolls back to the prior value.

[![Local receipt explorer with Alice and Bob balances, gas and a replay rejection](docs/evidence/M5-preview.png)](docs/evidence/M5-demo.html)

## Reproduce the checks

Use the same toolchain environment as above. On Windows, substitute `.\.local\py\Scripts\python.exe` for `python` in these commands, or activate that virtual environment first.

```bash
forge fmt --check
forge build
forge test -vvv
forge snapshot --threads 4 --check
python tools/invariant_coverage.py
python -m unittest discover -s demo/tests -v
python tools/check_demo.py .local/demo.json .local/demo.html
python -m demo.gas --check docs/evidence/M4-gas.json
```

The reference run includes 97 Forge tests, four fuzz properties with 256 inputs each, one invariant with 128 sequences of 32 calls, and 32 Python tests. The fuzz and invariant functions are included in the 97. [CI](.github/workflows/verify.yml) also runs a second seeded campaign with 512 dictionary-assisted inputs per property and runs the offline demo in a Linux network namespace with only loopback enabled.

`forge snapshot --threads 4` regenerates the test-function baseline. Keep the worker count fixed for comparison because Foundry partitions the fuzz campaign across workers. `tools/bootstrap.py` installs the pinned Solidity libraries directly. `forge install` has no submodules to resolve in this checkout.

### Threats and checks

| Condition | Representative test | Enforcement |
|---|---|---|
| Proposal requests another recipient or amount | [`test_wrong_recipient_and_out_of_bounds_request`](demo/tests/test_policy.py) | No signature or submission |
| Signed bytes changed in transit | [`test_Revert_PromptInjection_TamperedRecipientCalldata`](test/DelegationAndPermit.t.sol) | Compare calldata hash |
| Service signed an invalid call | [`test_SignedTransferWrongOwnerRecipientOrAmount`](test/PermitBoundary.t.sol) | Decode and validate business arguments |
| Child broadens a grant | [`test_Revert_CrossHopPrivilegeEscalation`](test/DelegationAndPermit.t.sol) | Enforce monotonic limits and inherited scope |
| A controller changes or an agent loses authority | [`test_MiddleIdentityMoved`](test/GatewayGovernance.t.sol) | Re-read every identity and capability |
| Permit was used once | [`testFuzz_UniqueNonceCannotReplay`](test/PermitGatewayFuzz.t.sol) | Owner-scoped nonce |
| Nested execution or vault failure | [`test_Revert_ReentrancyAttack`](test/DelegationAndPermit.t.sol) | Guard, update before calling, atomic rollback |
| Sequences of governance and execution calls | [`invariant_LedgerAndAuthorityMatchIndependentModel`](test/PermitGatewayInvariant.t.sol) | Independent balance, nonce, review and version model |

### Mined gas

| Operation | 1 hop | 2 hops | 3 hops | 4 hops |
|---|---:|---:|---:|---:|
| Transfer | 142,489 | 172,626 | 203,056 | 233,646 |
| Swap | 142,551 | 172,713 | 203,107 | 233,698 |

These values come from [eight mined receipts](docs/evidence/M4-gas.json) using 40 mock USDC, nonce 17, the same initial state and a fixed local timestamp. Foundry's [test-function snapshot](.gas-snapshot) includes setup performed within each test. Public-network fees and L2 data costs are outside this measurement.

## Optional model

With a local Ollama server and an installed local model of your choice, replace `MODEL_NAME` below. No remote model provider or token is configured. Pass only a non-sensitive instruction.

```bash
python -m demo --ollama MODEL_NAME --instruction "Propose sending 40 USDC to Bob." --report .local/model.json --html .local/model.html
```

The [adapter](demo/providers/ollama.py) sends a [structured-output request](https://docs.ollama.com/capabilities/structured-outputs) only to `http://127.0.0.1:11434/api/chat`. It rejects redirects, duplicate fields, malformed responses and cloud model names. Use a locally installed model and disable cloud routing in your own server. The same policy, signing and execution code handles either proposal source. A missing server stops the model run without substituting fixtures. The bundled evidence uses fixed proposals. The adapter has offline tests, with no live model inference claimed.

## Boundaries

This is an unaudited local teaching project. **Never fund its deterministic test roles.** The ledger uses 6-decimal mock USDC and 18-decimal mock WETH at a fixed 2,000:1 rate. The sample only updates internal balances and has no withdrawal path for real tokens. Do not send tokens to it. Per-call ceilings do not cap aggregate spending. A locally trusted configuration stands in for owner-confirmed policy. The signer and model interface share a demo process, so production key isolation, concurrent nonce allocation, finality, ERC-1271 wallets and production custody need separate designs.

Read the [trust assumptions, typed schemas and deployment notes](docs/ARCHITECTURE.md) before adapting the code. Solidity sources carry their own SPDX identifiers. The [upstream fixture notice](tools/interop/README.md) records source revisions and third-party licensing. No public-network deployment or external bounty submission is implied.
