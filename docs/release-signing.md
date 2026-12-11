# Guard release signing

Guard bundle installation and self-download require an Ed25519 detached signature
in OpenWrt's usign format. The public authority is declared once in
internal/config/release-signing.json; the signature artifact path belongs to
the distribution catalog. Run the distribution bootstrap generator after changing
the authority. It embeds the public key into both trusted download consumers.

The initial public key fingerprint is 18d18e57720a359e. This is the usign
key identifier, not a SHA-256 fingerprint of the full public key. The full public
key is available in the authority configuration. Keep an independently trusted
copy of the installer or public key: fetching an installer and key from the same
mutable publisher does not establish an independent initial trust anchor.

## Operator workflow

Install usign on the router before using the verified installer. A missing or
failing verifier, missing signature, wrong key, or modified bundle aborts the
download and preserves the installed target. Neither consumer accepts a downloaded
replacement public key or offers an unsigned fallback.

For a host without usign, build the pinned, hash-checked upstream source into a
new disposable directory:

~~~sh
python3 tools/build_usign.py --directory "$RUNNER_TEMP/rules-usign"
~~~

Set RUNNER_TEMP to an existing disposable parent directory first when outside CI.
The private key is held outside this repository, in an operator-owned directory
with mode 0700, and the key file has mode 0600. Maintain an encrypted offline
backup. Never commit or upload it as an artifact. The signer requires an explicit
key path and refuses keys inside the repository or accessible by group/others.

After reviewing and generating the intended release, run:

~~~sh
python3 tools/sign_guard_release.py --key "$RELEASE_SIGNING_KEY" --usign "$USIGN_BIN"
python3 tools/verify_guard_release.py --usign "$USIGN_BIN"
USIGN_BIN="$USIGN_BIN" PYTHONPATH=internal/python:tests python3 -m unittest test_release_signing
~~~

RELEASE_SIGNING_KEY and USIGN_BIN are operator-supplied paths. The signing
command checks that the supplied key matches the configured public authority
before replacing dist/openclash-guard.sh.sig. Publish that file alongside the
exact reviewed bundle, checksum, and manifest. Ordinary generation does not sign
anything and does not read a private key. Rebuilding different bundle bytes
requires a fresh signature. CI verifies the checked-in and regenerated bundle and
checks again before automatic publication; it holds no private signing key.

## Boundaries

The signature authenticates the exact Guard executable bytes, including its
embedded public key. Existing hashes and syntax checks remain consistency checks.
The separate runtime policy/templates, legacy YAML profiles, remote rules, and DNS
data are outside this bundle signature. They require their own authenticated
data contracts before they can be described as signed releases.

This format alone provides neither monotonic rollback prevention nor expiry.
An old validly signed bundle can be replayed. Key rotation requires an explicit
trusted update distributing a replacement authority; there is no automatic
same-server key replacement. A future protected signing service must separately
define its approval, key custody, rotation, and recovery policy.
