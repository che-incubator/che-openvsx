#!/bin/sh
#
# Test suite for publish-extensions.sh and update-extensions.sh logic.
# Tests parse_identifier, get_latest_release_version, and architecture fallback.
#
# Usage: ./test-scripts.sh
#

UPSTREAM_REGISTRY_URL="${UPSTREAM_REGISTRY_URL:-https://open-vsx.org}"
PASS=0
FAIL=0

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    pass "$label"
  else
    fail "$label — expected '$expected', got '$actual'"
  fi
}

assert_rc() {
  local label="$1" expected_rc="$2" actual_rc="$3"
  if [ "$expected_rc" = "$actual_rc" ]; then
    pass "$label (rc=$actual_rc)"
  else
    fail "$label — expected rc=$expected_rc, got rc=$actual_rc"
  fi
}

# ──────────────────────────────────────────────────────────────────────
# parse_identifier — inline copy of the function under test
# ──────────────────────────────────────────────────────────────────────
parse_identifier() {
  case "$1" in
    *://*) return 1 ;;
  esac

  local ns name_ver name version
  ns=$(echo "$1" | cut -d. -f1)
  name_ver=$(echo "$1" | cut -d. -f2-)
  name=$(echo "$name_ver" | cut -d@ -f1)
  version=$(echo "$name_ver" | grep -o '@.*' | cut -c2-)

  [ -n "$ns" ] && [ -n "$name" ] || return 1
  printf '%s/%s/%s' "$ns" "$name" "${version:-}"
}

# ──────────────────────────────────────────────────────────────────────
# get_latest_release_version — inline copy of the function under test
# ──────────────────────────────────────────────────────────────────────
get_latest_release_version() {
  local ns="$1" ext="$2" page_size=20 offset=0
  local latest_response is_pre max_check checked page total_size versions ver ver_response ver_pre

  latest_response=$(curl -fsSL "$UPSTREAM_REGISTRY_URL/api/$ns/$ext" 2>/dev/null) || return 0
  is_pre=$(echo "$latest_response" | jq -r '.preRelease // false')
  if [ "$is_pre" != "true" ]; then
    echo "$latest_response" | jq -r '.version // empty'
    return 0
  fi

  max_check="${MAX_VERSIONS_TO_CHECK:-50}"
  checked=0
  while [ "$checked" -lt "$max_check" ]; do
    page=$(curl -fsSL "$UPSTREAM_REGISTRY_URL/api/$ns/$ext/versions?size=$page_size&offset=$offset" 2>/dev/null) || return 0
    total_size=$(echo "$page" | jq -r '.totalSize // 0')
    versions=$(echo "$page" | jq -r '.versions | keys[]' 2>/dev/null)
    [ -z "$versions" ] && return 0
    for ver in $(echo "$versions" | sort -rV); do
      checked=$((checked + 1))
      [ "$checked" -gt "$max_check" ] && return 0
      ver_response=$(curl -fsSL "$UPSTREAM_REGISTRY_URL/api/$ns/$ext/$ver" 2>/dev/null) || continue
      ver_pre=$(echo "$ver_response" | jq -r '.preRelease // false')
      if [ "$ver_pre" != "true" ]; then echo "$ver"; return 0; fi
    done
    offset=$((offset + page_size))
    [ "$offset" -ge "$total_size" ] && return 0
  done
}

# ──────────────────────────────────────────────────────────────────────
echo "=== parse_identifier ==="

out=$(parse_identifier "redhat.vscode-yaml")
assert_eq "simple identifier: namespace" "redhat" "$(echo "$out" | cut -d/ -f1)"
assert_eq "simple identifier: name"      "vscode-yaml" "$(echo "$out" | cut -d/ -f2)"
assert_eq "simple identifier: version"   "" "$(echo "$out" | cut -d/ -f3)"

out=$(parse_identifier "redhat.vscode-yaml@1.21.0")
assert_eq "pinned identifier: namespace" "redhat" "$(echo "$out" | cut -d/ -f1)"
assert_eq "pinned identifier: name"      "vscode-yaml" "$(echo "$out" | cut -d/ -f2)"
assert_eq "pinned identifier: version"   "1.21.0" "$(echo "$out" | cut -d/ -f3)"

