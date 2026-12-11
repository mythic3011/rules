from __future__ import annotations

import http.server
import os
from pathlib import Path
import shlex
import shutil
import ssl
import subprocess
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[1]
UPDATER = ROOT / "setup/openclash/scripts/install_openclash_dev_update.sh"


@unittest.skipUnless(shutil.which("curl") and shutil.which("openssl"),
                     "curl and openssl are required for the updater TLS regression")
class UpdaterTlsRuntimeTests(unittest.TestCase):
    def test_model_downloads_authenticate_certificate_and_hostname(self):
        # Execute both real curl invocations, without running router installation.
        source = UPDATER.read_text().replace(chr(92) + "\n", " ")
        commands = [shlex.split(line.strip()) for line in source.splitlines()
                    if line.strip().startswith("curl ") and '"$TMP_MODEL"' in line]
        self.assertEqual(len(commands), 2, "review changed model-download entry points")
        with tempfile.TemporaryDirectory(prefix="updater-tls-") as directory:
            base = Path(directory)
            (base / "openssl.cnf").write_text(
                """[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=localhost
[ext]
subjectAltName=DNS:localhost
basicConstraints=critical,CA:TRUE
"""
            )
            subprocess.run([
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(base / "key.pem"), "-out", str(base / "cert.pem"),
                "-days", "1", "-config", str(base / "openssl.cnf"),
            ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(base / "cert.pem", base / "key.pem")
            payload = b"synthetic-model-data"
            requests = []
            plaintext_requests = []

            class PlainHandler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    plaintext_requests.append(self.path)
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(payload)

                def log_message(self, *_args):
                    pass

            plain = http.server.ThreadingHTTPServer(("127.0.0.1", 0), PlainHandler)
            plain_thread = threading.Thread(target=plain.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
            plain_thread.start()

            class Handler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    requests.append(self.path)
                    if self.path == "/redirect":
                        self.send_response(302)
                        self.send_header("Location", f"http://127.0.0.1:{plain.server_address[1]}/model")
                        self.end_headers()
                        return
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    self.wfile.write(payload)

                def log_message(self, *_args):
                    pass

            server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            server.socket = context.wrap_socket(server.socket, server_side=True)
            thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
            thread.start()
            env = {key: value for key, value in os.environ.items()
                   if key not in {"CURL_CA_BUNDLE", "SSL_CERT_FILE", "SSL_CERT_DIR"}}
            env["NO_PROXY"] = "*"
            env["no_proxy"] = "*"
            try:
                port = server.server_address[1]
                for index, command in enumerate(commands):
                    for case, host, trusted, expected_code in (
                        ("untrusted-certificate", "localhost", False, 60),
                        ("trusted-localhost", "localhost", True, 0),
                        ("wrong-hostname", "127.0.0.1", True, 60),
                        ("plaintext-redirect", "localhost", True, 1),
                    ):
                        with self.subTest(download=index, case=case):
                            output = base / f"model-{index}-{case}"
                            url = f"https://{host}:{port}/model"
                            if case == "plaintext-redirect":
                                url = f"https://{host}:{port}/redirect"
                            substitutions = {
                                "$TMP_MODEL": str(output), "$MIRROR_URL": url, "$DIRECT_URL": url,
                                "github.com:443:${GITHUB_COM_IP}": f"{host}:{port}:127.0.0.1",
                            }
                            # No shell evaluation; all test paths and URLs are argv values.
                            argv = [substitutions.get(arg, arg) for arg in command]
                            self.assertFalse(any("$" in arg for arg in argv), argv)
                            argv.insert(1, "-q")  # Do not inherit an operator's curlrc.
                            argv.extend(["--retry", "0", "--max-time", "3"])
                            if trusted:
                                argv.extend(["--cacert", str(base / "cert.pem")])
                            before = len(requests)
                            result = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=8)
                            if expected_code == 0:
                                self.assertEqual(result.returncode, 0, result.stderr)
                                self.assertEqual(output.read_bytes(), payload)
                                self.assertEqual(len(requests), before + 1)
                            else:
                                self.assertEqual(result.returncode, expected_code, result.stderr)
                                self.assertEqual(len(requests), before + (case == "plaintext-redirect"))
                                self.assertEqual(plaintext_requests, [], "download followed plaintext redirect")
                                self.assertFalse(output.exists() and output.read_bytes())
            finally:
                server.shutdown()
                server.server_close()
                thread.join(timeout=5)
                plain.shutdown()
                plain.server_close()
                plain_thread.join(timeout=5)

    def test_dev_upgrader_scripts_enforce_tls_and_verification_contracts(self):
        installer = ROOT / "setup/openclash/scripts/install_openclash_dev.sh"
        for path in (UPDATER, installer):
            with self.subTest(script=path.name):
                content = path.read_text(encoding="utf-8")
                for forbidden in (
                    "v6.gh-proxy.org",
                    "--allow-untrusted",
                    "skip_safe_path_check=1",
                    "curl -C -",
                    "/tmp/github_hosts_cache.txt",
                    "/tmp/${MODEL_FILENAME}",
                ):
                    self.assertNotIn(forbidden, content)
                self.assertIn("OPENCLASH_PKG_SHA256", content)
                self.assertIn("--tlsv1.2", content)
                curl_lines = [
                    line.strip()
                    for line in content.replace(chr(92) + "\n", " ").splitlines()
                    if line.strip().startswith("curl ")
                ]
                self.assertTrue(curl_lines)
                for line in curl_lines:
                    self.assertIn("--proto '=https'", line)
                    self.assertIn("--tlsv1.2", line)
        self.assertIn("EXPECTED_MODEL_SHA256", UPDATER.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
