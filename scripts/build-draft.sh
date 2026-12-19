#!/usr/bin/env bash
# build-draft.sh — DRAFT one-command build framework for UniXNU-gts7xlwifi.
#
# Status: framework only (FIX-ROUND1.md). It never flashes a device and never
# uploads anything. Default mode is `check`, which only reports what is
# missing. `build`/`payload` run the documented UniXNU commands and will fail
# until every input in the checklist exists locally.
#
# Required layout (siblings, as README "Build" describes):
#   $UNIXNU_DIR   UniXNU checkout, upstream main tested at 62be7bc,
#                 unixnu.local.toml pointing `device` at this repository
#   $DEVICE_DIR   this repository (default: parent of scripts/)
#   $UNIXNU_UEFI  UEFI firmware tree (Renegade edk2 platform, board.toml
#                 [firmware]); NOT in this repository
#
# Inputs that can never come from this repository (see proprietary-files.txt
# and board.toml): tablet firmware in .cache/firmware/, package/
# GpuFirmwareA650.c (generated), .cache/firmware/root-policies/, the GPU
# userspace addon, an owner trust cache, and UNIXNU_UNIQUE_CHIP_ID.
set -euo pipefail

DEVICE_DIR="${DEVICE_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
UNIXNU_DIR="${UNIXNU_DIR:-$DEVICE_DIR/../UniXNU}"
UNIXNU_UEFI="${UNIXNU_UEFI:-}"
TRUST_CACHE="${TRUST_CACHE:-}"
DRY_RUN="${DRY_RUN:-0}"
MODE="${1:-check}"

say()  { printf '%s\n' "$*"; }
warn() { printf 'MISSING: %s\n' "$*" >&2; }
run()  { say "+ $*"; [ "$DRY_RUN" = 1 ] || "$@"; }

check_inputs() {
  local missing=0
  [ -x "$UNIXNU_DIR/unixnu" ] || { warn "UniXNU checkout with ./unixnu at UNIXNU_DIR=$UNIXNU_DIR"; missing=1; }
  [ -f "$UNIXNU_DIR/unixnu.local.toml" ] || { warn "$UNIXNU_DIR/unixnu.local.toml (device must point at $DEVICE_DIR)"; missing=1; }
  [ -n "$UNIXNU_UEFI" ] && [ -d "$UNIXNU_UEFI" ] || { warn "UNIXNU_UEFI=<uefi tree> (board.toml [firmware] dsc/fd; tree is not in this repo)"; missing=1; }
  [ -n "${UNIXNU_UNIQUE_CHIP_ID:-}" ] || { warn "UNIXNU_UNIQUE_CHIP_ID (board.toml [payload.adt] unique_chip_id = required)"; missing=1; }
  [ -n "$TRUST_CACHE" ] && [ -f "$TRUST_CACHE" ] || { warn "TRUST_CACHE=<owner trust cache> (without it the menu reports Compromised Data)"; missing=1; }
  [ -f "$DEVICE_DIR/package/GpuFirmwareA650.c" ] || { warn "package/GpuFirmwareA650.c — pull GPU firmware per proprietary-files.txt, run scripts/gen-gpu-firmware-a650.py"; missing=1; }
  [ -d "$DEVICE_DIR/.cache/firmware/root-policies" ] || { warn ".cache/firmware/root-policies/ (board.toml kernel archive build-root-policy-archive.py)"; missing=1; }
  [ -f "$DEVICE_DIR/.cache/firmware/gpu/gpu.addon" ] || warn ".cache/firmware/gpu/gpu.addon (GPU userspace addon; build-adreno650.py embeds it only if present — UI needs it)"
  # proprietary-files.txt: verify every listed firmware blob that exists, list the rest.
  while IFS='|' read -r rel _src sha _consumer; do
    rel="$(echo "$rel" | xargs)"; sha="$(echo "$sha" | xargs)"
    case "$rel" in ''|'#'*) continue;; esac
    if [ -f "$DEVICE_DIR/$rel" ]; then
      echo "$sha  $DEVICE_DIR/$rel" | sha256sum -c --quiet - || { warn "hash mismatch: $rel"; missing=1; }
    else
      warn "firmware not pulled from tablet: $rel"
    fi
  done < "$DEVICE_DIR/proprietary-files.txt"
  # Kernel command line must stay <= 1023 bytes (README step 4); board.toml and
  # docs/menu/unixnu.toml currently disagree — surface that instead of hiding it.
  python3 - "$DEVICE_DIR" <<'PY' || missing=1
