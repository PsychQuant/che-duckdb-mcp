#!/bin/bash
# Build the universal binary of che-duckdb-mcp and pack it for Claude Desktop.
#
# With DEVELOPER_ID and NOTARY_PROFILE set, the binary is signed and notarized before it is packed. Without them it has an
# ad-hoc signature and is for local use only; REQUIRE_CODESIGN=1 makes that an error, for a release. JOBS limits the
# number of parallel compile jobs.
#
# Results: mcpb/server/CheDuckDBMCP, mcpb/server/CheDuckDBMCP.sha256, mcpb/che-duckdb-mcp.mcpb

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
MCPB_DIR="$PROJECT_DIR/mcpb"
SERVER_DIR="$MCPB_DIR/server"
UNIVERSAL_BINARY="$SERVER_DIR/CheDuckDBMCP"
MCPB_OUTPUT="$MCPB_DIR/che-duckdb-mcp.mcpb"

fail() { echo "Error: $*" >&2; exit 1; }

command -v mcpb >/dev/null || fail "mcpb not found. Install it with: npm install -g @anthropic-ai/mcpb"
for file in manifest.json PRIVACY.md; do
    [[ -f "$MCPB_DIR/$file" ]] || fail "$MCPB_DIR/$file is missing"
done
VERSION="$(sed -n 's/.*static let current = "\([^"]*\)".*/\1/p' "$PROJECT_DIR/Sources/CheDuckDBMCP/Version.swift")"
[[ -n "$VERSION" ]] || fail "could not read the version from Version.swift"
grep -F "\"version\": \"$VERSION\"" "$MCPB_DIR/manifest.json" >/dev/null || fail "manifest.json does not have version $VERSION"

# In one invocation: since Swift 6.4 every --arch writes into the same folder, so a second build would replace the first,
# and the folders of single architectures only hold what an earlier toolchain has left there.
echo "[1/4] Building version $VERSION (arm64 + x86_64)..."
cd "$PROJECT_DIR"
# DuckDB's C++ code puts the names of its source files into error messages (__FILE__). Without the map they are absolute.
PATH_MAP="-ffile-prefix-map=$(pwd -P)=."
BUILD=(swift build -c release --arch arm64 --arch x86_64 -j "${JOBS:-$(sysctl -n hw.ncpu)}" -Xcc "$PATH_MAP" -Xcxx "$PATH_MAP")
"${BUILD[@]}"
BUILT_BINARY="$("${BUILD[@]}" --show-bin-path | tail -1)/CheDuckDBMCP"

echo "[2/4] Checking the binary..."
[[ -f "$BUILT_BINARY" ]] || fail "built binary not found at $BUILT_BINARY"
CHECK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/che-duckdb-mcp-build.XXXXXXXX")"
trap 'rm -rf "$CHECK_DIR"' EXIT
for arch in arm64 x86_64; do
    lipo -thin "$arch" "$BUILT_BINARY" -output "$CHECK_DIR/$arch" || fail "$BUILT_BINARY has no $arch part"
    LC_ALL=C grep -aF -- "$VERSION" "$CHECK_DIR/$arch" >/dev/null || fail "the $arch part is not version $VERSION; this is an old build"
done
mkdir -p "$SERVER_DIR"
# Removed first: macOS kills a program whose file is changed in place while an older one runs.
rm -f "$UNIVERSAL_BINARY" "$UNIVERSAL_BINARY.sha256" "$MCPB_OUTPUT"
cp "$BUILT_BINARY" "$UNIVERSAL_BINARY"
chmod 755 "$UNIVERSAL_BINARY"
# Both before the real signature: the first one changes the file, and what fails the second one must not be signed.
"$SCRIPT_DIR/build-paths.sh" remove "$UNIVERSAL_BINARY"
"$SCRIPT_DIR/build-paths.sh" check "$UNIVERSAL_BINARY"
# The text search above also finds the number in a longer one; what the program says is exact, but only for this Mac's part.
[[ "$("$UNIVERSAL_BINARY" --version)" == "CheDuckDBMCP $VERSION" ]] || fail "the binary does not say that it is version $VERSION"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
    echo "[3/4] Signing and notarizing..."
    "$SCRIPT_DIR/sign-and-notarize.sh" "$UNIVERSAL_BINARY"
elif [[ "${REQUIRE_CODESIGN:-}" == "1" ]]; then
    fail "DEVELOPER_ID is not set, and REQUIRE_CODESIGN=1 asks for a real signature"
else
    echo "[3/4] Not signed: DEVELOPER_ID is not set. This binary is for local use only."
fi

echo "[4/4] Packing..."
shasum -a 256 "$UNIVERSAL_BINARY" | cut -d' ' -f1 > "$UNIVERSAL_BINARY.sha256"
STAGE="$CHECK_DIR/stage"
mkdir -p "$STAGE/server"
cp "$MCPB_DIR/manifest.json" "$MCPB_DIR/PRIVACY.md" "$STAGE/"
[[ ! -f "$MCPB_DIR/icon.png" ]] || cp "$MCPB_DIR/icon.png" "$STAGE/"
cp "$UNIVERSAL_BINARY" "$STAGE/server/"
mcpb pack "$STAGE" "$MCPB_OUTPUT"
unzip -p "$MCPB_OUTPUT" server/CheDuckDBMCP > "$CHECK_DIR/packed"
cmp -s "$CHECK_DIR/packed" "$UNIVERSAL_BINARY" || fail "the binary in $MCPB_OUTPUT is not $UNIVERSAL_BINARY"

echo "Done:"
lipo -info "$UNIVERSAL_BINARY"
ls -l "$UNIVERSAL_BINARY" "$UNIVERSAL_BINARY.sha256" "$MCPB_OUTPUT"
