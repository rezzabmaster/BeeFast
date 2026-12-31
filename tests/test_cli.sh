#!/usr/bin/env bash
# Offline tests for the BeeFast installer and beefast CLI.
# No GPU, CUDA toolkit, engine build, or network download is required.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$ROOT/scripts/beefast"
INSTALL="$ROOT/install.sh"
PASS=0
FAIL=0

PY=""
for cand in python3 python; do
  cand_path="$(command -v "$cand" 2>/dev/null || true)"
  if [ -n "$cand_path" ] && "$cand_path" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then
    PY="$cand_path"
    break
  fi
done
if [ -z "$PY" ]; then
  echo "test_cli.sh: python3/python (>= 3.8) not found" >&2
  exit 1
fi

if command -v cygpath >/dev/null 2>&1; then
  winpath() { cygpath -m "$1"; }
else
  winpath() { printf '%s\n' "$1"; }
fi

ok() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; }
check_contains() {
  local label="$1" file="$2" needle="$3"
  if grep -Fq -- "$needle" "$file"; then
    ok "$label"
  else
    bad "$label (missing: $needle)"
  fi
}
check_not_contains() {
  local label="$1" file="$2" needle="$3"
  if grep -Fq -- "$needle" "$file"; then
    bad "$label (unexpected: $needle)"
  else
    ok "$label"
  fi
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/beefast-cli-test-XXXXXX" 2>/dev/null || mktemp -d)"
TMPW="$(winpath "$TMP")"
ROOTW="$(winpath "$ROOT")"
trap 'rm -rf "$TMP" 2>/dev/null || true' EXIT

# ---------------------------------------------------------------------------
# 1. Static checks: ASCII / LF and syntax
# ---------------------------------------------------------------------------
if "$PY" - "$ROOT" <<'PYEOF'
import sys
from pathlib import Path
root = Path(sys.argv[1])
files = [root / "install.sh", root / "scripts" / "beefast", root / "tests" / "test_cli.sh"]
bad = []
for p in files:
    b = p.read_bytes()
    if any(x > 127 for x in b):
        bad.append("%s: non-ASCII" % p.name)
    if b"\r" in b:
        bad.append("%s: CR/CRLF" % p.name)
    if b.startswith(b"\xef\xbb\xbf"):
        bad.append("%s: BOM" % p.name)
if bad:
    print("; ".join(bad))
    sys.exit(1)
PYEOF
then ok "authored CLI files are ASCII/LF without BOM"; else bad "authored CLI files are ASCII/LF without BOM"; fi

if "$PY" - "$CLI" <<'PYEOF'
import sys
p = sys.argv[1]
src = open(p, "r", encoding="ascii").read()
compile(src, p, "exec")
PYEOF
then ok "scripts/beefast compiles"; else bad "scripts/beefast compiles"; fi

if bash -n "$INSTALL" && bash -n "$ROOT/tests/test_cli.sh"; then
  ok "bash -n install.sh and tests/test_cli.sh"
else
  bad "bash -n install.sh and tests/test_cli.sh"
fi

# ---------------------------------------------------------------------------
# 2. Help / usage
# ---------------------------------------------------------------------------
OUT="$TMP/out.txt"
set +e
bash "$INSTALL" --help >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "install.sh --help exits 0"; else bad "install.sh --help exits 0 (rc=$RC)"; fi
for flag in --prefix --system --no-keeper --skip-build --model-dir --drafter-dir --port --ctx --jobs --yes --help; do
  check_contains "install.sh --help mentions $flag" "$OUT" "$flag"
done
set +e
bash "$INSTALL" --definitely-not-a-flag >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -ne 0 ]; then ok "install.sh rejects unknown flags"; else bad "install.sh rejects unknown flags"; fi

set +e
"$PY" "$CLI" --help >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "beefast --help exits 0"; else bad "beefast --help exits 0 (rc=$RC)"; fi
for cmd in doctor status serve bench keeper fetch config stop logs edit-config; do
  check_contains "beefast --help mentions $cmd" "$OUT" "$cmd"
done
set +e
"$PY" "$CLI" --version >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "beefast --version exits 0"; else bad "beefast --version exits 0"; fi
check_contains "beefast --version prints version" "$OUT" "beefast CLI"

for sub in "doctor" "status" "serve" "bench" "keeper" "keeper start" "keeper stop" "keeper status" "fetch" "config" "stop" "logs" "edit-config"; do
  # shellcheck disable=SC2086
  set +e
  "$PY" "$CLI" $sub --help >"$OUT" 2>&1
  RC=$?
  set -e
  if [ "$RC" -eq 0 ]; then ok "beefast $sub --help exits 0"; else bad "beefast $sub --help exits 0 (rc=$RC)"; fi
