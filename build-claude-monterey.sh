#!/bin/bash
# build-claude-monterey.sh
#
# Rebuilds the current official Claude Desktop release so it runs on macOS 12
# Monterey. Anthropic's update server refuses to offer anything newer than
# 1.46388.4 to a Mac reporting macOS 12.x, because the newer builds ship on
# Electron 44+, which requires macOS 13. The application code itself lives in
# Resources/app.asar and does not depend on the Electron major version, so we:
#
#   1. download the latest official Claude release (the same zip the updater
#      would install on a macOS 13 machine) and verify its published SHA-256,
#   2. download the official Electron 43 runtime (last major that supports
#      macOS 12) from GitHub and verify it against Electron's SHASUMS256.txt,
#   3. drop Claude's app.asar, resources and helpers into the Electron 43 shell,
#   4. patch the in-app updater off (an update would re-install an Electron 44
#      build that cannot launch here),
#   5. fix up Info.plist (name, bundle id, icon, version, claude:// scheme,
#      privacy usage strings),
#   6. shim Claude's Swift native addons, which are compiled for macOS 13, so
#      the ones that can load on macOS 12 do (see step 5b below),
#   7. set Electron fuses to match the official build (cookie encryption on,
#      node debugging switches off) and ad-hoc sign the result.
#
# Unofficial. Not affiliated with or endorsed by Anthropic. Nothing from
# Anthropic is redistributed: the script downloads the official release onto
# your machine, from Anthropic's CDN, and modifies that local copy.
# You are responsible for complying with Anthropic's terms of service.
#
# Usage:
#   ./build-claude-monterey.sh --check            # show installed vs available versions, no downloads
#   ./build-claude-monterey.sh                    # build ~/claude-monterey/Claude-Monterey.app (no install)
#   ./build-claude-monterey.sh --install          # build and install to /Applications/Claude-Monterey.app
#   ./build-claude-monterey.sh --install-only     # install the last build (quits the running app first, relaunches after)
#   SRC_APP=/Volumes/Claude/Claude.app ./build-claude-monterey.sh --install   # use a .dmg you downloaded instead
#
# The rebuilt app never updates itself (see step 4), so run --check now and
# then and re-run --install when a newer release is listed. Building works
# while Claude-Monterey is running; only the install step needs it closed, and
# it will quit the app for you and relaunch it afterwards.
#
# Env overrides: ELECTRON_VERSION (default 43.9.2), WORKDIR (default ~/claude-monterey), SRC_APP
#
# To update later: just re-run with --install. Sign-in state and history live in
# ~/Library/Application Support/Claude and are untouched.
set -euo pipefail

ELECTRON_VERSION="${ELECTRON_VERSION:-43.9.2}"
WORKDIR="${WORKDIR:-$HOME/claude-monterey}"
BUNDLE_ID="com.anthropic.claudefordesktop.monterey"
APP_NAME="Claude-Monterey"
OUT="$WORKDIR/$APP_NAME.app"
INSTALL=0; CHECK=0; INSTALL_ONLY=0
for a in "$@"; do
  case "$a" in
    --install)      INSTALL=1 ;;
    --install-only) INSTALL=1; INSTALL_ONLY=1 ;;
    --check)        CHECK=1 ;;
    -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
    *) echo "unknown arg: $a"; exit 1 ;;
  esac
done

case "$(uname -m)" in
  x86_64) ARCH=x64 ;;
  arm64)  ARCH=arm64 ;;
  *) echo "Unsupported CPU architecture: $(uname -m)"; exit 1 ;;
esac

