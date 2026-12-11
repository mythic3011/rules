#!/bin/sh
arch=$(uname -m)
if [ "$arch" != "x86_64" ]; then
    case "$arch" in
        i386|i686) r=386 ;; aarch64|arm64) r=arm64 ;; armv7l|armv7) r=armv7 ;;
        armv6l|armv6) r=armv6 ;; armv5tel|armv5) r=armv5 ;; mips64el) r=mips64le ;;
        mips) grep -q 'FPU.*yes' /proc/cpuinfo 2>/dev/null && hf=hardfloat || hf=softfloat; r="mips-$hf" ;;
        mipsel) grep -q 'FPU.*yes' /proc/cpuinfo 2>/dev/null && hf=hardfloat || hf=softfloat; r="mipsle-$hf" ;;
        loongarch64) r="loong64-$(awk 'BEGIN{split("'"$(uname -r)"'",v,".");print (v[1]+0>5||(v[1]+0==5&&v[2]+0>=19))?"abi2":"abi1"}')" ;;
        *) r=$arch ;;
    esac
    echo "linux-$r"
    exit 0
fi
awk -F: '/^flags[[:space:]]*:/ {
    s = " " $2 " "; gsub(/\t/, " ", s)
    if (s ~ / avx512f /) { print "linux-amd64-v4"; exit }
    if (s ~ / avx / && s ~ / avx2 / && s ~ / bmi1 / && s ~ / bmi2 /) { print "linux-amd64-v3"; exit }
    if (s ~ / sse4_2 / && s ~ / sse4_1 / && s ~ / ssse3 / && s ~ / sse3 / && s ~ / popcnt /) { print "linux-amd64-v2"; exit }
    print "linux-amd64-v1"; found=1; exit
} END { if (!found) print "linux-amd64-v1" }' /proc/cpuinfo 2>/dev/null || echo "linux-amd64-v1"
