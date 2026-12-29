#!/usr/bin/env bash
# Source from Bash to use the project-local Foundry and solc binaries.
_agentpermit_bin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.local/bin" && pwd)" || return 1
for _agentpermit_tool in forge cast anvil solc; do
    test -x "$_agentpermit_bin/$_agentpermit_tool" || { echo 'Run python tools/bootstrap.py first.' >&2; return 1; }
done
export PATH="$_agentpermit_bin:$PATH"
export FOUNDRY_SOLC="$_agentpermit_bin/solc"
export FOUNDRY_OFFLINE=true
unset _agentpermit_bin _agentpermit_tool
