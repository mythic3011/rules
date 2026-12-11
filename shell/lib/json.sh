#!/bin/sh
# Restricted JSON get/keys/list + zero-fork string escape.
# Prefix: json_
set -eu

_JSON_FLAT_PATH=
_JSON_FLAT_DATA=
_JSON_FLAT_PATH2=
_JSON_FLAT_DATA2=
_JSON_LF='
'
_JSON_CR=$(printf '\r')
_JSON_TAB=$(printf '\t')

_json_normalize_path() {
    _json_np=${1:-}
    case $_json_np in
        \$.*) _json_np=${_json_np#\$.} ;;
        @.*) _json_np=${_json_np#@.} ;;
        .*) _json_np=${_json_np#.} ;;
    esac
    case $_json_np in *\[[0-9]*\]*)
        _json_np_out=
        while :; do
            case $_json_np in
                *\[[0-9]*\]*)
                    _json_np_h=${_json_np%%\[[0-9]*\]*}
                    _json_np_t=${_json_np#*"$_json_np_h["}
                    _json_np_i=${_json_np_t%%\]*}
                    _json_np=${_json_np_t#*\]}
                    case $_json_np_i in
                        ''|*[!0-9]*) _json_np_out="${_json_np_out}${_json_np_h}[${_json_np_i}]" ;;
                        *) _json_np_out="${_json_np_out}${_json_np_h}.${_json_np_i}" ;;
                    esac
                    ;;
                *) _json_np="${_json_np_out}${_json_np}"; break ;;
            esac
        done
    ;; esac
    printf '%s\n' "$_json_np"
}

_json_require_file() {
    [ -n "${1:-}" ] && [ -f "$1" ] && return 0
    printf '%s\n' "json: not a file: ${1:-}" >&2
    return 1
}

_json_flatten_awk() {
    awk '
        { chunks[++nchunks] = $0 "\n" }
        function join_chunks(    c, nc, i) {
            if (!nchunks) return ""
            c = nchunks
            while (c > 1) {
                nc = 0
                for (i = 1; i <= c; i += 2) chunks[++nc] = (i < c) ? chunks[i] chunks[i + 1] : chunks[i]
                c = nc
            }
            return chunks[1]
        }
        function peek() { return substr(src, pos, 1) }
        function skip(    c) {
            while (pos <= n && ((c = substr(src, pos, 1)) == " " || c == "\t" || c == "\n" || c == "\r")) pos++
        }
        function fail(msg) { printf "json: %s\n", msg > "/dev/stderr"; exit 2 }
        function emit(p, v) {
            if (p ~ /[[:cntrl:]]/ || v ~ /[[:cntrl:]]/) fail("control characters are unsupported")
            if (p != "") print p "\t" v
        }
        function parse_string(    c, out, s, hex) {
            if (peek() != "\"") fail("expected string")
            pos++; out = ""; s = pos
            while (pos <= n) {
                c = substr(src, pos, 1)
                if (c == "\"") { if (pos > s) out = out substr(src, s, pos - s); pos++; return out }
                if (c == "\\") {
                    if (pos > s) out = out substr(src, s, pos - s)
                    pos++
                    if (pos > n) fail("unterminated string")
                    c = substr(src, pos, 1); pos++
                    if (c == "n") out = out "\n"; else if (c == "t") out = out "\t"
                    else if (c == "r") out = out "\r"; else if (c == "b") out = out "\b"
                    else if (c == "f") out = out "\f"
                    else if (c == "u") {
                        hex = substr(src, pos, 4)
                        if (hex !~ /^[0-9A-Fa-f]{4}$/) fail("invalid unicode escape")
                        if (tolower(hex) ~ /^00([01][0-9a-f]|7f|[89][0-9a-f])$/) fail("control characters are unsupported")
                        out = out "\\u" hex; pos += 4
                    } else out = out c
                    s = pos; continue
                }
                if (c ~ /[[:cntrl:]]/) fail("unescaped control character in string")
                pos++
            }
            fail("unterminated string")
        }
        function parse_literal(    s, raw) {
            s = pos
            while (pos <= n && substr(src, pos, 1) ~ /[0-9A-Za-z.+-]/) pos++
            raw = substr(src, s, pos - s)
            if (raw == "") fail("expected value")
            return raw
        }
        function parse_object(p,    k, c) {
            if (peek() != "{") fail("expected object")
            pos++; skip()
            if (peek() == "}") { pos++; if (p != "") emit(p, "{}"); return }
            while (pos <= n) {
                skip(); k = parse_string(); skip()
                if (peek() != ":") fail("expected colon")
                pos++; skip()
                parse_value((p == "" ? k : p "." k)); skip(); c = peek()
                if (c == ",") { pos++; continue }
                if (c == "}") { pos++; return }
                fail("expected comma or }")
            }
            fail("unterminated object")
        }
        function parse_array(p,    i, c) {
            if (peek() != "[") fail("expected array")
            pos++; skip(); i = 0
            if (peek() == "]") { pos++; if (p != "") emit(p, "[]"); return }
            while (pos <= n) {
                skip(); parse_value(p "." i); i++; skip(); c = peek()
                if (c == ",") { pos++; continue }
                if (c == "]") { pos++; return }
                fail("expected comma or ]")
            }
            fail("unterminated array")
        }
        function parse_value(p,    c) {
            skip(); c = peek()
            if (c == "{") parse_object(p)
            else if (c == "[") parse_array(p)
            else if (c == "\"") emit(p, parse_string())
            else emit(p, parse_literal())
        }
        END {
            src = join_chunks(); n = length(src); pos = 1; skip()
            if (pos > n) fail("empty JSON")
            parse_value(""); skip()
            if (pos <= n && peek() != "") fail("trailing JSON content")
        }
    ' "$1"
}