log() { printf '\n==> %s\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || { echo "Missing dependency: $1"; exit 1; }; }
for t in node npx curl unzip codesign python3 shasum /usr/libexec/PlistBuddy; do need "$t"; done

# ---------------------------------------------------------------------------
# Resolve the latest official release. We ask the real update endpoint but
# report os_version=13.0.0 so the server tells us what Ventura users get.
# ---------------------------------------------------------------------------
UPDATE_API="https://api.anthropic.com/api/desktop/darwin/$ARCH/squirrel/update?device_id=monterey-rebuild&version=0.0.0&os_version=13.0.0"
FEED_JSON=""
for i in 1 2 3 4 5; do FEED_JSON="$(curl -fsSL -m 30 "$UPDATE_API" 2>/dev/null)" && break; echo "update API not reachable (attempt $i/5), retrying..."; sleep 5; done
[ -n "$FEED_JSON" ] || { echo "Could not reach the update API. Check your connection, or download the DMG from https://claude.com/download and run with SRC_APP=/Volumes/Claude/Claude.app"; exit 1; }
read -r LATEST_VERSION LATEST_URL LATEST_SHA LATEST_SIZE < <(python3 - "$FEED_JSON" <<'PY'
import json,sys
d=json.loads(sys.argv[1]); u=d["releases"][0]["updateTo"]
print(u["version"], u["url"], u.get("sha256",""), u.get("size",0))
PY
)
INSTALLED_OFFICIAL="$(defaults read /Applications/Claude.app/Contents/Info.plist CFBundleShortVersionString 2>/dev/null || echo none)"
INSTALLED_REBUILT="$(defaults read "/Applications/$APP_NAME.app/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo none)"
echo "macOS $(sw_vers -productVersion) ($ARCH)"
echo "Official Claude.app installed : $INSTALLED_OFFICIAL"
echo "$APP_NAME.app installed  : $INSTALLED_REBUILT"
echo "Latest release for macOS 13+  : $LATEST_VERSION  ($((LATEST_SIZE/1024/1024)) MB)"
echo "Electron runtime to use       : $ELECTRON_VERSION ($ARCH)"
[ "$CHECK" = 1 ] && exit 0

install_app() {
  [ -d "$OUT" ] || { echo "Nothing to install: $OUT does not exist. Run a build first."; exit 1; }
  if pgrep -f "$APP_NAME.app/Contents/MacOS" >/dev/null; then
    echo "Quitting $APP_NAME..."
    osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
    for i in $(seq 1 30); do pgrep -f "$APP_NAME.app/Contents/MacOS" >/dev/null || break; sleep 1; done
    pgrep -f "$APP_NAME.app/Contents/MacOS" >/dev/null && { echo "$APP_NAME is still running. Quit it (Cmd+Q) and re-run with --install-only."; exit 1; }
  fi
  log "Installing to /Applications/$APP_NAME.app"
  rm -rf "/Applications/$APP_NAME.app" && cp -R "$OUT" /Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$APP_NAME.app" >/dev/null 2>&1 || true
  echo "Installed $(defaults read "/Applications/$APP_NAME.app/Contents/Info.plist" CFBundleShortVersionString). Launching."
  open -a "$APP_NAME"
  echo "Note: the official Claude.app shares the same data folder; do not run both at once."
}

if [ "$INSTALL_ONLY" = 1 ]; then install_app; exit 0; fi

mkdir -p "$WORKDIR/cache"; cd "$WORKDIR"

# ---------------------------------------------------------------------------
# 1. Official Claude release
# ---------------------------------------------------------------------------
if [ -n "${SRC_APP:-}" ]; then
  [ -d "$SRC_APP" ] || { echo "SRC_APP not found: $SRC_APP"; exit 1; }
  log "Using official app at $SRC_APP"
  rm -rf Claude-orig.app && cp -R "$SRC_APP" Claude-orig.app
else
  CZIP="cache/Claude-$LATEST_VERSION-$ARCH.zip"
  if [ ! -f "$CZIP" ] || ! echo "$LATEST_SHA  $CZIP" | shasum -a 256 -c --status; then
    log "Downloading Claude $LATEST_VERSION from downloads.claude.ai"
    curl -fL --retry 5 --retry-delay 5 --retry-all-errors -o "$CZIP" "$LATEST_URL"
  fi
  log "Verifying Claude zip SHA-256"
  echo "$LATEST_SHA  $CZIP" | shasum -a 256 -c
  rm -rf Claude-orig.app claude-x && mkdir claude-x
  unzip -q "$CZIP" -d claude-x && mv claude-x/Claude.app Claude-orig.app && rm -rf claude-x
fi
O="Claude-orig.app/Contents"
SRC_VERSION="$(defaults read "$PWD/$O/Info.plist" CFBundleShortVersionString)"
SRC_MINOS="$(defaults read "$PWD/$O/Info.plist" LSMinimumSystemVersion)"
echo "Source Claude $SRC_VERSION (declares LSMinimumSystemVersion $SRC_MINOS)"