out=$(parse_identifier "ms-python.python")
assert_eq "dashed namespace: namespace" "ms-python" "$(echo "$out" | cut -d/ -f1)"
assert_eq "dashed namespace: name"      "python" "$(echo "$out" | cut -d/ -f2)"

out=$(parse_identifier "ms-vscode.cpptools@1.17.5")
assert_eq "dashed ns + version: namespace" "ms-vscode" "$(echo "$out" | cut -d/ -f1)"
assert_eq "dashed ns + version: name"      "cpptools" "$(echo "$out" | cut -d/ -f2)"
assert_eq "dashed ns + version: version"   "1.17.5" "$(echo "$out" | cut -d/ -f3)"

parse_identifier "https://open-vsx.org/api/redhat/vscode-yaml/1.21.0/file/redhat.vscode-yaml-1.21.0.vsix"
assert_rc "URL returns rc=1" "1" "$?"

parse_identifier "https://example.com/some.extension-1.0.0.vsix"
assert_rc "arbitrary URL returns rc=1" "1" "$?"

# ──────────────────────────────────────────────────────────────────────
echo ""
echo "=== architecture file reading ==="

TMPDIR=$(mktemp -d)
EXTENSIONS_FILE="$TMPDIR/extensions.list"
echo "redhat.vscode-yaml" > "$EXTENSIONS_FILE"
echo "linux-x64" > "$TMPDIR/architecture"

ARCHITECTURE_FILE="$(dirname "$EXTENSIONS_FILE")/architecture"
ARCH="${ARCHITECTURE:-$(cat "$ARCHITECTURE_FILE" 2>/dev/null | tr -d '[:space:]')}"
assert_eq "reads architecture from file" "linux-x64" "$ARCH"

rm -f "$TMPDIR/architecture"
ARCH="${ARCHITECTURE:-$(cat "$ARCHITECTURE_FILE" 2>/dev/null | tr -d '[:space:]')}"
assert_eq "returns empty when file absent" "" "$ARCH"

rm -rf "$TMPDIR"

# ──────────────────────────────────────────────────────────────────────
echo ""
echo "=== get_latest_release_version (requires internet) ==="

ver=$(get_latest_release_version "redhat" "vscode-yaml")
if [ -n "$ver" ]; then
  pass "redhat.vscode-yaml: got version '$ver'"
else
  fail "redhat.vscode-yaml: no version returned"
fi

ver=$(get_latest_release_version "ms-python" "python")
if [ -n "$ver" ]; then
  pass "ms-python.python: got version '$ver'"
else
  fail "ms-python.python: no version returned"
fi

# Dependencies resolve through this function too, so an extension whose default
# version is a pre-release must still resolve to a stable one.
default_response=$(curl -fsSL "$UPSTREAM_REGISTRY_URL/api/redhat/java" 2>/dev/null)
default_is_pre=$(echo "$default_response" | jq -r '.preRelease // false')
if [ "$default_is_pre" = "true" ]; then
  ver=$(get_latest_release_version "redhat" "java")
  resolved_is_pre=$(curl -fsSL "$UPSTREAM_REGISTRY_URL/api/redhat/java/$ver" 2>/dev/null |
    jq -r '.preRelease // false')
  assert_eq "redhat.java: pre-release default resolves to a stable version" \
    "false" "$resolved_is_pre"
else
  pass "redhat.java: default version is already stable, nothing to filter"
fi

# ──────────────────────────────────────────────────────────────────────
echo ""
echo "=== universal vs platform-specific VSIX (requires internet) ==="

# redhat.vscode-yaml should have a universal VSIX
yaml_ver=$(get_latest_release_version "redhat" "vscode-yaml")
if [ -n "$yaml_ver" ]; then
  url="$UPSTREAM_REGISTRY_URL/api/redhat/vscode-yaml/$yaml_ver/file/redhat.vscode-yaml-$yaml_ver.vsix"
  if curl -fsSLI -o /dev/null "$url" 2>/dev/null; then
    pass "redhat.vscode-yaml $yaml_ver: universal VSIX exists"
  else
    fail "redhat.vscode-yaml $yaml_ver: universal VSIX not found at $url"
  fi
