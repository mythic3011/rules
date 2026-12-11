# Security audit remediation record

Date: 2026-11-23. Scope: the campus tunnel routing failure and the authorized
router input-boundary remediation. This is an incremental audit record, not a
claim that every subsystem or production deployment has passed review.

Evidence labels: **[F]** verified from current source or an executed local test;
**[R]** recommendation or proposed test; **[U]** unresolved or externally reported.

## Campus tunnel: exact exception

**[F]** The privacy provider runs before ordinary routing in the generated
Mihomo profiles and the foundation section of the subconverter INI plan.
Its previous STUN keyword rule matches the substring in
puudstunnel.polyu.edu.hk. This was independently reproduced with
Mihomo v1.19.34 using the old rule and a local destination server.

**[F]** The user identified the affected profile as
mythic3011/rules@main/cfg/Custom_Clash_AI.ini and reported that the URL works
with OpenClash disabled. That browser observation is user-reported; the
router and browser were not accessed by this review.

**[F]** Following the user's explicit whitelist requirement, the fix preserves
the original STUN substring block and excludes exactly this metadata tuple:

- Host: puudstunnel.polyu.edu.hk
- Network: TCP
- Destination port: 10443

The owning declaration is
[companion-rules.json](../../internal/config/ai-routing/catalogs/companion-rules.json).
Its generated public provider remains
[Privacy_Guard_Classical.yaml](../../rule/Privacy_Guard_Classical.yaml).
The profile-service runtime was regenerated from its Python generator so
embedded rule payloads use the same declaration.

**[F]** The exception skips only the STUN keyword predicate. It does not insert
a global DIRECT rule, disable privacy protection, exempt the whole university
domain, or change other service routing. The earlier IPv6 and protected-port
rules retain precedence. Normal subsequent routing still chooses the egress.

**[F]** HTTPS paths and application semantics are unavailable to these metadata
rules. The scope is the exact hostname, TCP, and port, rather than a particular
encrypted URL path. A different application on that same tuple receives the
same exception.

**[F]** The real-core regression uses a disposable Mihomo process, local hosts
mappings, and listening TCP/UDP control servers. It verifies:

| Case | Old keyword rule | Exact whitelist |
| --- | --- | --- |
| Exact tunnel host, TCP/10443 | Blocked | Reaches local server |
| Exact tunnel host, another listening TCP port | Blocked | Blocked |
| Exact tunnel host, UDP/10443 | Blocked | Blocked |
| Subdomain or appended domain lookalike, TCP/10443 | Blocked | Blocked |
| Other STUN hostname, TCP/10443 | Blocked | Blocked |
| Unrelated hostname containing stun, TCP/10443 | Blocked | Blocked |
| Ordinary control hostname, TCP and UDP | Reaches local server | Reaches local server |

The HTTP CONNECT test exercises routing and real data transfer through a
tunnel. It does not establish campus TLS, certificate validity, or production
router acceptance.

Reproduce with a locally available Mihomo executable:

```sh
rtk proxy mise exec -- env MIHOMO_BIN=/absolute/path/to/mihomo PYTHONPATH=internal/python python -m unittest discover -s tests -p test_privacy_guard_runtime.py -v
rtk proxy mise exec -- env PYTHONPATH=internal/python python -m unittest discover -s tests -p test_leak_protection.py -v
rtk proxy mise exec -- env PYTHONPATH=internal/python python -m unittest discover -s tests -p test_generate_profile_service_runtime.py -v
```

**[U]** Publication, CDN cache refresh, router provider refresh, and a successful
browser retest remain unverified. No commit, push, or deployment was performed.

## Privileged router input boundaries

**[F]** The following current behavior is covered by the boundary regression
suite. Some fixes were carried forward from the preceding review phase;
their original vulnerable snapshots are not available in this continuation.
Claims here concern the current implementation and executed regressions.

| Boundary | Current protection | Evidence |
| --- | --- | --- |
| Remote manifest to shell environment | Explicit selector allowlist; no manifest selector evaluation | Command-execution payload, arbitrary environment selector, and valid-setting tests |
| Remote DNS body to dnsmasq configuration | Domain-block grammar validation; path-safe output names | Directive injection and traversal tests; generated DNS artifacts accepted |
| Remote fetch to installed file | HTTPS-only fetch with explicit HTTP 200 requirement | Redirect response rejection test |
| Remote hosts manifest to local files | Locally owned destination and fixed section tags | Attacker-selected path and tag test |
| Policy metadata to nft syntax | Family/table/comment-prefix grammar validation | Metacharacter and decoded-control tests |
| Gaming lists to nft syntax | Port bounds and IPv4/CIDR validation before shell splitting | Injection, whitespace, address, and range tests |
| Download failure to installed DNS blocks | Shared staging for manifest and legacy modes | Failed downloads preserve installed files; successful update prunes stale outputs |
| Legacy hosts merge to temporary storage | Private unique merge file inside the update staging directory | Current source inspection; no fixed shared merge pathname |
| Downloaded hosts to resolver mappings | Only blocking/loopback addresses and valid hostnames accepted | Remote remapping rejection test |
| Tagged hosts replacement to installed file | Temporary file beside target, preserved permissions, atomic rename; malformed delimiters rejected | Failed publication and malformed-tag tests; remote delimiter comments stripped |