# ---------------------------------------------------------------------------
# 2. Electron 43 runtime, verified against Electron's own checksum file
# ---------------------------------------------------------------------------
EBASE="https://github.com/electron/electron/releases/download/v$ELECTRON_VERSION"
EZIP="cache/electron-v$ELECTRON_VERSION-darwin-$ARCH.zip"
[ -f "$EZIP" ] || { log "Downloading Electron $ELECTRON_VERSION"; curl -fL --retry 5 --retry-delay 5 --retry-all-errors -o "$EZIP" "$EBASE/electron-v$ELECTRON_VERSION-darwin-$ARCH.zip"; }
curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors -o cache/SHASUMS256-$ELECTRON_VERSION.txt "$EBASE/SHASUMS256.txt"
log "Verifying Electron zip SHA-256"
EXPECTED="$(grep " \*electron-v$ELECTRON_VERSION-darwin-$ARCH.zip" "cache/SHASUMS256-$ELECTRON_VERSION.txt" | cut -d' ' -f1)"
ACTUAL="$(shasum -a 256 "$EZIP" | cut -d' ' -f1)"
[ -n "$EXPECTED" ] && [ "$EXPECTED" = "$ACTUAL" ] && echo "$EZIP: OK" || { echo "Electron checksum mismatch: expected $EXPECTED got $ACTUAL"; exit 1; }
rm -rf electron-x "$OUT" && mkdir electron-x
unzip -q "$EZIP" -d electron-x && mv electron-x/Electron.app "$OUT" && rm -rf electron-x
M="$OUT/Contents"

# ---------------------------------------------------------------------------
# 3. Claude's app code, resources and helper binaries
# ---------------------------------------------------------------------------
log "Copying app.asar, resources and helpers"
rm -f "$M/Resources/default_app.asar"
for f in "$O"/Resources/*; do
  b="$(basename "$f")"
  case "$b" in *.lproj|default_app.asar) continue ;; esac
  rm -rf "$M/Resources/$b"; cp -R "$f" "$M/Resources/"
done
[ -d "$O/Helpers" ] && cp -R "$O/Helpers" "$M/Helpers"

# ---------------------------------------------------------------------------
# 4. Patch the updater off. Every read of the "auto-updates disabled by
#    enterprise policy" setting inside the desktop-updater module is made to
#    return true. Other readers of that setting (Claude Code CLI updates,
#    extension updates, status readouts) are deliberately left alone.
# ---------------------------------------------------------------------------
log "Patching auto-updater"
rm -rf app-src && npx --yes @electron/asar extract "$M/Resources/app.asar" app-src
node - <<'JS'
// Disable Claude Desktop's own auto-updater by making every `<cfg>().autoUpdate.disabled` read inside the
// desktop-updater module evaluate true. Scope: the densest cluster of "[updater]" log strings in each
// file (the updater module), so the Claude Code CLI updater, extension updater and policy readouts that
// live elsewhere in the bundle are left alone.
const fs=require("fs"),path=require("path");
const dir="app-src/.vite/build", apply=true; let total=0;
const re=/(\w+\(\))\.autoUpdate\.disabled(?![\w.])/g;
for (const f of fs.readdirSync(dir).filter(f=>f.endsWith(".js"))) {
  const p=path.join(dir,f); let s=fs.readFileSync(p,"utf8");
  if (!s.includes("[updater] App is installed")) continue;
  const marks=[...s.matchAll(/\[updater\]/g)].map(m=>m.index).sort((a,b)=>a-b);
  const clusters=[[marks[0]]];
  for (let i=1;i<marks.length;i++) (marks[i]-marks[i-1]>100000) ? clusters.push([marks[i]]) : clusters[clusters.length-1].push(marks[i]);
  const best=clusters.reduce((a,b)=>b.length>a.length?b:a);
  const lo=best[0]-20000, hi=best[best.length-1]+20000;
  let n=0, skipped=[];
  s=s.replace(re,(m,fn,off)=>{
    if (off<lo||off>hi||s.slice(off,off+200).includes("CCD-autoupdate")) { skipped.push(off); return m; }
    n++; return `(${fn}.autoUpdate.disabled||!0)`;
  });
  console.log(`${f}: updater module ~${lo+20000}..${hi-20000} (${best.length} log sites); patched ${n}, left alone ${skipped.length} [${skipped.join(",")}]`);
  if (apply&&n) fs.writeFileSync(p,s);
  total+=n;
}
if (total<1) { console.error("Updater patch matched nothing. Anthropic changed the updater code; patch.js needs updating."); process.exit(2); }
console.log((apply?"updater patch applied":"dry run")+` at ${total} site(s)`);
JS
# Re-pack keeping the same files outside the archive as the official build does (native .node modules,
# bundled MCP servers). Without this they get embedded, Electron extracts them to temp files on every
# load, and the Swift addon shim below would never be used.
UNPACK_DIRS="$(cd "$O/Resources/app.asar.unpacked" && find . -type f | sed 's#/[^/]*$##' | sort -u | sed 's#^\./##' | paste -sd, -)"
echo "unpacked dirs: $UNPACK_DIRS"
rm -rf "$M/Resources/app.asar.unpacked"
npx --yes @electron/asar pack app-src "$M/Resources/app.asar" --unpack-dir "**/{$UNPACK_DIRS}"   # the **/ prefix is required for asar to match nested dirs
[ -d "$M/Resources/app.asar.unpacked" ] || { echo "asar pack did not produce app.asar.unpacked"; exit 1; }
rm -rf app-src

