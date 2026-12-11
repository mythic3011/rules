#!/bin/sh
# Download profiles or install, inspect, and uninstall the verified Guard bundle.
set -eu

PROFILE="ai-balanced" TARGET="" INSTALL=0 HEALTH_CHECK=0 UNINSTALL=0 ASSUME_YES=0 PURGE_RULES=0 SOURCE="auto" BASE_URL="" PROFILE_MODE=0
# BEGIN GENERATED DISTRIBUTION SOURCES
SOURCE_CDN_BASE='https://cdn.jsdelivr.net/gh/mythic3011/rules@main'
SOURCE_GITHUB_RAW_BASE='https://raw.githubusercontent.com/mythic3011/rules/refs/heads/main'
SOURCE_GUARD_PATH='dist/openclash-guard.sh'
SOURCE_GUARD_MANIFEST='dist/manifest.json'
SOURCE_GUARD_CHECKSUM='dist/openclash-guard.sha256'
SOURCE_GUARD_SIGNATURE='dist/openclash-guard.sh.sig'
SOURCE_GUARD_PUBLIC_KEY='untrusted comment: rules release signing 2026-11-23
RWQY0Y5Xcgo1nqOGFWAAHLjWO0g/usQsB6rM688U3OwARuDL40183UBF'
# END GENERATED DISTRIBUTION SOURCES

usage() {
  cat <<'EOF'
Usage: install.sh [--source auto|github-raw|jsdelivr] [--base-url URL] [--output PATH | --install]
       install.sh --profile ID [--source auto|github-raw|jsdelivr] [--base-url URL] [--output PATH | --install]
       install.sh --health-check
       install.sh --uninstall [--yes] [--purge-rules]
Profiles: ai-balanced (default relaxed) | ai-strict (fail-closed)
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --profile) PROFILE=${2:?missing profile}; PROFILE_MODE=1; shift 2 ;;
    --source) SOURCE=${2:?missing source}; shift 2 ;;
    --base-url) BASE_URL=${2:?missing base URL}; shift 2 ;;
    --output) TARGET=${2:?missing output path}; shift 2 ;;
    --install) INSTALL=1; shift ;;
    --health-check) HEALTH_CHECK=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    --purge-rules) PURGE_RULES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ $((INSTALL + HEALTH_CHECK + UNINSTALL)) -le 1 ] || { echo "--install, --health-check, and --uninstall are mutually exclusive" >&2; exit 2; }
[ "$PURGE_RULES" -eq 0 ] || [ "$UNINSTALL" -eq 1 ] || { echo "--purge-rules requires --uninstall" >&2; exit 2; }
if { [ "$HEALTH_CHECK" -eq 1 ] || [ "$UNINSTALL" -eq 1 ]; } && [ "$PROFILE_MODE" -eq 1 ]; then
  echo "--profile cannot be combined with Guard lifecycle operations" >&2; exit 2
fi

if [ "$HEALTH_CHECK" -eq 1 ] || [ "$UNINSTALL" -eq 1 ]; then
  GUARD_BIN=${OPENCLASH_GUARD_BIN:-/usr/bin/openclash-guard}
  [ -x "$GUARD_BIN" ] || { echo "installed OpenClash Guard not found: $GUARD_BIN" >&2; exit 1; }
  [ "$HEALTH_CHECK" -eq 1 ] && exec "$GUARD_BIN" health-check
  set -- uninstall
  [ "$ASSUME_YES" -eq 1 ] && set -- "$@" --yes
  [ "$PURGE_RULES" -eq 1 ] && set -- "$@" --purge-rules
  exec "$GUARD_BIN" "$@"
fi

if [ "$PROFILE_MODE" -eq 1 ]; then
  case "$PROFILE" in
    ai-balanced) PATH_PART="cfg/yaml/Custom_Clash_AI.yaml" ;;
    ai-strict) PATH_PART="cfg/yaml/Custom_Clash_AI_Strict.yaml" ;;
    *) echo "unsupported OpenClash profile: $PROFILE" >&2; exit 2 ;;
  esac
else PATH_PART="$SOURCE_GUARD_PATH"; fi

source_base() {
  if [ "$1" = override ]; then printf '%s\n' "${BASE_URL%/}"
  elif [ "$1" = jsdelivr ]; then printf '%s\n' "$SOURCE_CDN_BASE"
  elif [ "$1" = github-raw ]; then printf '%s\n' "$SOURCE_GITHUB_RAW_BASE"
  else return 1; fi
}

case "$SOURCE" in
  auto) SOURCES="github-raw jsdelivr" ;;
  jsdelivr|github-raw) SOURCES="$SOURCE" ;;
  *) echo "unsupported distribution source: $SOURCE" >&2; exit 2 ;;
esac

if [ -n "$BASE_URL" ]; then
  case "$BASE_URL" in https://*@*|https://*..*) echo "Invalid --base-url: $BASE_URL" >&2; exit 1 ;; https://*) ;; *) echo "Invalid --base-url (must use https://): $BASE_URL" >&2; exit 1 ;; esac
  printf '%s' "$BASE_URL" | LC_ALL=C grep -q '[[:space:][:cntrl:]]' && { echo "Invalid --base-url (whitespace/control characters not allowed)" >&2; exit 1; }
  SOURCES="override"