done
set +e
"$PY" "$CLI" no-such-command >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -ne 0 ]; then ok "beefast rejects unknown commands"; else bad "beefast rejects unknown commands"; fi

# ---------------------------------------------------------------------------
# 3. Fake model/drafter/bin setup and config
# ---------------------------------------------------------------------------
FAKE="$TMP/fake"
MODEL_DIR="$FAKE/models"
SUB="Swift-Qwen4-35B-A3B-VTQ-4.0bpw-upstream-vtq11"
DRAFTER_DIR="$MODEL_DIR/dflash2_qwen4"
BIN_DIR="$FAKE/bin"
CFG="$FAKE/config"
STATE="$FAKE/state"
mkdir -p "$MODEL_DIR/$SUB" "$DRAFTER_DIR" "$BIN_DIR"
printf 'fake' >"$MODEL_DIR/$SUB/Swift-Qwen4-35B-A3B-VTQ-4.0bpw-00001-of-00002.gguf"
printf 'fake' >"$MODEL_DIR/$SUB/Swift-Qwen4-35B-A3B-VTQ-4.0bpw-00002-of-00002.gguf"
printf '{}\n' >"$DRAFTER_DIR/config.json"
printf 'fake' >"$DRAFTER_DIR/model.safetensors"
cp "$ROOT/assets/qwen4_ko_vocab64k_ids.txt" "$DRAFTER_DIR/qwen4_ko_vocab64k_ids.txt"
printf '#!/bin/sh\necho "VoltaXceed fake"\n' >"$BIN_DIR/vx"
printf '#!/bin/sh\necho "fake prefill"\n' >"$BIN_DIR/vx-prefill"
chmod +x "$BIN_DIR/vx" "$BIN_DIR/vx-prefill" 2>/dev/null || true

FAKE_MODEL_DIR="$(winpath "$MODEL_DIR")"
FAKE_DRAFTER_DIR="$(winpath "$DRAFTER_DIR")"
FAKE_BIN="$(winpath "$BIN_DIR/vx")"
FAKE_KEEPER="$(winpath "$BIN_DIR/ple-keeper")"
FAKE_CFG="$(winpath "$CFG")"
FAKE_STATE="$(winpath "$STATE")"

cli_fake() {
  env -u BEEFAST_NO_GPU -u BEEFAST_MOCK -u BEEFAST_DRY_RUN \
    BEEFAST_CONFIG="$FAKE_CFG" \
    BEEFAST_REPO="$ROOTW" \
    BEEFAST_BIN="$FAKE_BIN" \
    BEEFAST_KEEPER_BIN="$FAKE_KEEPER" \
    BEEFAST_ASSETS_DIR="$ROOTW/assets" \
    BEEFAST_STATE_DIR="$FAKE_STATE" \
    "$PY" "$CLI" "$@"
}

set +e
cli_fake config --write --model-dir "$FAKE_MODEL_DIR" --drafter-dir "$FAKE_DRAFTER_DIR" --port 8097 --ctx 8192 >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ] && [ -f "$CFG" ]; then ok "beefast config --write creates config"; else bad "beefast config --write creates config (rc=$RC)"; cat "$OUT" >&2; fi
check_contains "config stores port 8097" "$CFG" "BEEFAST_PORT=8097"
check_contains "config stores shard 1 path" "$CFG" "00001-of-00002.gguf"
check_contains "config stores shard 2 path" "$CFG" "BEEFAST_MODEL_SHARD2="
check_contains "config stores drafter dir" "$CFG" "BEEFAST_DRAFTER_DIR="

set +e
cli_fake config --show-paths >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "beefast config --show-paths exits 0"; else bad "beefast config --show-paths exits 0"; fi
check_contains "show-paths prints model shard" "$OUT" "00001-of-00002.gguf"
check_contains "show-paths prints shard2" "$OUT" "BEEFAST_MODEL_SHARD2="
check_contains "show-paths prints config path" "$OUT" "config="

# config validation errors
set +e
cli_fake config --port 70000 >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -ne 0 ]; then ok "beefast config rejects invalid port"; else bad "beefast config rejects invalid port"; fi
set +e
cli_fake config --model-dir "$FAKE/no-such-dir" >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -ne 0 ]; then ok "beefast config rejects missing model dir"; else bad "beefast config rejects missing model dir"; fi