# ---------------------------------------------------------------------------
# 5. Info.plist. The executable must not be called "Electron" or
#    app.isPackaged is false and the app cannot find its resources.
# ---------------------------------------------------------------------------
log "Writing Info.plist"
P="$M/Info.plist"; PB=/usr/libexec/PlistBuddy
mv "$M/MacOS/Electron" "$M/MacOS/Claude"
setkey() { $PB -c "Set :$1 $2" "$P" 2>/dev/null || $PB -c "Add :$1 string $2" "$P"; }
setkey CFBundleExecutable Claude
setkey CFBundleName Claude
setkey CFBundleDisplayName Claude
setkey CFBundleIdentifier "$BUNDLE_ID"
setkey CFBundleIconFile electron.icns
setkey CFBundleShortVersionString "$SRC_VERSION"      # app.getVersion() reads this
setkey CFBundleVersion "$SRC_VERSION"
setkey LSMinimumSystemVersion 12.0
setkey LSApplicationCategoryType public.app-category.developer-tools
$PB -c "Delete :CFBundleURLTypes" "$P" 2>/dev/null || true
$PB -c "Add :CFBundleURLTypes array" \
    -c "Add :CFBundleURLTypes:0 dict" -c "Add :CFBundleURLTypes:0:CFBundleURLName string Claude" \
    -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string claude" \
    -c "Add :CFBundleURLTypes:1 dict" -c "Add :CFBundleURLTypes:1:CFBundleURLName string MSAL" \
    -c "Add :CFBundleURLTypes:1:CFBundleURLSchemes array" -c "Add :CFBundleURLTypes:1:CFBundleURLSchemes:0 string msauth.$BUNDLE_ID" "$P"
# Privacy usage strings: without these macOS kills the app the first time it touches the mic, camera, etc.
python3 - "$O/Info.plist" "$P" <<'PY'
import plistlib,sys
src=plistlib.load(open(sys.argv[1],'rb')); dst=plistlib.load(open(sys.argv[2],'rb'))
for k,v in src.items():
    if k.endswith("UsageDescription") or k in ("NSSupportsAutomaticGraphicsSwitching","NSHighResolutionCapable"):
        dst[k]=v
dst.pop("ElectronAsarIntegrity", None)   # we modified app.asar; the GitHub Electron build does not enforce this anyway
plistlib.dump(dst, open(sys.argv[2],'wb'))
PY

# ---------------------------------------------------------------------------
# 5b. Swift addons. Claude's @ant/claude-swift native modules are compiled for
#     macOS 13, where Apple moved several Swift symbols into different system
#     libraries (e.g. Swift's JSONDecoder from libswiftFoundation into
#     Foundation.framework). On macOS 12 dyld then reports "Symbol not found".
#     We build a tiny shim that re-exports the relevant system libraries and
#     redirect each addon's dependency to it, so dyld finds the symbols where
#     macOS 12 actually keeps them. Each addon is test-loaded with Node as the
#     N-API host; one that still cannot load (needs a real macOS 13 API) is
#     left untouched so the app keeps its graceful fallback.
# ---------------------------------------------------------------------------
SWIFT_DIR="$M/Resources/app.asar.unpacked/node_modules/@ant/claude-swift/build/Release"
SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
if [ -d "$SWIFT_DIR" ] && [ -n "$SDK" ] && command -v clang >/dev/null && command -v install_name_tool >/dev/null; then
  log "Shimming Swift addons for macOS 12"
  set +e   # best-effort section: a failure here must not abort the build
  rm -rf shim && mkdir shim && cd shim
  cat > t.c <<'C'
