#!/bin/sh
# Custom_OpenClash_Rules — Verified OpenClash Dev Updater
REPO_API_URL="https://api.github.com/repos/vernesong/OpenClash/contents/dev?ref=package"
RAW_FILE_PREFIX="https://testingcf.jsdelivr.net/gh/vernesong/OpenClash@refs/heads/package/dev"
GITHUB_HOSTS_URL="https://raw.hellogithub.com/hosts"
WORK_DIR="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT INT TERM
GITHUB_HOSTS_CACHE="${WORK_DIR}/github_hosts.txt"
API_GITHUB_IP="" GITHUB_COM_IP=""

die() { printf '[!] %s\n' "$*" >&2; exit 1; }
log() { printf '[i] %s\n' "$*"; }

compute_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print tolower($1)}'
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print tolower($1)}'
    elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" | awk '{print tolower($NF)}'
    else return 1; fi
}

validate_sha256_env() {
    [ -n "$2" ] || die "Missing required $1 (64-hex SHA-256)."
    norm="$(printf '%s' "$2" | tr 'A-F' 'a-f')"
    printf '%s\n' "$norm" | LC_ALL=C grep -qE '^[0-9a-f]{64}$' || die "Invalid $1 format."
    printf '%s' "$norm"
}

is_valid_ipv4() {
    printf '%s\n' "$1" | LC_ALL=C awk -F. 'NF!=4{exit 1} {for(i=1;i<=4;i++) if($i!~/^[0-9]+$/||length($i)>3||$i+0>255) exit 1}'
}

fetch_https() {
    curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 15 --max-time "${3:-60}" ${4:-} -o "$2" -- "$1"
}

detect_arch() {
    arch="$(uname -m)"
    case "$arch" in
        x86_64)
            flags=" $(awk -F: '/^flags[[:space:]]*:/{gsub(/\t/," ",$2);print $2;exit}' /proc/cpuinfo 2>/dev/null) "
            case "$flags" in *" avx512f "*) echo linux-amd64-v4; return ;; esac
            for f in avx avx2 bmi1 bmi2; do case "$flags" in *" $f "*) ;; *) break ;; esac; [ "$f" = bmi2 ] && { echo linux-amd64-v3; return; }; done
            for f in sse4_2 sse4_1 ssse3 sse3 popcnt; do case "$flags" in *" $f "*) ;; *) echo linux-amd64-v1; return ;; esac; done
            echo linux-amd64-v2
            ;;
        i386|i686) echo linux-386 ;;
        aarch64|arm64) echo linux-arm64 ;;
        armv7l|armv7) echo linux-armv7 ;;
        armv6l|armv6) echo linux-armv6 ;;
        armv5tel|armv5) echo linux-armv5 ;;
        mips64) echo linux-mips64 ;;
        mips64el) echo linux-mips64le ;;
        mips|mipsel) grep -q 'FPU.*yes' /proc/cpuinfo 2>/dev/null && hf=hardfloat || hf=softfloat; echo "linux-${arch%el}${arch#mips}-$hf" | sed 's/^linux-mipsel/linux-mipsle/' ;;
        loongarch64) awk 'BEGIN{split("'"$(uname -r)"'",v,"."); print "linux-loong64-" ((v[1]+0>5||(v[1]+0==5&&v[2]+0>=19))?"abi2":"abi1")}' ;;
        *) echo "linux-$arch" ;;
    esac
}

log "Starting OpenClash Dev updater..."
if command -v opkg >/dev/null 2>&1; then PKG_MGR=opkg EXT=ipk
elif command -v apk >/dev/null 2>&1; then PKG_MGR=apk EXT=apk
else die "No supported package manager (opkg/apk) found."; fi

FIREWALL_TYPE=""
if command -v fw4 >/dev/null 2>&1 || command -v nft >/dev/null 2>&1; then FIREWALL_TYPE=nftables
elif command -v fw3 >/dev/null 2>&1 || command -v iptables >/dev/null 2>&1; then FIREWALL_TYPE=iptables; fi

if [ -n "$FIREWALL_TYPE" ]; then
    [ "$FIREWALL_TYPE" = nftables ] && EXTRA_PKGS="kmod-nft-tproxy" || EXTRA_PKGS="iptables ipset iptables-mod-tproxy iptables-mod-extra"
    DEPS="bash dnsmasq-full curl ca-bundle ip-full ruby ruby-yaml kmod-tun kmod-inet-diag unzip luci-compat luci luci-base $EXTRA_PKGS"
    if [ "$PKG_MGR" = opkg ]; then
        sed -e 's,https://downloads.immortalwrt.org,https://mirror.nju.edu.cn/immortalwrt,g' -e 's,https://mirrors.vsean.net/openwrt,https://mirror.nju.edu.cn/immortalwrt,g' -i.bak /etc/opkg/distfeeds.conf
        opkg install $DEPS
    else
        sed -e 's,https://downloads.immortalwrt.org,https://mirror.nju.edu.cn/immortalwrt,g' -e 's,https://mirrors.vsean.net/openwrt,https://mirror.nju.edu.cn/immortalwrt,g' -i.bak /etc/apk/repositories.d/distfeeds.list
        apk add $DEPS
    fi