# ---------------------------------------------------------------------------
# 4. doctor with fake paths (no GPU); model sizes are fake so WARN is expected
# ---------------------------------------------------------------------------
set +e
cli_fake doctor --no-gpu >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ] || [ "$RC" -eq 1 ]; then ok "beefast doctor --no-gpu exits 0/1 (rc=$RC)"; else bad "beefast doctor --no-gpu exits 0/1 (rc=$RC)"; fi
check_not_contains "doctor has no traceback" "$OUT" "Traceback"
check_contains "doctor prints header" "$OUT" "BeeFast doctor"
check_contains "doctor skips GPU" "$OUT" "[SKIP] gpu"
check_contains "doctor passes assets" "$OUT" "[PASS] assets"
check_contains "doctor passes drafter" "$OUT" "[PASS] drafter"
check_contains "doctor finds model" "$OUT" "00001-of-00002.gguf"
check_contains "doctor summary line" "$OUT" "Summary:"
cli_fake doctor --no-gpu --json >"$OUT" 2>&1 || true
if "$PY" - "$OUT" <<'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
assert "checks" in data and "summary" in data
PYEOF
then ok "beefast doctor --json emits valid JSON"; else bad "beefast doctor --json emits valid JSON"; fi
set +e
cli_fake status --no-gpu >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ] || [ "$RC" -eq 1 ]; then ok "beefast status alias --no-gpu exits 0/1"; else bad "beefast status alias --no-gpu exits 0/1"; fi
check_contains "status alias prints doctor report" "$OUT" "BeeFast doctor"

# QA safe env: no-GPU, mock, dry-run, temp HOME -> no traceback, no writes
SAFE_HOME="$FAKE/safe-home"
mkdir -p "$SAFE_HOME"
SAFE_HOME_W="$(winpath "$SAFE_HOME")"
set +e
env -u BEEFAST_CONFIG \
  CUDA_VISIBLE_DEVICES="" NVIDIA_VISIBLE_DEVICES="" \
  BEEFAST_NO_GPU=1 BEEFAST_MOCK=1 BEEFAST_DRY_RUN=1 BEEFAST_SAFE=1 \
  HOME="$SAFE_HOME_W" XDG_CONFIG_HOME="$SAFE_HOME_W/.config" \
  XDG_STATE_HOME="$SAFE_HOME_W/.local/state" \
  "$PY" "$CLI" doctor >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ] || [ "$RC" -eq 1 ] || [ "$RC" -eq 2 ]; then ok "safe-env doctor exits cleanly (rc=$RC)"; else bad "safe-env doctor exits cleanly (rc=$RC)"; fi
check_not_contains "safe-env doctor has no traceback" "$OUT" "Traceback"
check_contains "safe-env doctor prints diagnostics" "$OUT" "BeeFast doctor"
if [ ! -e "$SAFE_HOME/.config/beefast" ] && [ ! -e "$SAFE_HOME/.local/state/beefast" ]; then
  ok "safe-env doctor does not write config/state files"
else
  bad "safe-env doctor does not write config/state files"
fi

