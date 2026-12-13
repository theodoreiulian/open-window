#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/bundle-app.sh [--skip-build] [--help]

Builds (unless --skip-build is passed) and assembles .build/app/Open Window.app,
embeds OpenWindowKit resources and .build/dist/runtime (if built), and performs
inner-most-first ad-hoc codesigning with strict verification.
EOF
}

resolve_repo_root() {
  local source="${BASH_SOURCE[0]}"
  local dir=""
  while [[ -L "$source" ]]; do
    dir="$(cd -- "$(dirname -- "$source")" && pwd -P)"
    source="$(readlink "$source")"
    if [[ "$source" != /* ]]; then
      source="$dir/$source"
    fi
  done
  dir="$(cd -- "$(dirname -- "$source")" && pwd -P)"
  cd -- "$dir/.." && pwd -P
}

sort_paths_deepest_first() {
  /usr/bin/perl -0ne 'push @p, $_; END { print sort { ($b =~ tr|/||) <=> ($a =~ tr|/||) || $b cmp $a } @p }'
}

codesign_ad_hoc() {
  local target="$1"
  codesign --force --sign - --timestamp=none "$target"
}

sign_macho_files_deepest_first() {
  local root_dir="$1"
  local signed_count=0
  local file_path=""
  local file_desc=""

  while IFS= read -r -d '' file_path; do
    file_desc="$(/usr/bin/file -b -- "$file_path")"
    if [[ "$file_desc" == *Mach-O* ]]; then
      codesign_ad_hoc "$file_path"
      signed_count=$((signed_count + 1))
    fi
  done < <(find "$root_dir" -type f -print0 | sort_paths_deepest_first)

  echo "$signed_count"
}

SKIP_BUILD=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[bundle-app] Error: unknown argument '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

REPO_ROOT="$(resolve_repo_root)"
if [[ ! -f "$REPO_ROOT/Package.swift" ]]; then
  echo "[bundle-app] Error: Package.swift not found at repo root '$REPO_ROOT'" >&2
  exit 1
fi

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  echo "[bundle-app] Building release binaries..."
  swift build --package-path "$REPO_ROOT" -c release
else
  echo "[bundle-app] Skipping swift build (--skip-build)"
fi

BIN_DIR="$(swift build --package-path "$REPO_ROOT" -c release --show-bin-path | tail -n 1)"
if [[ -z "$BIN_DIR" || ! -d "$BIN_DIR" ]]; then
  echo "[bundle-app] Error: failed to resolve release bin directory (got '$BIN_DIR')" >&2
  exit 1
fi

APP_SRC="$BIN_DIR/OpenWindowApp"
CLI_SRC="$BIN_DIR/ow"
if [[ ! -f "$APP_SRC" ]]; then
  echo "[bundle-app] Error: missing release binary '$APP_SRC'" >&2
  exit 1
fi
if [[ ! -f "$CLI_SRC" ]]; then
  echo "[bundle-app] Error: missing release binary '$CLI_SRC'" >&2
  exit 1
fi

APP_DIR="$REPO_ROOT/.build/app/Open Window.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "[bundle-app] Assembling '$APP_DIR'..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp -f "$APP_SRC" "$MACOS_DIR/OpenWindowApp"
cp -f "$CLI_SRC" "$MACOS_DIR/ow"
chmod 755 "$MACOS_DIR/OpenWindowApp" "$MACOS_DIR/ow"

printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Open Window</string>
  <key>CFBundleDisplayName</key>
  <string>Open Window</string>
  <key>CFBundleIdentifier</key>
  <string>dev.openwindow.OpenWindow</string>
  <key>CFBundleExecutable</key>
  <string>OpenWindowApp</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.games</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null
fi

KIT_BUNDLE_SRC=""
for bundle_candidate in \
  "$BIN_DIR/OpenWindow_OpenWindowKit.bundle" \
  "$BIN_DIR/OpenWindowKit_OpenWindowKit.bundle"
do
  if [[ -d "$bundle_candidate" ]]; then
    KIT_BUNDLE_SRC="$bundle_candidate"
    break
  fi
done

if [[ -z "$KIT_BUNDLE_SRC" ]]; then
  echo "[bundle-app] Error: missing OpenWindowKit resource bundle in '$BIN_DIR' (checked OpenWindow_OpenWindowKit.bundle and OpenWindowKit_OpenWindowKit.bundle)" >&2
  exit 1
fi

KIT_BUNDLE_NAME="$(basename -- "$KIT_BUNDLE_SRC")"
KIT_BUNDLE_DST="$RESOURCES_DIR/$KIT_BUNDLE_NAME"
echo "[bundle-app] Copying OpenWindowKit resource bundle ($KIT_BUNDLE_NAME) into Contents/Resources/"
mkdir -p "$KIT_BUNDLE_DST"
cp -a "$KIT_BUNDLE_SRC/." "$KIT_BUNDLE_DST/"

RUNTIME_SRC="$REPO_ROOT/.build/dist/runtime"
RUNTIME_DST="$RESOURCES_DIR/runtime"
if [[ -d "$RUNTIME_SRC" ]]; then
  echo "[bundle-app] Embedding runtime from '$RUNTIME_SRC' into Contents/Resources/runtime"
  mkdir -p "$RUNTIME_DST"
  cp -a "$RUNTIME_SRC/." "$RUNTIME_DST/"
else
  echo "[bundle-app] Skipping runtime embed: '$RUNTIME_SRC' does not exist yet"
fi

# Ensure copied files/directories are owner-writable and free of Finder/quarantine detritus before signing.
find "$APP_DIR" \( -type f -o -type d \) -exec chmod u+w {} +
if command -v xattr >/dev/null 2>&1; then
  find "$APP_DIR" \( -type f -o -type d \) -exec xattr -c {} + 2>/dev/null || true
fi

if [[ -d "$RUNTIME_DST" ]]; then
  echo "[bundle-app] Signing Mach-O binaries inside Contents/Resources/runtime (deepest first)..."
  runtime_signed="$(sign_macho_files_deepest_first "$RUNTIME_DST")"
  echo "[bundle-app] Signed $runtime_signed Mach-O binary file(s) in runtime"
fi

while IFS= read -r -d '' bundle_path; do
  if [[ "$bundle_path" != "$RUNTIME_DST" && "$bundle_path" != "$RUNTIME_DST"/* ]]; then
    sign_macho_files_deepest_first "$bundle_path" >/dev/null
  fi
  echo "[bundle-app] Signing nested bundle: $bundle_path"
  codesign_ad_hoc "$bundle_path"
done < <(find "$RESOURCES_DIR" -type d -name '*.bundle' -print0 | sort_paths_deepest_first)

echo "[bundle-app] Signing Contents/MacOS executables..."
codesign_ad_hoc "$MACOS_DIR/ow"
codesign_ad_hoc "$MACOS_DIR/OpenWindowApp"

echo "[bundle-app] Signing top-level app bundle..."
codesign_ad_hoc "$APP_DIR"

echo "[bundle-app] Verifying strict code signature..."
if [[ ! -d "$KIT_BUNDLE_DST" ]]; then
  echo "[bundle-app] Error: expected OpenWindowKit resource bundle missing at '$KIT_BUNDLE_DST'" >&2
  exit 1
fi
codesign --verify --strict --verbose=2 "$KIT_BUNDLE_DST"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"
if [[ -d "$RUNTIME_DST" ]]; then
  # Every embedded runtime Mach-O must carry its own valid signature (the app seals them as resources).
  while IFS= read -r -d '' file_path; do
    if [[ "$(/usr/bin/file -b -- "$file_path")" == *Mach-O* ]]; then
      codesign --verify --strict "$file_path"
    fi
  done < <(find "$RUNTIME_DST" -type f -print0)
fi

echo "[bundle-app] Done: $APP_DIR"
