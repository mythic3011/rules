from __future__ import annotations

import os
import json
from pathlib import Path
import shutil
import socket
import socketserver
import ssl
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.request

import yaml

ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(os.environ.get("MIHOMO_BIN") and shutil.which("openssl"),
                     "set MIHOMO_BIN and install openssl for the local TLS regression")
class ProviderTlsRuntimeTests(unittest.TestCase):
    def test_generated_provider_verifies_certificates_unless_node_explicitly_opts_out(self) -> None:
        with tempfile.TemporaryDirectory(prefix="provider-tls-") as directory:
            base = Path(directory)
            subprocess.run([
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(base / "key.pem"), "-out", str(base / "cert.pem"),
                "-days", "1", "-subj", "/CN=localhost",
            ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(base / "cert.pem", base / "key.pem")
            provider = yaml.safe_load((ROOT / "cfg/yaml/Custom_Clash_AI.yaml").read_text())["proxy-providers"]["provider1"]
            cases = [
                ("published-default", provider.get("override", {}), False, False),
                ("old-forced-bypass", {**provider.get("override", {}), "skip-cert-verify": True}, False, True),
                ("explicit-node-opt-out", provider.get("override", {}), True, True),
            ]
            for label, override, opt_out, expected in cases:
                with self.subTest(case=label):
                    received = threading.Event()
                    rejected = threading.Event()

                    class Handler(socketserver.BaseRequestHandler):
                        def handle(self):
                            self.request.settimeout(3)
                            try:
                                with context.wrap_socket(self.request, server_side=True) as connection:
                                    if connection.recv(4096):
                                        received.set()
                            except ssl.SSLError:
                                rejected.set()
                            except OSError:
                                pass

                    class Server(socketserver.ThreadingTCPServer):
                        daemon_threads = True

                    with Server(("127.0.0.1", 0), Handler) as server:
                        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
                        thread.start()
                        try:
                            node = {"name": "test", "type": "trojan", "server": "127.0.0.1",
                                    "port": server.server_address[1], "password": "test-only-trojan-credential", "sni": "localhost"}
                            if opt_out:
                                node["skip-cert-verify"] = True
                            (base / "provider.yaml").write_text(yaml.safe_dump({"proxies": [node]}))
                            with socket.socket() as reserve:
                                reserve.bind(("127.0.0.1", 0))
                                port = reserve.getsockname()[1]
                            with socket.socket() as reserve:
                                reserve.bind(("127.0.0.1", 0))
                                controller_port = reserve.getsockname()[1]
                            config = {
                                "mixed-port": port, "bind-address": "127.0.0.1", "mode": "rule",
                                "external-controller": f"127.0.0.1:{controller_port}",
                                "log-level": "debug", "proxy-providers": {"provider1": {
                                    "type": "file", "path": str(base / "provider.yaml"), "override": override,
                                }},
                                "proxy-groups": [{"name": "Test", "type": "select", "use": ["provider1"]}],
                                "rules": ["MATCH,Test"],
                            }
                            (base / "config.yaml").write_text(yaml.safe_dump(config))
                            log_path = base / "core.log"
                            with log_path.open("w") as log:
                                process = subprocess.Popen([os.environ["MIHOMO_BIN"], "-d", str(base),
                                                            "-f", str(base / "config.yaml")], stdout=log, stderr=log)
                                try:
                                    deadline = time.monotonic() + 5
                                    # The mixed listener opens before file providers finish loading.
                                    # Wait for the actual node, rather than racing a placeholder route.
                                    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                                    while True:
                                        self.assertIsNone(process.poll(), log_path.read_text())
                                        try:
                                            with opener.open(
                                                f"http://127.0.0.1:{controller_port}/providers/proxies/provider1", timeout=1
                                            ) as response:
                                                ready = any(node.get("name") == "test"
                                                            for node in json.load(response).get("proxies", []))
                                            if ready:
                                                break
                                        except OSError:
                                            pass
                                        self.assertLess(time.monotonic(), deadline, log_path.read_text())
                                        time.sleep(0.02)
                                    while True:
                                        self.assertIsNone(process.poll(), log_path.read_text())
                                        try:
                                            client = socket.create_connection(("127.0.0.1", port), timeout=1)
                                            break
                                        except OSError:
                                            self.assertLess(time.monotonic(), deadline, log_path.read_text())
                                            time.sleep(0.02)
                                    with client:
                                        client.settimeout(2)
                                        client.sendall(b"CONNECT 192.0.2.1:80 HTTP/1.1\r\nHost: 192.0.2.1:80\r\n\r\n")
                                        self.assertIn(b"200", client.recv(4096), log_path.read_text())
                                        client.sendall(b"GET / HTTP/1.0\r\n\r\n")
                                        deadline = time.monotonic() + 5
                                        while not received.is_set() and not rejected.is_set():
                                            self.assertLess(time.monotonic(), deadline, log_path.read_text())
                                            time.sleep(0.02)
                                    self.assertEqual(received.is_set(), expected, log_path.read_text())
                                    if not expected:
                                        self.assertTrue(rejected.is_set(), log_path.read_text())
                                        self.assertIn("certificate", log_path.read_text())
                                finally:
                                    process.terminate()
                                    process.wait(timeout=5)
                        finally:
                            server.shutdown()
                            thread.join(timeout=5)


if __name__ == "__main__":
    unittest.main()