# ---------------------------------------------------------------------------
# 5. Dry-run command construction (serve / bench)
# ---------------------------------------------------------------------------
set +e
cli_fake serve --dry-run >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "serve --dry-run exits 0"; else bad "serve --dry-run exits 0 (rc=$RC)"; cat "$OUT" >&2; fi
check_contains "serve dry-run sets VX_CPU_ISA=scalar" "$OUT" "VX_CPU_ISA=scalar"
check_contains "serve dry-run sets VX_AUTO_VRAM_PLAN=0" "$OUT" "VX_AUTO_VRAM_PLAN=0"
check_contains "serve dry-run sets VX_TP_HOST_FP16=0" "$OUT" "VX_TP_HOST_FP16=0"
check_contains "serve dry-run sets VX_VTQ_QP=1" "$OUT" "VX_VTQ_QP=1"
check_contains "serve dry-run sets VX_VOLTA_VTQ_DIRECT=1" "$OUT" "VX_VOLTA_VTQ_DIRECT=1"
check_contains "serve dry-run sets VX_GDN_FUSE_NORM=1" "$OUT" "VX_GDN_FUSE_NORM=1"
check_contains "serve dry-run sets VX_QSA_ALL_FUSE=1" "$OUT" "VX_QSA_ALL_FUSE=1"
check_contains "serve dry-run sets VX_DECODE_PHASES=1" "$OUT" "VX_DECODE_PHASES=1"
check_contains "serve dry-run sets VX_DFLASH2_BLOCK=16" "$OUT" "VX_DFLASH2_BLOCK=16"
check_contains "serve dry-run sets VX_DFLASH2_MODEL" "$OUT" "VX_DFLASH2_MODEL="
check_contains "serve dry-run sets VX_DFLASH2_VOCAB" "$OUT" "VX_DFLASH2_VOCAB="
check_contains "serve dry-run uses tp_ep" "$OUT" "--parallel tp_ep"
check_contains "serve dry-run uses stages 0,1" "$OUT" "--stages 0,1"
check_contains "serve dry-run uses slots 1" "$OUT" "--slots 1"
check_contains "serve dry-run uses config BEEFAST_CTX 8192 (not bench ctx 4096)" "$OUT" "--ctx 8192"
check_contains "serve dry-run uses port 8097" "$OUT" "--port 8097"
check_contains "serve dry-run uses host 127.0.0.1" "$OUT" "--host 127.0.0.1"
check_contains "serve dry-run uses no-relax" "$OUT" "--no-relax"
check_contains "serve dry-run picks auto link" "$OUT" "--stage-link auto"
check_not_contains "serve dry-run drops skip flag" "$OUT" "VX_TP_P2P_SKIP_PRECHECK"
set +e
VX_TP_P2P_SKIP_PRECHECK=1 cli_fake serve --dry-run > "$OUT" 2>&1
set -e
check_not_contains "serve dry-run keeps a value the user set" "$OUT" "unset VX_TP_P2P_SKIP_PRECHECK"

set +e
cli_fake serve --dry-run --no-drafter --ctx 8192 --port 9001 --host 0.0.0.0 --extra-args "--no-think --api-key dummy" >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "serve --dry-run with overrides exits 0"; else bad "serve --dry-run with overrides exits 0 (rc=$RC)"; fi
check_contains "serve override ctx 8192" "$OUT" "--ctx 8192"
check_contains "serve override port 9001" "$OUT" "--port 9001"
check_contains "serve override host" "$OUT" "--host 0.0.0.0"
check_contains "serve extra args appended" "$OUT" "--no-think"
check_not_contains "serve --no-drafter unsets VX_DFLASH2_MODEL" "$OUT" "VX_DFLASH2_MODEL="

set +e
cli_fake bench decode --dry-run >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "bench decode --dry-run exits 0"; else bad "bench decode --dry-run exits 0 (rc=$RC)"; cat "$OUT" >&2; fi
check_contains "decode dry-run uses code prompt" "$OUT" "code_c1.json"
check_contains "decode dry-run uses reps 4" "$OUT" "--reps 4"
check_contains "decode dry-run uses max-tokens 256" "$OUT" "--max-tokens 256"
check_contains "decode dry-run uses rows 16" "$OUT" "--rows 16"
check_contains "decode dry-run uses stage-link host" "$OUT" "--stage-link host"
check_contains "decode dry-run uses no-relax" "$OUT" "--no-relax"
check_contains "decode dry-run uses ple-map" "$OUT" "--ple-map"
check_contains "decode dry-run sets direct decode" "$OUT" "VX_VOLTA_VTQ_DIRECT=1"

set +e
cli_fake bench decode --dry-run --reps 2 --max-tokens 64 --out "$FAKE/out/decode.json" >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "bench decode --dry-run with options exits 0"; else bad "bench decode --dry-run with options exits 0"; fi
check_contains "decode override reps 2" "$OUT" "--reps 2"
check_contains "decode override max-tokens 64" "$OUT" "--max-tokens 64"

