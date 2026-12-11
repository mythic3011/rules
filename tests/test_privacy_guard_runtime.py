from __future__ import annotations

import http.server
import os
from pathlib import Path
import socket
import socketserver
import subprocess
import tempfile
import threading
import time
import unittest

import yaml


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(os.environ.get("MIHOMO_BIN"), "set MIHOMO_BIN for the local core regression")
class PrivacyGuardRuntimeTest(unittest.TestCase):
    def test_campus_tunnel_before_after_and_stun_rejection(self):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"tunnel-reached")

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 10443), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(thread.join, 5)
        self.addCleanup(server.shutdown)
        class DatagramHandler(socketserver.BaseRequestHandler):
            def handle(self):
                data, connection = self.request
                connection.sendto(data, self.client_address)

        udp_server = socketserver.ThreadingUDPServer(("127.0.0.1", server.server_port), DatagramHandler)
        udp_thread = threading.Thread(target=udp_server.serve_forever, daemon=True)
        udp_thread.start()
        self.addCleanup(udp_server.server_close)
        self.addCleanup(udp_thread.join, 5)
        self.addCleanup(udp_server.shutdown)
        provider = yaml.safe_load((ROOT / "rule/Privacy_Guard_Classical.yaml").read_text())
        hosts = (
            "puudstunnel.polyu.edu.hk", "stun1.example.org",
            "other.puudstunnel.polyu.edu.hk",
            "puudstunnel.polyu.edu.hk.example.org",
            "stunning.example.org", "ordinary.example.org",
        )
        other_server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        other_thread = threading.Thread(target=other_server.serve_forever, daemon=True)
        other_thread.start()
        self.addCleanup(other_server.server_close)
        self.addCleanup(other_thread.join, 5)
        self.addCleanup(other_server.shutdown)
        with tempfile.TemporaryDirectory(prefix="privacy-core-") as directory:
            base = Path(directory)
            for version in ("before", "after"):
                payload = provider["payload"]
                if version == "before":
                    payload = [
                        "DOMAIN-KEYWORD,stun" if rule.startswith("AND,") else rule
                        for rule in payload
                    ]
                (base / "privacy.yaml").write_text(yaml.safe_dump({"payload": payload}))
                with socket.socket() as reserve:
                    reserve.bind(("127.0.0.1", 0))
                    port = reserve.getsockname()[1]
                config = {
                    "mixed-port": port, "bind-address": "127.0.0.1", "mode": "rule", "log-level": "debug",
                    "hosts": dict.fromkeys(hosts, "127.0.0.1"),
                    "rule-providers": {"privacy": {
                        "type": "file", "behavior": "classical", "path": str(base / "privacy.yaml"),
                    }},
                    "rules": ["RULE-SET,privacy,REJECT", "MATCH,DIRECT"],
                }
                config_path = base / "config.yaml"
                config_path.write_text(yaml.safe_dump(config))
                log_path = base / "core.log"
                with log_path.open("w") as log:
                    process = subprocess.Popen(
                        [os.environ["MIHOMO_BIN"], "-d", directory, "-f", str(config_path)],
                        stdout=log, stderr=log,
                    )
                    try:
                        deadline = time.monotonic() + 5
                        while "Start initial provider privacy" not in log_path.read_text():
                            self.assertIsNone(process.poll(), log_path.read_text())
                            self.assertLess(time.monotonic(), deadline, log_path.read_text())
                            time.sleep(0.02)
                        # The startup message precedes completion of listener/provider setup.
                        # A successful control flow is the readiness barrier.
                        while not self.tunnel_reached(port, hosts[-1], server.server_port):
                            self.assertLess(time.monotonic(), deadline, log_path.read_text())
                            time.sleep(0.02)
                        for host in hosts:
                            with self.subTest(version=version, host=host):
                                reached = self.tunnel_reached(port, host, server.server_port)
                                allowed = host == hosts[-1] or (version == "after" and host == hosts[0])
                                self.assertEqual(reached, allowed,
                                                 log_path.read_text())
                        self.assertTrue(self.tunnel_reached(port, hosts[-1], other_server.server_port))
                        self.assertFalse(self.tunnel_reached(port, hosts[0], other_server.server_port))
                        self.assertTrue(self.udp_reached(port, hosts[-1], server.server_port))
                        self.assertFalse(self.udp_reached(port, hosts[0], server.server_port))
                    finally:
                        process.terminate()
                        process.wait(timeout=5)

    @staticmethod
    def udp_reached(proxy_port: int, host: str, target_port: int) -> bool:
        def read_exact(connection, size):
            result = b""
            while len(result) < size:
                chunk = connection.recv(size - len(result))
                if not chunk:
                    raise EOFError("truncated SOCKS response")
                result += chunk
            return result

        with socket.create_connection(("127.0.0.1", proxy_port), timeout=3) as control:
            control.sendall(bytes([5, 1, 0]))
            if read_exact(control, 2) != bytes([5, 0]):
                raise AssertionError("SOCKS authentication negotiation failed")
            control.sendall(bytes([5, 3, 0, 1]) + bytes(6))
            header = read_exact(control, 4)
            if header[:2] != bytes([5, 0]) or header[3] != 1:
                raise AssertionError("expected an IPv4 SOCKS UDP relay")
            relay = (socket.inet_ntoa(read_exact(control, 4)),
                     int.from_bytes(read_exact(control, 2), "big"))
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
                client.settimeout(0.5)
                encoded_host = host.encode("ascii")
                packet = bytes([0, 0, 0, 3, len(encoded_host)]) + encoded_host
                packet += target_port.to_bytes(2, "big") + b"udp-control"
                client.sendto(packet, relay)
                try:
                    return client.recv(4096).endswith(b"udp-control")
                except socket.timeout:
                    return False

    @staticmethod
    def tunnel_reached(proxy_port: int, host: str, target_port: int) -> bool:
        crlf = chr(13) + chr(10)
        with socket.create_connection(("127.0.0.1", proxy_port), timeout=3) as client:
            target = f"{host}:{target_port}"
            client.sendall(crlf.join([
                f"CONNECT {target} HTTP/1.1", f"Host: {target}", "", "",
            ]).encode())
            response = client.recv(4096)
            if b"200" not in response:
                return False
            try:
                client.sendall(crlf.join(["GET / HTTP/1.0", f"Host: {host}", "", ""]).encode())
                body = b""
                while chunk := client.recv(4096):
                    body += chunk
                return b"tunnel-reached" in body
            except OSError:
                return False