Owning implementation files:

- [apply_adblock_dnsmasq.sh](../../setup/openclash/scripts/apply_adblock_dnsmasq.sh)
- [policy.sh](../../shell/apps/openclash-guard/policy.sh)
- [json.sh](../../shell/lib/json.sh)
- [test_security_input_boundaries.py](../../tests/test_security_input_boundaries.py)

**[F]** DNS downloads are completed in a private staging directory before
publication. Installed replacements are moved into place before stale names
are pruned. The legacy path now propagates individual fetch failures instead
of continuing after deleting installed blocks. Staging is a subshell so
temporary paths and helper globals do not escape to the caller.

**[U]** This is not a crash-atomic transaction across every DNS configuration
and hosts file. Hosts updates still have separate publication semantics;
storage failure during multi-file publication needs additional validation.

**[R]** Reproduce the boundary regressions with:

```sh
rtk proxy mise exec -- env PYTHONPATH=internal/python python -m unittest discover -s tests -p test_security_input_boundaries.py -v
```

## Attacker model and remaining work

**[F]** This code crosses distinct authority boundaries: a remote publisher
supplies artifacts and manifests; an operator supplies environment/UCI
settings; privileged router scripts convert those inputs into installed
configuration and firewall commands. Treating these inputs as interchangeable
authority creates command-execution and integrity risks.

**[R]** Prioritize these independent follow-up slices; none is certified fixed
by the tests above:

1. Extend the validated hosts replacement with concurrent-update tests and
   explicit coordination between separate hosts sections and DNS publication.
2. Validate manifest structure before allowing an empty or malformed logical
   document to remove installed outputs. Test missing fields, wrong types,
   duplicate names, and mixed-validity collections.
3. Audit profile installation, update signatures, rollback protection, and
   signer authority from the current implementation. A digest fetched beside
   a mutable artifact is not independent publisher authentication.
4. Review controller exposure and TLS verification defaults. Current AI YAML
   template source contains a wildcard controller bind and certificate
   verification bypass; deployment overrides and exploitability need review.
5. Review remaining policy/UCI fields interpolated into nft commands, including
   service identities and interfaces, separately from the validated metadata.
6. Audit worker conversion and profile rendering against current typed input
   contracts, including resource exhaustion and unsupported node options.
7. Reproduce firewall behavior on an isolated OpenWrt router, including restart,
   partial failure, IPv6, hardware offload, and loss of supporting services.

## Architectural alternatives

**[R]** Prefer signed, versioned, declarative artifacts plus strict local
schemas over remotely selected shell behavior. Keep configuration parsing
separate from privileged installation and firewall mutation.

**[R]** For stronger update consistency, publish immutable generation
directories and switch one locally owned reference only after all files are
validated. Evaluate dnsmasq include behavior and rollback semantics on OpenWrt
before changing the existing published layout.

**[R]** Preserve the domain/protocol/port conjunction for this exception.
An early global allow rule could bypass unrelated guards; weakening the STUN
heuristic globally would exceed the user's whitelist requirement.

## Research opportunities

**[R]** Build differential tests comparing compiled routing plans, actual
Mihomo decisions, and router packet outcomes across exact exceptions and
policy precedence. This incident demonstrates why substring heuristics need
negative examples and runtime tests, not only artifact string assertions.

**[R]** Study failure consistency across a multi-artifact router update:
download failure, schema failure, filesystem failure, process interruption,
and restart should each have explicit allowed installed states.

**[U]** These are candidate engineering/research directions. Novelty and
publishability have not been established against prior work.

## Validation gate

**[F]** Focused results: 15 input-boundary tests, three leak-protection tests,
four profile-service generation/parity tests, and the optional real-core
before/after test passed locally. All 162 profile-service Node tests passed.

**[F]** An earlier full check ran 470 tests and failed with two failures and
six errors. One failure was generated worker drift, subsequently corrected by
regeneration and the passing parity tests. The other reported failure and six
errors were Guard test timeouts. Their full cause has not been isolated here;
the result must not be described as a green suite.

**[F]** The subsequent required `mise run check` ran 472 tests in 427.182
seconds and failed with three failures, ten errors, and one skipped optional
core test. The failures were interactive Guard timeouts. Nine errors were
Guard subprocess timeouts; the tenth was fixture teardown reporting a
nonempty temporary directory after a timed-out command. The optional core
test was run explicitly with MIHOMO_BIN and passed, including UDP coverage.
The full check is not green.

**[U]** The source of the Guard timing variation and post-timeout teardown
activity remains unresolved. Do not classify all failures as preexisting or
environmental without an isolated baseline comparison.

**[R]** Investigate subprocess group cleanup and retained child processes in
the Guard harness before increasing timeouts. Reproduce the failing lifecycle
and interactive tests individually, then rerun the complete gate on a stable
source snapshot.