fi

if fetch_https "$GITHUB_HOSTS_URL" "$GITHUB_HOSTS_CACHE" 20 2>/dev/null && [ -s "$GITHUB_HOSTS_CACHE" ]; then
    c_api=$(awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+[[:space:]]+api\.github\.com([[:space:]]|$)/{print $1;exit}' "$GITHUB_HOSTS_CACHE")
    c_gh=$(awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+[[:space:]]+github\.com([[:space:]]|$)/{print $1;exit}' "$GITHUB_HOSTS_CACHE")
    is_valid_ipv4 "${c_api:-}" && API_GITHUB_IP="$c_api"
    is_valid_ipv4 "${c_gh:-}" && GITHUB_COM_IP="$c_gh"
fi

EXPECTED_PKG_SHA256="$(validate_sha256_env OPENCLASH_PKG_SHA256 "${OPENCLASH_PKG_SHA256:-}")"
API_JSON="${WORK_DIR}/api.json"
if [ -n "$API_GITHUB_IP" ]; then
    curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 10 --max-time 30 --resolve "api.github.com:443:${API_GITHUB_IP}" -o "$API_JSON" "$REPO_API_URL" 2>/dev/null || \
        curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 10 --max-time 30 -o "$API_JSON" "$REPO_API_URL" 2>/dev/null
else
    curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 10 --max-time 30 -o "$API_JSON" "$REPO_API_URL" 2>/dev/null
fi
FILE_NAME="$(grep -oE '"name":\s*"[^\"]+\.'"$EXT"'"' "$API_JSON" 2>/dev/null | sed -E 's/.*"([^\"]+)".*/\1/' | head -n 1 || true)"
case "$FILE_NAME" in ''|*/*|*..*) die "No safe .$EXT package found." ;; esac
printf '%s' "$FILE_NAME" | LC_ALL=C grep -q '[[:space:][:cntrl:]]' && die "Invalid package filename."

TEMP_FILE="${WORK_DIR}/openclash.${EXT}"
JSDELIVR_URL="$RAW_FILE_PREFIX/$FILE_NAME"
GITHUB_RAW_URL="https://raw.githubusercontent.com/vernesong/OpenClash/package/dev/$FILE_NAME"
DL_OK=0
if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 600 --proto '=https' --proto-redir '=https' --tlsv1.2 -o "$TEMP_FILE" "$JSDELIVR_URL" && [ -s "$TEMP_FILE" ]; then
    DL_OK=1
elif [ -n "$GITHUB_COM_IP" ] && curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 600 --proto '=https' --proto-redir '=https' --tlsv1.2 --resolve "raw.githubusercontent.com:443:${GITHUB_COM_IP}" -o "$TEMP_FILE" "$GITHUB_RAW_URL" && [ -s "$TEMP_FILE" ]; then
    DL_OK=1
elif curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 600 --proto '=https' --proto-redir '=https' --tlsv1.2 -o "$TEMP_FILE" "$GITHUB_RAW_URL" && [ -s "$TEMP_FILE" ]; then
    DL_OK=1
fi
[ "$DL_OK" = 1 ] || die "Package download failed."
ACTUAL_PKG_SHA256="$(compute_sha256 "$TEMP_FILE")" || die "No SHA-256 tool found."
[ "$ACTUAL_PKG_SHA256" = "$EXPECTED_PKG_SHA256" ] || die "Package SHA-256 mismatch."
if [ "$PKG_MGR" = opkg ]; then opkg install --force-reinstall "$TEMP_FILE"; else apk add -q --force-overwrite --clean-protected "$TEMP_FILE"; fi || die "Package install failed."
rm -f "$TEMP_FILE"

CORE_VERSION="$(uci get openclash.config.core_version 2>/dev/null || true)"
if [ -z "$CORE_VERSION" ] || printf '%s' "$CORE_VERSION" | grep -qE '^linux-amd64'; then
    DETECTED_ARCH="$(detect_arch)"
    [ "$DETECTED_ARCH" != "$CORE_VERSION" ] && { uci set "openclash.config.core_version=$DETECTED_ARCH"; uci commit openclash; }
fi

uci set openclash.config.release_branch=dev
uci set openclash.config.github_address_mod='https://testingcf.jsdelivr.net/'
uci commit openclash
/usr/share/openclash/openclash_core.sh || die "Core update failed."

if [ "$(uci get openclash.config.core_type 2>/dev/null || true)" = Smart ]; then
    uci set openclash.config.auto_smart_switch='1'
    uci set openclash.config.lgbm_auto_update='1'
    uci commit openclash
    if [ "$(uci get openclash.config.smart_enable_lgbm 2>/dev/null || true)" = 1 ]; then
        AVAIL_KB="$(df /etc/openclash 2>/dev/null | awk 'NR==2{print $4}' || true)"
        [ -n "$AVAIL_KB" ] || AVAIL_KB="$(df / | awk 'NR==2{print $4}')"
        AVAIL_MB=$((AVAIL_KB / 1024))
        MODEL_FILENAME=""
        if [ "$AVAIL_MB" -gt 31 ]; then MODEL_FILENAME=Model-large.bin
        elif [ "$AVAIL_MB" -gt 14 ]; then MODEL_FILENAME=Model-middle.bin
        elif [ "$AVAIL_MB" -gt 5 ]; then MODEL_FILENAME=Model.bin
        else uci set openclash.config.smart_enable_lgbm='0'; uci commit openclash; fi
        if [ -n "$MODEL_FILENAME" ]; then
            DIRECT_URL="https://github.com/vernesong/mihomo/releases/download/LightGBM-Model/${MODEL_FILENAME}"
            uci set "openclash.config.lgbm_custom_url=$DIRECT_URL"
            uci commit openclash
            EXPECTED_MODEL_NORM_SHA256="$(validate_sha256_env EXPECTED_MODEL_SHA256 "${EXPECTED_MODEL_SHA256:-}")"
            TMP_MODEL="${WORK_DIR}/${MODEL_FILENAME}"
            mkdir -p /etc/openclash
            if [ -n "${LGBM_MIRROR_URL:-}" ]; then
                case "$LGBM_MIRROR_URL" in https://*@*|https://*..*) die "Invalid LGBM_MIRROR_URL." ;; https://*) ;; *) die "LGBM_MIRROR_URL must use https://." ;; esac
                printf '%s' "$LGBM_MIRROR_URL" | LC_ALL=C grep -q '[[:space:][:cntrl:]]' && die "Invalid LGBM_MIRROR_URL characters."
                MIRROR_URL="$LGBM_MIRROR_URL"
            else MIRROR_URL="$DIRECT_URL"; fi
            DL_OK=0 retry=0
            while [ "$retry" -lt 3 ]; do
                curl -sL --fail --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 1200 --proto '=https' --proto-redir '=https' --tlsv1.2 --http2 -o "$TMP_MODEL" "$MIRROR_URL"
                if [ $? -eq 0 ] && [ -s "$TMP_MODEL" ]; then
                    DL_OK=1; break
                fi
                rm -f "$TMP_MODEL"; retry=$((retry + 1)); [ "$retry" -lt 3 ] && sleep 2
            done
            if [ "$DL_OK" = 0 ] && [ -n "$GITHUB_COM_IP" ]; then
                curl -sL --fail --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 1200 --proto '=https' --proto-redir '=https' --tlsv1.2 --http2 --resolve "github.com:443:${GITHUB_COM_IP}" -o "$TMP_MODEL" "$DIRECT_URL"
                [ $? -eq 0 ] && [ -s "$TMP_MODEL" ] && DL_OK=1
            fi
            [ "$DL_OK" = 1 ] || { rm -f "$TMP_MODEL"; die "Model download failed."; }
            [ "$(compute_sha256 "$TMP_MODEL")" = "$EXPECTED_MODEL_NORM_SHA256" ] || { rm -f "$TMP_MODEL"; die "Model SHA-256 mismatch."; }
            mv -f "$TMP_MODEL" /etc/openclash/Model.bin && chmod 644 /etc/openclash/Model.bin
        fi
    fi
fi

for s in openclash_geoip.sh openclash_ipdb.sh openclash_geosite.sh openclash_geoasn.sh openclash_chnroute.sh openclash.sh; do
    "/usr/share/openclash/$s" || die "$s failed."
done
[ -f /etc/config/openclash-set ] && { sh /etc/config/openclash-set || die "openclash-set failed."; }

uci set openclash.config.enable='1'
uci commit openclash
/etc/init.d/openclash restart >/dev/null 2>&1 || true
WAIT=0
while [ "$WAIT" -lt 60 ]; do
    sleep 2; WAIT=$((WAIT + 2))
    ST="$(/etc/init.d/openclash status 2>/dev/null || true)"
    if ! printf '%s\n' "$ST" | grep -qiE '(not[[:space:]]+running|inactive|dead|failed|stopped)' && printf '%s\n' "$ST" | grep -qE '(^|[^[:alnum:]_-])running([^[:alnum:]_-]|$)'; then
        log "OpenClash started."; exit 0
    fi
    printf '%s\n' "$ST" | grep -qE '(inactive|dead|failed|stopped)' && die "OpenClash failed to start."
done
log "Done (startup status timed out after 60s)."
