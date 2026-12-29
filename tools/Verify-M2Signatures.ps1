# Replay the three PUBLIC test signatures from docs/evidence/M2-trace.txt, lines 57-63.
# Run with pwsh 7.3+ for native JSON argument handling. No wallet, RPC, or private keys are used.
$ErrorActionPreference = 'Stop'
$PSNativeCommandArgumentPassing = 'Standard'
. "$PSScriptRoot/Use-Foundry.ps1"
$fixtures = Join-Path $PSScriptRoot '../test/fixtures/eip712'

# The local Forge run used deployed addresses and initial versions, unlike the fixed JSON vectors.
$alice = '0x328809Bc894f92807417D2dAD6b7C998c1aFdac6'
$planner = '0xD745a8A6e07E930411D4a5280aef541968138EC7'
$executor = '0x4AFF9DA56beE9417ae4be3933b24f77b3E29CA30'
$signer = '0xF90F7fa10A8b7603270B0283863dDF04E518DbE0'
$bob = '0x1D96F2f6BeF1202E4Ce1Ff6Dad0c2CB002861d3e'
$vault = '0xF62849F9A0B5Bf2913b396098F7c7019b51A820a'
$gateway = '0x5991A2dF15A8F6A256D3Ec51E99254Cd3fb576A9'
$hop0 = Get-Content -LiteralPath "$fixtures/hop-0.json" -Raw | ConvertFrom-Json
$hop1 = Get-Content -LiteralPath "$fixtures/hop-1.json" -Raw | ConvertFrom-Json
$permit = Get-Content -LiteralPath "$fixtures/transfer.json" -Raw | ConvertFrom-Json
foreach ($entry in @($hop0, $hop1, $permit)) {
    $entry.domain.verifyingContract = $gateway
}
foreach ($hop in @($hop0, $hop1)) {
    $hop.message.allowedTarget = $vault
    $hop.message.allowedRecipient = $bob
    $hop.message.swapAuthVersion = 0
    $hop.message.transferAuthVersion = 0
}
$hop0.message.delegator = $alice
$hop0.message.delegatee = $planner
$hop1.message.delegator = $planner
$hop1.message.delegatee = $executor
$hop1.message.prevHopHash = '0x3d80e1612e16e46133d00b7fd59633ca5ad6b1209512db21343a34223abceed9'
$permit.message.delegationTipHash = '0xc03804d878139ba0fcedcc20183d2d1ca72c6214071efe438991265b00ef86cf'
$permit.message.owner = $alice
$permit.message.executor = $executor
$permit.message.target = $vault
$permit.message.authVersion = 0
$permit.message.policyVersion = 0

# Rebuild Alice's exact call independently from the permit signature.
$transfer = cast calldata 'transferOut(address,address,uint256)' $alice $bob 40000000
if ($LASTEXITCODE -ne 0) { throw 'Cannot encode the transfer' }
$permit.message.calldataHash = cast keccak $transfer
if ($LASTEXITCODE -ne 0 -or $permit.message.calldataHash -ne '0xc6e483eb860283158ff6e347b8f3efc03a5ba6d35acbc7726923977cbedaa9bc') { throw 'Calldata mismatch' }
Write-Output $transfer
Write-Output $permit.message.calldataHash

# Use the public signatures transported into executeWithPermit, in r || s || v order.
$aliceSig = '0xfe4ae90e0b213c3fb37d366e538da1fd1bf137c9c423a15223948fd22c79fff948c9282a8fc58270ec1090fa1d568a084e1cc5108da60dece73f869416fa85001b'
$plannerSig = '0x49fb4772d339cedfa97ecc6d5a4f3cb0ab35bd90756491f5b6edf3145eb79a58729ae8c1639437f3fa3fed96e4bb9a12eea3cda725d6defeb0b3263526661d2a1b'
$permitSig = '0x1866e95e91b10fc2ad7a7dfa3752be06b6e713c59efa89a9a3cc0b5cd4fdba1319c619052f16b01218f27ece3a81b6afa1a577a0631d9fb3fde537d92939dd2e1b'
cast wallet verify --data --address $alice ($hop0 | ConvertTo-Json -Depth 10 -Compress) $aliceSig
if ($LASTEXITCODE -ne 0) { throw 'Alice verification failed' }
cast wallet verify --data --address $planner ($hop1 | ConvertTo-Json -Depth 10 -Compress) $plannerSig
if ($LASTEXITCODE -ne 0) { throw 'Planner verification failed' }
cast wallet verify --data --address $signer ($permit | ConvertTo-Json -Depth 10 -Compress) $permitSig
if ($LASTEXITCODE -ne 0) { throw 'Permit verification failed' }
