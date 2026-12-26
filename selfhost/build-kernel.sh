#!/bin/bash
# ---------------------------------------------------------------------------
# sheng (Xiaomi Pad 6S Pro 12 GB, macOS 27.3 26C5035r) kernel builder
# for a standalone Apple Silicon Mac.  No GitHub Actions / Codemagic needed.
#
#   ./selfhost/build-kernel.sh login   # AppleKeyStoreState PR #10 only
#                                      #   (= same source as boot-12gb-login-r2)
#   ./selfhost/build-kernel.sh full    # PR #10 + PR #11 (per-user keybag passcodes)
#                                      #   + UniXNU-sheng PR #295 (kern.unixnu_aks_users)
#
# Requirements on the build host:
#   - macOS 26 on arm64 with Xcode 26.6 installed (App Store version)
#   - Homebrew, network access to github.com, ~40 GB free disk
#   - about 1-2 hours (kernel + XNU source download)
#
# Output (send the whole folder back):
#   $SHENG_BUILD_DIR/dist/<variant>-<kernel sha256[:12]>/
#       kernel.macho
#       kernel.macho.crypto-hmac.json
#       build.json
#       sha256.txt
#       macos-local-user.sh            (full variant only)
# ---------------------------------------------------------------------------
set -euo pipefail

VARIANT="${1:-full}"
case "$VARIANT" in
  login|full) ;;
  *) echo "usage: $0 [login|full]" >&2; exit 2 ;;
esac

FORK="https://github.com/Liuy2000/UniXNU-sheng.git"
CORE_REPO="https://github.com/UniXNU/UniXNU.git"
CORE_REF="6a8a3639b16b2bae452034e3701b03d8d9a4b111"
UEFI_REPO="https://github.com/UniXNU/uefi-sheng.git"
UEFI_REF="f8cd5789f33614fabee0901fbb512b050efbaa58"
AKS_REPO="https://github.com/thirjp/AppleKeyStoreState.git"
PR429_SCRIPT_URL="https://raw.githubusercontent.com/thirjp/UniXNU/073c0c2ab7934d0e5e1e1236be45928bf044fa69/scripts/macos-local-user.sh"

if [ "$VARIANT" = "login" ]; then
  DEVICE_BRANCH="lab/sheng-64g-login-92c5580"
  AKS_REF="92c5580977106e923b4ba6cf4b9c48564b2f57b7"
else
  DEVICE_BRANCH="selfhost/full"
  AKS_REF="c2b320ff3aeb82dff6cde3567592401293d11e51"
fi

# The 395-byte VROOTKEY of this tablet's installation owner key
# (sha256 555a955ac97abaa5df186a0c30e3daf8de5328217dd19084ca131d5e3243c787).
OWNER_ANCHOR_B64="VlJPT1RLRVmXYSQsR3lRr6B/E97Xo08++H18mfBcm3eqFJJYW15Wx3qLNv1N1pCfPXTrJoTaBeMgIJ/gUMVkl8HPh9gmalM+4sm/c1vkk0GUHQ77lKLyykYw43doDtrR6ditPRRYLKEfwd113FcJPw2HQMSeke5LAO9BWxvgSFflYrf8SopFzWgfapN7w/mEfCzkTmT2OI2X5Du/PZUwXCsgiG4fvurGIwPmp5aSfj52jb7sobhwzC3IOQFf6r8sHFYN/Ghwsn64F2q7iBJf9rTi4HmNSBlwEEAVg+bbYbwqJVAVGjSpfLHkMx+Z+6yUrojrSJ4ogRQzkEft8C/TkUc+lu53upuwMo8hMTXdfVnXvM3M4JdJu7VWskAiF/IR3sLiYj66h08sK252Xj9Nzdo4njNYeyKupPf0juPzCy24LxW6E7VZh7s8C1DYAwR4XgU4Ln5O2vG0mG4A24hWUy2pXOx99fp46DYkwfuvlFfiGqGOJEQ99AndN4wCRj2KAHZxHR+ZfHsBAAE="

BASE="${SHENG_BUILD_DIR:-$HOME/sheng-kernel-build}"
SRC="$BASE/src"
OUT="$BASE/dist"
mkdir -p "$SRC" "$OUT"
log() { printf '\n=== %s\n' "$*"; }