import re, sys
dev = sys.argv[1]
menu = re.findall(r'args = "([^"]+)"', open(f"{dev}/docs/menu/unixnu.toml").read())
for i, m in enumerate(menu):
    print(f"menu entry {i}: {len(m)} bytes" + ("  OVER 1023" if len(m) > 1023 else ""))
board = open(f"{dev}/board.toml").read()
seg = board[board.index("kernel_args"):board.index("text_fixups")]
args = re.findall(r'"([a-z0-9][^"]*=[^"]*)"', seg)
joined = " ".join(args)
print(f"board.toml kernel_args: {len(joined)} bytes" + ("  OVER 1023" if len(joined) > 1023 else ""))
only_menu = set(menu[0].split()) - set(args)
only_board = set(args) - set(menu[0].split())
if only_menu or only_board:
    print(f"DIVERGENCE menu-only={sorted(only_menu)} board-only={sorted(only_board)}")
PY
  return $missing
}

apply_host_patches() {
  # README step 1. Idempotent-ish: skip a series whose patches already apply
  # in reverse. NOTE: `unixnu build kernel` resets submodules to the
  # superproject pin, so AdrenoMetal/GopFramebuffer results must be committed
  # and pinned in $UNIXNU_DIR after applying — this script does not commit.
  local series target
  for pair in \
    "unixnu-main:$UNIXNU_DIR" \
    "adreno-metal-main:$UNIXNU_DIR/drivers/AdrenoMetal" \
    "gop-framebuffer-main:$UNIXNU_DIR/drivers/GopFramebuffer"; do
    series="${pair%%:*}"; target="${pair#*:}"
    [ -d "$target/.git" ] || [ -f "$target/.git" ] || { warn "patch target not a git checkout: $target"; return 1; }
    for p in "$DEVICE_DIR"/docs/host-patches/"$series"/*.patch; do
      if git -C "$target" apply --reverse --check "$p" 2>/dev/null; then
        say "already applied: $series/$(basename "$p")"
      else
        run git -C "$target" am "$p"
      fi
    done
  done
  say "TODO(manual): commit + pin drivers/AdrenoMetal and drivers/GopFramebuffer in $UNIXNU_DIR"
}

case "$MODE" in
  check)
    check_inputs && say "all inputs present" || say "inputs incomplete (see MISSING lines) — nothing built"
    ;;
  patches)
    apply_host_patches
    ;;
  build)
    check_inputs
    apply_host_patches
    run python3 "$DEVICE_DIR/scripts/gen-gpu-firmware-a650.py"
    (cd "$UNIXNU_DIR" && run ./unixnu defconfig gts7xlwifi_defconfig)
    (cd "$UNIXNU_DIR" && UNIXNU_UEFI="$UNIXNU_UEFI" run ./unixnu build kernel)
    ;;
  payload)
    check_inputs
    (cd "$UNIXNU_DIR" && run ./unixnu build payload --trust-cache "$TRUST_CACHE")
    say "TODO(manual): copy EFI/UniXNU/Payloads/kernel.macho{,.adt} from payload.img (mtools)"
    say "             to the ESP Payloads/gts7xlwifi/, docs/menu/unixnu.toml as EFI/UniXNU/unixnu.toml"
    say "             (reconcile menu args with board.toml first — see check output)."
    ;;
  *)
    say "usage: $0 [check|patches|build|payload]   (env: UNIXNU_DIR UNIXNU_UEFI TRUST_CACHE UNIXNU_UNIQUE_CHIP_ID DRY_RUN=1)"
    exit 2
    ;;
esac
