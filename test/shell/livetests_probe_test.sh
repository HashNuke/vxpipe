#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
git init -q -b fixture
mkdir -p bin scripts/diagnostics/call_probe/.venv/bin
cp "$root/bin/livetests" bin/
cp -r "$root/bin/lib" bin/
cat >scripts/diagnostics/call_probe/.venv/bin/python <<'WORKER'
#!/bin/bash
set -eu
[[ "$*" == "-I -m call_probe.worker" ]]
[[ "$ELEVENLABS_API_KEY" == mock ]]
[[ ! -v VXPIPE_QA_API_KEY && ! -v OPENAI_API_KEY && ! -v OTHER ]]
WORKER
chmod +x scripts/diagnostics/call_probe/.venv/bin/python
printf '%s\n' ELEVENLABS_API_KEY=mock OPENAI_API_KEY=other OTHER=unused >fixture
export VXPIPE_LIVE_PROVIDERS_ENV_FILE="$scratch/fixture" VXPIPE_LIVETESTS_STATE_DIR="$scratch/state" VXPIPE_QA_API_KEY=dummy
bin/livetests probe-speech
if bin/livetests probe-speech unexpected 2>/dev/null; then exit 1; fi