log "host check"
[ "$(uname -s)" = "Darwin" ] || { echo "This script must run on macOS." >&2; exit 1; }
uname -m
if [ -d /Applications/Xcode_26.6.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode_26.6.app/Contents/Developer
fi
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
command -v brew >/dev/null || { echo "Homebrew is required: https://brew.sh" >&2; exit 1; }
command -v git >/dev/null || { echo "git is required (xcode-select --install)" >&2; exit 1; }

log "brew dependencies"
export HOMEBREW_NO_AUTO_UPDATE=1
brew list --versions dtc >/dev/null 2>&1 || brew install dtc
for pkg in llvm lld cmake ninja bison pkgconf unifdef openssl@3 zstd; do
  brew list --versions "$pkg" >/dev/null 2>&1 || brew install "$pkg"
done
export PATH="$(brew --prefix bison)/bin:$PATH"

PY="$(command -v python3 || true)"
if [ -z "$PY" ] || ! "$PY" -c 'import tomllib' >/dev/null 2>&1; then
  brew list --versions python@3.14 >/dev/null 2>&1 || brew install python@3.14
  PY="$(brew --prefix python@3.14)/bin/python3.14"
fi
"$PY" -c 'import tomllib; print("python", __import__("sys").version.split()[0])'

log "fetch sources (variant: $VARIANT)"
if [ ! -d "$SRC/device/.git" ]; then
  git clone --recurse-submodules -b "$DEVICE_BRANCH" "$FORK" "$SRC/device"
else
  git -C "$SRC/device" fetch origin "$DEVICE_BRANCH"
  git -C "$SRC/device" checkout -f FETCH_HEAD
fi
git -C "$SRC/device" rev-parse HEAD
git -C "$SRC/device" submodule update --init --recursive

if [ ! -d "$SRC/UniXNU/.git" ]; then
  git clone --recurse-submodules "$CORE_REPO" "$SRC/UniXNU"
fi
if ! git -C "$SRC/UniXNU" cat-file -e "$CORE_REF^{commit}" 2>/dev/null; then
  git -C "$SRC/UniXNU" fetch --depth 1 origin "$CORE_REF"
fi
git -C "$SRC/UniXNU" checkout -f "$CORE_REF"
git -C "$SRC/UniXNU" submodule update --init --recursive

if [ ! -d "$SRC/aks/.git" ]; then
  git clone "$AKS_REPO" "$SRC/aks"
fi
if ! git -C "$SRC/aks" cat-file -e "$AKS_REF^{commit}" 2>/dev/null; then
  git -C "$SRC/aks" fetch origin "$AKS_REF"
fi
git -C "$SRC/aks" checkout -f "$AKS_REF"

if [ ! -d "$SRC/uefi-sheng/.git" ]; then
  git clone "$UEFI_REPO" "$SRC/uefi-sheng"
fi
if ! git -C "$SRC/uefi-sheng" cat-file -e "$UEFI_REF^{commit}" 2>/dev/null; then
  git -C "$SRC/uefi-sheng" fetch origin "$UEFI_REF"
fi
git -C "$SRC/uefi-sheng" checkout -f "$UEFI_REF"

test "$(git -C "$SRC/aks" rev-parse HEAD)" = "$AKS_REF"
test "$(git -C "$SRC/UniXNU" rev-parse HEAD)" = "$CORE_REF"
test "$(git -C "$SRC/uefi-sheng" rev-parse HEAD)" = "$UEFI_REF"

log "check board config and restrict UFS root lookup to unixnu"
(
  cd "$SRC/device"
  test "$(git -C drivers/ShengUfs rev-parse HEAD)" = "d9cdb02ce0f9a601224612cbbc791dc71c101801"
  if ! grep -q 'unixnu 64 GiB range mismatch' drivers/ShengUfs/RootLayout.h; then
    "$PY" - "$SRC/device/drivers/ShengUfs/RootLayout.h" <<'PY'
import sys
from pathlib import Path
header = Path(sys.argv[1])
source = header.read_text(encoding='utf-8')
def change(old, new):
    global source
    assert source.count(old) == 1, old
    source = source.replace(old, new)
for label in ['wanted[] = "userdata"', 'partition named "userdata"', 'duplicate userdata partition',
              'no userdata partition', 'userdata first block read']:
    change(label, label.replace('userdata', 'unixnu'))
marker = '  gRootDiagnostic.first = layout->userdataFirst;'
change(marker, '''  if (layout->userdataFirst != 47229696ULL || layout->userdataLast != 64006911ULL) {
      *why = "unixnu 64 GiB range mismatch";
      return false;
    }
''' + marker)
header.write_bytes(source.encode('utf-8'))
print('RootLayout.h patched')
PY
  else
    echo "RootLayout.h already patched"
  fi
  git -C drivers/ShengUfs diff --check
  "$PY" - <<'PY'
from pathlib import Path
import tomllib
board = tomllib.loads(Path('board.toml').read_text(encoding='utf-8'))
cfg = board['userdata']
assert (cfg['first_lba'], cfg['last_lba'], cfg['lba_bytes']) == (47229696, 64006911, 4096)
mac = board['os_overrides']['macos-27.3-26C5035r']['payload']
assert mac['runtime']['data_gib'] == 45
args = mac['kernel_args']
assert 'aks-keybag=1' in args and 'data-persist=2' in args
assert not any(arg.startswith(('data-reset', 'passcode-reset')) for arg in args)
print('board.toml ok:', ' '.join(args))
PY
  "$PY" scripts/extract-files.py --device .
  "$PY" drivers/Ath12kWifi/tools/fetch-sources.py
)

log "build the 16K kernel (this is the long part)"
WORK="out/sheng/macos-27.3-26C5035r/sheng_macos"
(
  cd "$SRC/UniXNU"
  OPTIONS=(-D "$SRC/device" --os macos-27 --local-module "driver:AppleKeyStoreState=$SRC/aks")
  ./unixnu defconfig sheng_macos_defconfig "${OPTIONS[@]}"
  WORK="$WORK" "$PY" - <<'PY'
import os, re
from pathlib import Path
path = Path(os.environ['WORK']) / '.config'
cfg, n = re.subn(r'^CONFIG_XNU_OWNER_DATA_VOLUME_UUID=.*$',
                 'CONFIG_XNU_OWNER_DATA_VOLUME_UUID="2D20DB5D-88DB-48B4-9DD9-7E1D6BF65195"',
                 path.read_text(encoding='utf-8'), flags=re.M)
assert n == 1 and 'CONFIG_XNU_ARM64_16K_PAGES=y' in cfg
path.write_bytes(cfg.encode('utf-8'))
PY
  ./unixnu fetch "${OPTIONS[@]}"
  ./unixnu build kernel "${OPTIONS[@]}"
  test "$(git -C "$WORK/tree/drivers/AppleKeyStoreState" rev-parse HEAD)" = "$AKS_REF"
  grep -Fq 'unixnu 64 GiB range mismatch' "$WORK/tree/drivers/ShengUfs/RootLayout.h"
)

log "validate, seal and re-anchor the kernel (variant: $VARIANT)"
CAND="$BASE/out/candidate-$VARIANT"
rm -rf "$CAND"
mkdir -p "$CAND"
(
  cd "$SRC/UniXNU"
  CAND="$CAND" WORK="$WORK" VARIANT="$VARIANT" UEFI_DIR="$SRC/uefi-sheng" DEVICE_DIR="$SRC/device" \
  AKS_REF="$AKS_REF" CORE_REF="$CORE_REF" UEFI_REF="$UEFI_REF" PY_BIN="$PY" \
  OWNER_ANCHOR_B64="$OWNER_ANCHOR_B64" "$PY" - <<'PY'
import base64, hashlib, hmac, json, os, subprocess, tomllib
from pathlib import Path

work = Path(os.environ['WORK'])
dest = Path(os.environ['CAND'])
variant = os.environ['VARIANT']
k = (work / 'kernel/kernel.macho').read_bytes()
meta = json.loads((work / 'kernel/kernel.json').read_text(encoding='utf-8'))
digest = hashlib.sha256(k).hexdigest()
assert meta['candidate_sha256'] == digest, 'kernel.macho differs from kernel.json'
need = [b'no unixnu partition', b'unixnu 64 GiB range mismatch', b'duplicate unixnu partition',
        b'unixnu_aks_diag', b'aks-keybag']
if variant == 'full':
    need.append(b'unixnu_aks_users')
for s in need:
    assert s in k, s
for s in [b'no userdata partition', b'duplicate userdata partition']:
    assert s not in k, s
if variant == 'login':
    assert b'unixnu_aks_users' not in k
(dest / 'kernel.macho').write_bytes(k)

board = tomllib.loads((Path(os.environ['DEVICE_DIR']) / 'board.toml').read_text(encoding='utf-8'))
args = board['os_overrides']['macos-27.3-26C5035r']['payload']['kernel_args']
assert 'aks-keybag=1' in args and 'data-persist=2' in args

tree = work / 'tree'
kernel = (dest / 'kernel.macho').resolve()
env = dict(os.environ, UNIXNU_UEFI=os.environ['UEFI_DIR'], UNIXNU_XNU_ARCH='arm64e')
subprocess.run([os.environ['PY_BIN'], 'scripts/patch-xnu-entry-probe.py', str(kernel), '--panic-screen', '--no-reset'],
               cwd=str(tree), env=env, check=True)
subprocess.run([os.environ['PY_BIN'], 'scripts/seal-source-crypto-kernel.py', str(kernel), '--kernel-args', ' '.join(args)],
               cwd=str(tree), env=env, check=True)

cj_path = dest / 'kernel.macho.crypto-hmac.json'
cj = json.loads(cj_path.read_text(encoding='utf-8'))
data = bytearray(kernel.read_bytes())
sealed_sha = hashlib.sha256(data).hexdigest()
assert cj['kernel_sha256'] == sealed_sha

# --- re-anchor: replace the fixture VROOTKEY with this tablet's owner key ---
assert data.count(b'VROOTKEY') == 1
i = data.index(b'VROOTKEY')
old = bytes(data[i:i + 395])
owner = base64.b64decode(os.environ['OWNER_ANCHOR_B64'])
assert len(owner) == 395 and old[392:395] == owner[392:395] == b'\x01\x00\x01'
assert hashlib.sha256(owner).hexdigest() == '555a955ac97abaa5df186a0c30e3daf8de5328217dd19084ca131d5e3243c787'
cod = int(cj['code_file_offset'], 16)
cb = cj['code_bytes']
assert not (cod <= i < cod + cb), 'anchor lies inside the POST-HMAC code'
assert hmac.digest(b'\0', bytes(data[cod:cod + cb]), 'sha256').hex() == cj['hmac_sha256'], 'seal does not match'
data[i:i + 395] = owner
assert hmac.digest(b'\0', bytes(data[cod:cod + cb]), 'sha256').hex() == cj['hmac_sha256']
out_sha = hashlib.sha256(bytes(data)).hexdigest()
kernel.write_bytes(bytes(data))

txt = cj_path.read_text(encoding='utf-8')
assert txt.count(sealed_sha) == 1
txt2 = txt.replace(sealed_sha, out_sha)
assert len(txt2) == len(txt)
cj2 = json.loads(txt2)
assert cj2['kernel_sha256'] == out_sha
cj_path.write_bytes(txt2.encode('utf-8'))

report = dict(kernel=out_sha, prelink=digest, bytes=len(data), variant=variant,
              aks=os.environ['AKS_REF'], core=os.environ['CORE_REF'], uefi=os.environ['UEFI_REF'],
              anchor='555a955a', boot_tested=False)
(dest / 'build.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
print(json.dumps(report, indent=2))
PY
)

SHA="$(shasum -a 256 "$CAND/kernel.macho" | awk '{print $1}')"
DIST="$OUT/$VARIANT-${SHA:0:12}"
rm -rf "$DIST"
mkdir -p "$DIST"
cp "$CAND/kernel.macho" "$CAND/kernel.macho.crypto-hmac.json" "$CAND/build.json" "$DIST/"
if [ "$VARIANT" = "full" ]; then
  curl -fsSL "$PR429_SCRIPT_URL" -o "$DIST/macos-local-user.sh"
  chmod +x "$DIST/macos-local-user.sh"
fi
( cd "$DIST" && shasum -a 256 * > sha256.txt )

log "done"
echo "variant : $VARIANT"
echo "kernel  : $SHA ($(stat -f%z "$DIST/kernel.macho") bytes)"
echo "output  : $DIST"
echo
echo "Next: copy the folder '$DIST' off this machine (scp / rsync / zip) and send it back."
echo "The boot image is packed on the Windows side; this script does not touch the tablet."