#include <dlfcn.h>
#include <stdio.h>
int main(int c,char**v){void*h=dlopen(v[1],RTLD_NOW);if(!h)printf("%s\n",dlerror());return h?0:1;}
C
  clang -arch "$(uname -m)" -o t t.c
  LDARGS=""
  for f in Foundation CoreFoundation CoreGraphics AppKit QuartzCore AVFoundation Network UniformTypeIdentifiers; do
    ./t /System/Library/Frameworks/$f.framework/$f >/dev/null 2>&1 && LDARGS="$LDARGS -Wl,-reexport_framework,$f"
  done
  for sw in Core Foundation CoreFoundation CoreGraphics Darwin Dispatch ObjectiveC AppKit os XPC _Concurrency QuartzCore UniformTypeIdentifiers Network simd OSLog CoreAudio CoreMedia AVFoundation Metal IOKit CoreImage; do
    ./t /usr/lib/swift/libswift$sw.dylib >/dev/null 2>&1 && [ -f "$SDK/usr/lib/swift/libswift$sw.tbd" ] && LDARGS="$LDARGS -Wl,-reexport-lswift$sw"
  done
  # The addons are loaded in place from app.asar.unpacked (see the --unpack-dir step above), so a
  # loader-relative path works. It must also stay SHORT: install_name_tool can only rewrite a load
  # command in place if the new path fits the binary's header padding; an absolute path does not fit.
  SHIM_INSTALLED="@loader_path/libMontereyShim.dylib"
  echo 'void _claude_monterey_shim_anchor(void){}' > shim.c
  clang -arch "$(uname -m)" -isysroot "$SDK" -mmacosx-version-min=12.0 -dynamiclib -o libMontereyShim.dylib shim.c \
    -install_name "$SHIM_INSTALLED" -L"$SDK/usr/lib/swift" $LDARGS 2>&1 | grep -v -i warning || true
  cat > ntest.js <<'JS'
try { process.dlopen(module, process.argv[2]); console.log("LOADED"); } catch (e) { console.log(e.message.replace(/\n/g, " ")); }
JS
  cp libMontereyShim.dylib "$SWIFT_DIR/"
  for f in "$SWIFT_DIR"/*.node; do
    b="$(basename "$f")"; cp "$f" "orig-$b"; ok=0
    for i in 1 2 3 4 5 6 7 8; do
      # DYLD_FALLBACK_LIBRARY_PATH lets the test find the shim before the app is installed to /Applications
      out="$(DYLD_FALLBACK_LIBRARY_PATH="$SWIFT_DIR" node ntest.js "$f" 2>&1 || true)"; out="${out:0:800}"   # no pipes here: pipefail+head would abort the script
      case "$out" in *LOADED*|*"did not self-register"*) ok=1; break;; esac   # self-register = dyld loaded it, Node just is not Electron
      lib="$(printf '%s' "$out" | sed -n "s/.*Expected in: '\([^']*\)'.*/\1/p" | head -1)"
      case "$lib" in ""|*MontereyShim*) break;; esac                          # a symbol macOS 12 simply does not have
      install_name_tool -change "$lib" "$SHIM_INSTALLED" "$f" 2>/dev/null
      codesign --force --sign - "$f" 2>/dev/null   # install_name_tool invalidates the signature; dyld refuses unsigned-looking binaries
    done
    if [ "$ok" = 1 ]; then echo "   $b: loads on macOS 12 ($(otool -L "$f" | grep -c MontereyShim) dependency redirect(s))"
    else cp "orig-$b" "$f"; echo "   $b: needs a macOS 13-only API, left unpatched (app falls back gracefully)"; fi
  done
  cd "$WORKDIR"
  set -e
else
  echo "Skipping Swift addon shim (addon dir missing, or no clang/macOS SDK from Xcode)"
fi

# ---------------------------------------------------------------------------
# 6. Fuses: the stock Electron download ships developer defaults. Match the
#    official Claude build where it matters: cookie encryption ON (so the
#    sign-in cookies written by the official app stay readable, via the same
#    "Claude Safe Storage" Keychain item) and the node debugging switches OFF.
# ---------------------------------------------------------------------------
log "Setting Electron fuses"
npx --yes @electron/fuses write --app "$OUT" \
  EnableCookieEncryption=on RunAsNode=off \
  EnableNodeOptionsEnvironmentVariable=off EnableNodeCliInspectArguments=off >/dev/null
npx --yes @electron/fuses read --app "$OUT" | grep -E 'RunAsNode|CookieEncryption|NodeOptions|NodeCliInspect|AsarIntegrity'

# ---------------------------------------------------------------------------
# 7. Ad-hoc sign
# ---------------------------------------------------------------------------
log "Signing (ad-hoc)"
xattr -cr "$OUT"
codesign --force --deep --sign - "$OUT"
codesign --verify --deep --strict "$OUT" && echo "signature OK"
rm -rf Claude-orig.app

echo
echo "Built: $OUT  (Claude $SRC_VERSION on Electron $ELECTRON_VERSION)"
if [ "$INSTALL" = 1 ]; then
  install_app
else
  echo "Install it: ./build-claude-monterey.sh --install-only   (quits $APP_NAME if running, swaps, relaunches)"
fi