else
  fail "redhat.vscode-yaml: could not resolve version for VSIX test"
fi

# ms-python.debugpy only ships platform-specific VSIXes (no universal .vsix)
# Use a known stable version that has linux-x64 builds
debugpy_ver="2025.14.0"
universal_url="$UPSTREAM_REGISTRY_URL/api/ms-python/debugpy/$debugpy_ver/file/ms-python.debugpy-$debugpy_ver.vsix"
if curl -fsSLI -o /dev/null "$universal_url" 2>/dev/null; then
  fail "ms-python.debugpy $debugpy_ver: universal VSIX found (architecture fallback not needed)"
else
  pass "ms-python.debugpy $debugpy_ver: no universal VSIX — architecture fallback would be used"
  # Correct URL format: /api/{ns}/{name}/{targetPlatform}/{version}/file/{ns}.{name}-{version}@{targetPlatform}.vsix
  platform_url="$UPSTREAM_REGISTRY_URL/api/ms-python/debugpy/linux-x64/$debugpy_ver/file/ms-python.debugpy-$debugpy_ver@linux-x64.vsix"
  if curl -fsSLI -o /dev/null "$platform_url" 2>/dev/null; then
    pass "ms-python.debugpy $debugpy_ver linux-x64: platform-specific VSIX exists"
  else
    fail "ms-python.debugpy $debugpy_ver linux-x64: platform-specific VSIX not found at $platform_url"
  fi
fi

# ──────────────────────────────────────────────────────────────────────
echo ""
echo "=== superseded version selection ==="

# Inline copy of the selection in delete_old_versions: drop keep_version, then
# keep the newest keep_count - 1 of what is left.
select_obsolete() {
  keep_count="$1"
  keep_version="$2"
  sort -rV | grep -Fxv "$keep_version" | tail -n +"$keep_count" | tr '\n' ' ' | sed 's/ $//'
}

VERSIONS="1.56.0
1.58.0
1.57.0"

assert_eq "keeps newest only" \
  "1.57.0 1.56.0" "$(echo "$VERSIONS" | select_obsolete 1 "1.58.0")"

assert_eq "keeps two newest" \
  "1.56.0" "$(echo "$VERSIONS" | select_obsolete 2 "1.58.0")"

assert_eq "keeps more than are present" \
  "" "$(echo "$VERSIONS" | select_obsolete 5 "1.58.0")"

assert_eq "single version is never deleted" \
  "" "$(echo "1.58.0" | select_obsolete 1 "1.58.0")"

# Date-stamped builds: plain lexical sort would rank 1.59.2026110308 above
# 1.59.2026112708 and delete the version just published.
DATED="1.59.2026112708
1.59.2026110308
1.59.2026102008"
assert_eq "ranks date-stamped versions by value" \
  "1.59.2026110308 1.59.2026102008" "$(echo "$DATED" | select_obsolete 1 "1.59.2026112708")"

# The protected version is excluded even if it does not sort newest, so a
# ranking failure can not delete the version just published.
assert_eq "protected version is never deleted" \
  "1.57.0 1.56.0" "$(printf '1.56.0\n1.58.0\n1.57.0\n' | select_obsolete 1 "1.58.0")"

# The registry activates a published version asynchronously, so it can still be
# missing from the listing when the old versions are selected. Excluding it
# before the keep count is applied makes the outcome the same either way.
assert_eq "supersedes the old version when the new one is not listed yet" \
  "1.21.0" "$(echo "1.21.0" | select_obsolete 1 "2.0.0")"

assert_eq "same selection once the new version is listed" \
  "1.21.0" "$(printf '2.0.0\n1.21.0\n' | select_obsolete 1 "2.0.0")"

# ──────────────────────────────────────────────────────────────────────
echo ""
echo "=== Summary ==="
echo "Passed: $PASS, Failed: $FAIL"
[ "$FAIL" -eq 0 ]
