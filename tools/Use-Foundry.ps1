# Dot-source from PowerShell to use the local, pinned toolchain in this session.
$foundryBin = Join-Path (Split-Path -Parent $PSScriptRoot) '.local/bin'
foreach ($executable in 'forge.exe','cast.exe','anvil.exe','solc.exe') {
    if (-not (Test-Path -LiteralPath (Join-Path $foundryBin $executable) -PathType Leaf)) {
        throw 'Run python tools/bootstrap.py first.'
    }
}
if (($env:Path -split ';') -notcontains $foundryBin) {
    $env:Path = "$foundryBin;$env:Path"
}
$env:FOUNDRY_SOLC = Join-Path $foundryBin 'solc.exe'
$env:FOUNDRY_OFFLINE = 'true'