json_cache_clear() {
    _JSON_FLAT_PATH=
    _JSON_FLAT_DATA=
    _JSON_FLAT_PATH2=
    _JSON_FLAT_DATA2=
}

json_load() {
    _json_require_file "${1:-}" || return $?
    [ "$1" = "$_JSON_FLAT_PATH" ] && [ -n "$_JSON_FLAT_DATA" ] && return 0
    if [ "$1" = "$_JSON_FLAT_PATH2" ] && [ -n "$_JSON_FLAT_DATA2" ]; then
        _json_t=$_JSON_FLAT_PATH; _JSON_FLAT_PATH=$_JSON_FLAT_PATH2; _JSON_FLAT_PATH2=$_json_t
        _json_t=$_JSON_FLAT_DATA; _JSON_FLAT_DATA=$_JSON_FLAT_DATA2; _JSON_FLAT_DATA2=$_json_t
        return 0
    fi
    _json_new=$(_json_flatten_awk "$1") || { _JSON_FLAT_PATH=; _JSON_FLAT_DATA=; return 1; }
    if [ -n "$_JSON_FLAT_PATH" ] && [ -n "$_JSON_FLAT_DATA" ]; then
        _JSON_FLAT_PATH2=$_JSON_FLAT_PATH; _JSON_FLAT_DATA2=$_JSON_FLAT_DATA
    fi
    _JSON_FLAT_PATH=$1; _JSON_FLAT_DATA=$_json_new
}

json_escape() {
    _json_es=${1-}
    case $_json_es in
        *[!A-Za-z0-9_./:@+=,-]*) ;;
        *) printf '"%s"' "$_json_es"; return 0 ;;
    esac
    printf '%s\n' "$_json_es" | awk '
        { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\r/, "\\r"); gsub(/\t/, "\\t")
          s = (NR > 1 ? s "\\n" : "") $0 }
        END { printf "\"%s\"", s }
    '
}

json_get() {
    _json_jg_file=${1:-}; _json_jg_path=${2:-}
    _json_require_file "$_json_jg_file" || return $?
    [ -n "$_json_jg_path" ] || { printf '%s\n' "json_get: missing path" >&2; return 2; }
    _json_jg_path=$(_json_normalize_path "$_json_jg_path")
    if [ -z "${JSON_FORCE_AWK:-}" ] && command -v jsonfilter >/dev/null 2>&1; then
        case $_json_jg_path in ''|.*|*[!A-Za-z0-9._]*) ;; *)
            _json_jg_out=$(jsonfilter -i "$_json_jg_file" -e "@.$_json_jg_path" 2>/dev/null) || _json_jg_out=
            if [ -n "$_json_jg_out" ]; then
                case $_json_jg_out in
                    *"$_JSON_LF"*|*"$_JSON_CR"*|*"$_JSON_TAB"*) printf '%s\n' "json: control characters are unsupported" >&2; return 2 ;;
                esac
                awk 'BEGIN { if (ARGV[1] ~ /[[:cntrl:]]/) exit 2 }' "$_json_jg_out" || {
                    printf '%s\n' "json: control characters are unsupported" >&2; return 2
                }
                printf '%s\n' "$_json_jg_out"
                return 0
            fi
        ;; esac
    fi
    json_load "$_json_jg_file" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v q="$_json_jg_path" '
        $1 == q { sub(/^[^\t]*\t/, ""); print; found = 1; exit 0 }
        END { if (!found) exit 1 }
    '
}

json_has() {
    _json_jh_file=${1:-}; _json_jh_path=${2:-}
    _json_require_file "$_json_jh_file" || return $?
    [ -n "$_json_jh_path" ] || return 2
    _json_jh_path=$(_json_normalize_path "$_json_jh_path")
    json_load "$_json_jh_file" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v q="$_json_jh_path" '
        $1 == q || index($1, q ".") == 1 { found = 1; exit 0 }
        END { if (!found) exit 1 }
    '
}

json_keys() {
    _json_require_file "${1:-}" || return $?
    _json_jk_path=$(_json_normalize_path "${2:-}")
    json_load "$1" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v p="$_json_jk_path" '{
        if (p == "") rest = $1
        else if ($1 != p && index($1, p ".") == 1) rest = substr($1, length(p) + 2)
        else next
        split(rest, parts, ".")
        if (parts[1] != "" && !seen[parts[1]]++) print parts[1]
    }'
}

json_list() {
    _json_jl_file=${1:-}; _json_jl_path=${2:-}
    _json_require_file "$_json_jl_file" || return $?
    [ -n "$_json_jl_path" ] || { printf '%s\n' "json_list: missing path" >&2; return 2; }
    _json_jl_path=$(_json_normalize_path "$_json_jl_path")
    json_load "$_json_jl_file" || return $?
    printf '%s\n' "$_JSON_FLAT_DATA" | awk -F '\t' -v p="$_json_jl_path" '
        $1 == p && $2 == "[]" { empty = 1; next }
        {
            prefix = p "."
            if (index($1, prefix) != 1) next
            rest = substr($1, length(prefix) + 1)
            if (rest ~ /^[0-9]+$/) {
                val = $0; sub(/^[^\t]*\t/, "", val)
                idx = rest + 0; items[idx] = val
                if (idx > max) max = idx
                found = 1
            }
        }
        END {
            if (empty && !found) exit 0
            if (!found) exit 1
            for (i = 0; i <= max; i++) if (i in items) print items[i]
        }
    '
}
