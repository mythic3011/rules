from __future__ import annotations

import ipaddress
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GAMING = ROOT / "shell/apps/openclash-guard/gaming.sh"


class GamingCidrMatchingTests(unittest.TestCase):
    def run_cases(self, cases: list[tuple[str, str, bool]]) -> None:
        # One shell invocation exercises the production matcher, not a translation.
        script = r'''
set -eu
. "$1"
_GUARD_POLICY_FILE=unused
json_list() { printf '%s\n' "$networks"; }
while IFS='|' read -r networks destination expected; do
    actual=0
    if _guard_game_dest_ok "$destination"; then actual=1; fi
    if [ "$actual" != "$expected" ]; then
        printf 'networks=%s destination=%s expected=%s actual=%s\n' "$networks" "$destination" "$expected" "$actual" >&2
        exit 1
    fi
done
'''
        data = "".join(f"{network}|{address}|{int(expected)}\n" for network, address, expected in cases)
        result = subprocess.run(["/bin/sh", "-c", script, "test", str(GAMING)],
                                input=data, capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_all_ipv4_prefix_lengths_match_ipaddress(self) -> None:
        cases = []
        for prefix in range(33):
            # Include host bits in the policy spelling, as permitted by validation.
            spec = f"203.0.113.165/{prefix}"
            network = ipaddress.ip_network(spec, strict=False)
            low, high = int(network.network_address), int(network.broadcast_address)
            addresses = {0, 2**32 - 1, low, high, (low + high) // 2}
            addresses.update(n for n in (low - 1, low + 1, high - 1, high + 1) if 0 <= n < 2**32)
            for number in sorted(addresses):
                address = ipaddress.IPv4Address(number)
                cases.append((spec, str(address), address in network))
        self.run_cases(cases)

    def test_bare_hosts_multiple_networks_and_unrestricted_scope(self) -> None:
        self.run_cases([
            ("203.0.113.129", "203.0.113.129", True),
            ("203.0.113.129", "203.0.113.128", False),
            ("198.51.100.0/24 203.0.113.128/25", "203.0.113.255", True),
            ("198.51.100.0/24 203.0.113.128/25", "203.0.113.127", False),
            ("", "", True),
        ])

    def test_invalid_addresses_or_networks_fail_closed(self) -> None:
        invalid_networks = ["bad", "203.0.113.0/33", "203.0.113.0/-1", "203.0.113.0/",
                            "203.0.113.0/24/1", "999.0.0.0/24", "1.2.3/24",
                            "0.0.0.0/0 invalid", "203.0.113.0/24;flush"]
        cases = [(network, "203.0.113.129", False) for network in invalid_networks]
        cases.extend(("0.0.0.0/0", address, False) for address in
                     ("", "1.2.3", "256.0.0.1", "::1", "203.0.113.129/32", "1.2.3.4;flush"))
        self.run_cases(cases)

    def test_scope_read_failure_cannot_become_unrestricted_gaming(self) -> None:
        script = r'''
set -eu
. "$1"
_GUARD_POLICY_FILE=unused
_GUARD_GAME_ENABLED=1
_GUARD_OC_HEALTHY=1
json_has() { return 0; }
json_list() {
    case "$2" in
        gaming.udpSourcePorts) printf '%s\n' 3074 ;;
        gaming.udpDestinationPorts) printf '%s\n' 27015 ;;
        gaming.destinationCidrs) return 1 ;;
        *) return 1 ;;
    esac
}
guard_policy_port_in_list() { return 1; }
guard_game_src_ips() { printf '%s\n' 10.0.0.11; }
if _guard_game_dest_ok 203.0.113.129; then exit 10; fi
if guard_game_flow_eligible udp 3074 9999 10.0.0.11 203.0.113.129; then exit 11; fi
'''
        result = subprocess.run(["/bin/sh", "-c", script, "test", str(GAMING)],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