set +e
cli_fake bench prefill --dry-run >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "bench prefill --dry-run exits 0"; else bad "bench prefill --dry-run exits 0 (rc=$RC)"; cat "$OUT" >&2; fi
check_contains "prefill dry-run uses vx-prefill" "$OUT" "vx-prefill"
check_contains "prefill dry-run uses opt-in pf_hi" "$OUT" "--opt-in pf_hi"
check_contains "prefill dry-run uses stage-link p2p" "$OUT" "--stage-link p2p"
check_contains "prefill dry-run uses ctx_4k.tok" "$OUT" "ctx_4k.tok"
check_contains "prefill dry-run uses bench 4" "$OUT" "--bench 4"
check_contains "prefill dry-run uses max-context 4097" "$OUT" "--max-context 4097"
check_contains "prefill dry-run sets VX_PF_MOE_ZEROSYNC=0" "$OUT" "VX_PF_MOE_ZEROSYNC=0"
check_contains "prefill dry-run sets VX_PF_FA2_DENSE=1" "$OUT" "VX_PF_FA2_DENSE=1"
check_contains "prefill dry-run sets VX_PF_FA2_SPARSE=1" "$OUT" "VX_PF_FA2_SPARSE=1"
check_contains "prefill dry-run sets VX_TP_P2P_SKIP_PRECHECK=1" "$OUT" "VX_TP_P2P_SKIP_PRECHECK=1"
check_contains "prefill dry-run sets VX_TP_HOST_CPU_REDUCE=0" "$OUT" "VX_TP_HOST_CPU_REDUCE=0"
check_contains "prefill dry-run sets VX_PF_TIMES=1" "$OUT" "VX_PF_TIMES=1"
check_contains "prefill dry-run sets VX_CPU_ISA=scalar" "$OUT" "VX_CPU_ISA=scalar"
check_contains "prefill dry-run enables dense-all by default" "$OUT" "VX_PF_DENSE_ALL=1"

set +e
cli_fake bench prefill --dry-run --dense-all --reps 3 >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "bench prefill --dry-run --dense-all exits 0"; else bad "bench prefill --dry-run --dense-all exits 0"; fi
check_contains "prefill --dense-all adds VX_PF_DENSE_ALL=1" "$OUT" "VX_PF_DENSE_ALL=1"
check_contains "prefill --reps 3 maps to --bench 3" "$OUT" "--bench 3"

set +e
cli_fake bench all --dry-run >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "bench all --dry-run exits 0"; else bad "bench all --dry-run exits 0 (rc=$RC)"; fi
check_contains "bench all includes decode" "$OUT" "BeeFast decode benchmark"
check_contains "bench all includes prefill" "$OUT" "BeeFast prefill benchmark"

# ---------------------------------------------------------------------------
# 6. Keeper status / logs / stop / fetch offline
# ---------------------------------------------------------------------------
set +e
cli_fake keeper status >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "keeper status exits 0"; else bad "keeper status exits 0 (rc=$RC)"; fi
check_contains "keeper status reports not running" "$OUT" "PLE keeper: not running"
set +e
cli_fake keeper status --json >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ] && "$PY" - "$OUT" <<'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
assert data.get("running") is False
PYEOF
then ok "keeper status --json emits valid JSON"; else bad "keeper status --json emits valid JSON"; fi

set +e
cli_fake keeper stop >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "keeper stop when not running exits 0"; else bad "keeper stop when not running exits 0"; fi
set +e
cli_fake stop >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "stop exits 0 with nothing running"; else bad "stop exits 0 with nothing running"; fi
set +e
cli_fake logs >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "logs exits 0"; else bad "logs exits 0"; fi
check_contains "logs prints state dir" "$OUT" "State dir:"

set +e
cli_fake fetch --dry-run --model-dir "$FAKE/fetch-model" --drafter-dir "$FAKE/fetch-drafter" >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -eq 0 ]; then ok "fetch --dry-run exits 0"; else bad "fetch --dry-run exits 0 (rc=$RC)"; cat "$OUT" >&2; fi
check_contains "fetch plan uses verified model repo" "$OUT" "Lithreal/Qwen4-35B-A3B-SWFT-VTQ"
check_contains "fetch plan uses upstream-vtq11 subdir" "$OUT" "Swift-Qwen4-35B-A3B-VTQ-4.0bpw-upstream-vtq11"
check_contains "fetch plan uses verified drafter repo" "$OUT" "karwin7664/Qwen4-35B-A3B-KO-DFlash2-B16"

# Offline fetch fails gracefully with manual instructions (connection refused on localhost:9)
set +e
BEEFAST_CONFIG="$FAKE_CFG" BEEFAST_BIN="$FAKE_BIN" BEEFAST_MODEL_DIR="$FAKE/fetch-model" \
  BEEFAST_HF_ENDPOINT="http://127.0.0.1:9" \
  "$PY" "$CLI" fetch --yes --model-dir "$FAKE/fetch-model" --drafter-dir "$FAKE/fetch-drafter" >"$OUT" 2>&1
RC=$?
set -e
if [ "$RC" -ne 0 ]; then ok "fetch offline returns nonzero"; else bad "fetch offline returns nonzero"; fi
check_contains "fetch offline explains network failure" "$OUT" "cannot reach Hugging Face API"
check_contains "fetch offline prints manual instructions" "$OUT" "Manual download alternative"
check_not_contains "fetch offline has no traceback" "$OUT" "Traceback"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
exit 0