fi

fetch_url() {
  case "$1" in https://*) ;; *) echo "Refusing non-HTTPS URL: $1" >&2; return 1 ;; esac
  if command -v curl >/dev/null 2>&1; then curl -fL --retry 2 --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 15 --max-time 60 --max-redirs 3 -o "$2" -- "$1"
  elif command -v wget >/dev/null 2>&1; then wget --help 2>&1 | grep -q -- '--https-only' && wget --https-only --secure-protocol=TLSv1_2 --max-redirect=3 --timeout=30 -O "$2" -- "$1" || wget -O "$2" -- "$1"
  else echo "curl or wget is required" >&2; return 1; fi
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" | awk '{print $NF}'
  else echo "sha256sum, shasum, or openssl is required" >&2; return 1; fi
}

if [ "$INSTALL" -eq 1 ] && [ "$PROFILE_MODE" -eq 1 ]; then TARGET="/etc/openclash/config/mythic3011-${PROFILE}.yaml"
elif [ "$INSTALL" -eq 1 ]; then TARGET="/usr/bin/openclash-guard"; fi
[ -n "$TARGET" ] || { printf '%s/%s\n' "$(source_base "${SOURCES%% *}")" "$PATH_PART"; exit 0; }

mkdir -p "$(dirname "$TARGET")"
WORK=$(mktemp -d "$(dirname "$TARGET")/.guard-download.XXXXXX")
TMP="$WORK/bundle"
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' INT TERM
if [ "$PROFILE_MODE" -eq 0 ]; then
  command -v usign >/dev/null 2>&1 || { echo "usign is required for release verification" >&2; exit 1; }
  printf '%s\n' "$SOURCE_GUARD_PUBLIC_KEY" > "$WORK/release.pub"
fi

downloaded=0
for source in $SOURCES; do
  base="$(source_base "$source")"
  fetch_url "$base/$PATH_PART" "$TMP" && [ -s "$TMP" ] || continue
  if [ "$PROFILE_MODE" -eq 0 ]; then
    fetch_url "$base/$SOURCE_GUARD_CHECKSUM" "$TMP.sha256" && [ -s "$TMP.sha256" ] || continue
    fetch_url "$base/$SOURCE_GUARD_MANIFEST" "$TMP.manifest" && [ -s "$TMP.manifest" ] || continue
    fetch_url "$base/$SOURCE_GUARD_SIGNATURE" "$WORK/bundle.sig" && usign -V -q -m "$TMP" -p "$WORK/release.pub" -x "$WORK/bundle.sig" || continue
    expected_sha="$(awk 'NF{print $1;exit}' "$TMP.sha256")"
    actual_sha="$(sha256_file "$TMP")" && [ "${#actual_sha}" -eq 64 ] && [ "$actual_sha" = "$expected_sha" ] || continue
    manifest_sha="$(sed -n 's/.*"sha256"[[:space:]]*:[[:space:]]*"\([0-9a-fA-F]*\)".*/\1/p' "$TMP.manifest" | head -n 1 | tr 'A-F' 'a-f')"
    [ "${#manifest_sha}" -eq 64 ] && [ "$manifest_sha" = "$actual_sha" ] || continue
    awk 'NR==1 && substr($0,1,2)!="#!"{bad=1} /^#!\/bin\/sh$/{sb++} /^main "\$@"$/{mp++} END{exit (bad||sb!=1||mp!=1)}' "$TMP" && /bin/sh -n "$TMP" || continue
  fi
  downloaded=1; break
done
[ "$downloaded" -eq 1 ] || { echo "all configured distribution sources failed; preserving existing target" >&2; exit 1; }
[ -s "$TARGET" ] && ! cp -p "$TARGET" "${TARGET}.bak" && { echo "Failed to create backup ${TARGET}.bak; aborting overwrite" >&2; exit 1; } || :
[ "$PROFILE_MODE" -eq 0 ] && chmod 0755 "$TMP"
if ! mv "$TMP" "$TARGET"; then
  [ -s "${TARGET}.bak" ] && [ ! -e "$TARGET" ] && cp -p "${TARGET}.bak" "$TARGET" >/dev/null 2>&1 || true
  exit 1
fi
rm -rf "$WORK"; trap - EXIT INT TERM
[ "$PROFILE_MODE" -eq 1 ] && label="$PROFILE" || label="openclash-guard"
printf 'Downloaded %s -> %s\n' "$label" "$TARGET"
if [ "$INSTALL" -eq 1 ] && [ "$PROFILE_MODE" -eq 0 ]; then
  [ "$ASSUME_YES" -eq 1 ] && "$TARGET" install --yes || "$TARGET" install
elif [ "$INSTALL" -eq 1 ]; then
  printf 'Next: select %s in OpenClash, validate it, then activate it.\n' "$TARGET"
fi
