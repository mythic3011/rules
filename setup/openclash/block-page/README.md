# OpenClash DIRECT DNS and block pages

This optional OpenWrt overlay runs after OpenClash prepares a subscription. It requires Mihomo with `rematch` and sub-rule support, Ruby with YAML, fw4, nginx-edge and AdGuard Home. The public profile installer leaves the router unchanged.

- Each protected selector gets first choice. If Mihomo skips a TCP-only proxy, the immediately following UDP/443 rule rejects QUIC so the client can retry over TCP. Other destinations retain HTTP/3.
- The upstream AI aggregate includes the entire `challenges.cloudflare.com` zone. Turnstile also contacts child hosts such as `brunhild.challenges.cloudflare.com`. On destination port 443 the overlay excludes that zone from the pinned aggregate and its UDP guard. Earlier privacy rules and other AI selectors still apply. Check that the site, the challenge and its child hosts use the same exit after a profile change.
- The `DIRECT · AI blocked` choice sends HTTP to `/ai-blocked/` and rejects other connections. AdGuard Home sends blocked HTTP names to `/blocked/`. Both pages retain only the hostname in the redirect. HTTPS and HSTS can fail before any page appears. Use `http://<router>/blocked/` to look up the current A-record decision, filter name, ID and matching rule. The lookup has no browsing history.
- `policy.rb build` reads `internal/config/ai-routing/` for service names, DNS exclusions and provider pins. The overlay replaces only two known missing provider URLs at the obsolete revision and drops the Claude `category-ntp` rule from the local profile. Other time-server routes and the signed Guard distribution stay intact. Regenerate settings after changing the declarations.

## Build and check

The notice stays script-free and self-contained. Its HTTP origin cannot read preferences from the protected HTTPS portal. It follows the browser's light, dark and increased contrast settings. To refresh the embedded colors from the shared gateway UI registry, set `LINUX_SETUP` to the local gateway repository and run these commands from this directory. Omit `--write` for a drift check.

```sh
node sync-theme.mjs --registry "$LINUX_SETUP/packages/ui/src/theme/registry.json" --write
node sync-theme.mjs --registry "$LINUX_SETUP/packages/ui/src/theme/registry.json"
```

Run in `setup/openclash/block-page/` with the target architecture and two loopback ports set in the environment. Set `OUT` to a private build directory outside the repository.

```sh
go test notice.go notice_test.go
GOOS=linux GOARCH="$TARGET_ARCH" CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o "$OUT/notice" notice.go
ruby policy.rb build "$DNS_PORT" "$SINK_PORT" > "$OUT/policy.yaml"
```

## Router configuration

Back up the active profile, UCI settings, custom hooks, AdGuard Home configuration and nginx-edge files in a root-only directory. Record selector choices and any new file paths. Stage changes privately with a timed rollback and a second management session.

1. Use a loopback-only AdGuard Home DNS listener, a separate authenticated loopback admin listener, and an independent upstream. Allow only loopback clients. Disable query logs and statistics if history is unnecessary. Set `custom_ip` to unused, reserved IPv4 and IPv6 sink addresses. Keep the admin credential in `/root/.adguardhome-admin` with mode `0600`. The service uses the `adguardhome` account in a procd jail.
2. Install `notice`, `notice.html`, `policy.rb` and `policy.yaml` under `/etc/routing-notice/`. Write one whitespace-separated line to `listeners` in that directory in the order `LAN_IPV4 API_PORT PAGE_PORT SINK_PORT ADMIN_USER`. Install `notice.init` as `/etc/init.d/routing-notice` with mode `0755` and enable it. Use different, unprivileged page and sink ports.
3. Render `notice.nginx.in` with `@ROUTER@`, `@LAN@` and `@PAGE@` and include the result inside the LAN HTTP server before its generic redirect. Render `notice.nft.in` into `/etc/nftables.d/25-routing-notice.nft` using the two AdGuard addresses for `@SINK_IP@` and `@SINK_IP6@`, the running Mihomo socket group for `@MIHOMO_GID@`, and `@SINK_PORT@`. The chains belong inside `table inet fw4`. The redirect applies to IPv4 TCP/80. Other outbound sink traffic is rejected.
4. Call the policy from `/etc/openclash/custom/openclash_custom_overwrite.sh` after the existing resolver setup. Keep the previous validated profile available if the hook fails. OpenClash may continue even after a nonzero hook exit. Apply this to the temporary profile only.

```sh
if ! ruby /etc/routing-notice/policy.rb apply "$CONFIG_FILE" /etc/routing-notice/policy.yaml; then
    LOG_ERROR "Cannot apply local DNS and AI policy. Keeping the last validated profile."
    cp /etc/openclash/config.yaml "$CONFIG_FILE" || exit 1
    exit 1
fi
```

The overlay sets `direct-nameserver` to the local plain DNS listener with `#DIRECT` and disables `direct-nameserver-follow-policy`. It leaves normal proxy resolution separate. The published profiles retain their own encrypted resolver contract. Public media exclusions use AdGuard Home so Chrome sees public addresses for YouTube, thumbnails and playback. Google sign-in uses the same resolver for `accounts.google.com` and `play.google.com` so Chrome does not treat cross-origin requests between them as local network access. The Turnstile zone also uses real DNS to preserve empty A answers for IPv6-only hosts. Avoid broad Google or Cloudflare exclusions that would also affect unrelated domains.

`gemini.google.com` and `gemini.gstatic.com` share the Google AI selector. To diagnose a blank Gemini page, check the `/_/mss/` script requests in the browser and compare their timestamps with OpenClash dial errors for `gemini.gstatic.com`. The CDN root can return 404 even when the scripts load. A dial timeout occurs before the browser sends the HTTPS path. Check the selected proxy before changing DNS exclusions.

Local names and reverse zones use dnsmasq on loopback. At each profile rebuild, `policy.rb apply` reads OpenWrt `dhcp` domain records through `ubus call uci get`. Exact names with an IP and no instance restriction bypass fake-IP and use dnsmasq, including portal and sign-in names outside `.lan`. Rebuild from the subscription after adding or removing a record. Check both names against LAN DNS and verify the HTTPS redirect in a browser that trusts the portal certificate.

## AdGuard Home administration

For direct LAN access on a gateway running `owrt`, use the `native-adguard` site plugin in `linux_setup` and follow its `security.md`. Keep the admin listener on loopback and AdGuard Home authentication enabled. Apply the HTTPS listener first. Then publish its exact hostname at the LAN DNS owner, rebuild the local name policy and apply the Portal static files. Quick Launch opens the AdGuard Home sign-in page. Keep credentials out of the Portal configuration.

Verify the certificate on each client and check that `/login.html` returns `200` and `/control/status` returns `401` before sign-in. If the gateway has no HTTPS listener for AdGuard Home, use `ssh -N -L "127.0.0.1:$LOCAL_PORT:127.0.0.1:$API_PORT" "$ROUTER_SSH"` for local access.

## Private fake-IP pool

Check for overlapping LAN, VPN and upstream routes first. The deployed `fake-ip-mix` configuration uses `openclash.config.fakeip_range=10.12.0.1/16` for `10.12.0.0/16`. OpenClash DNS redirection mode `2` handles LAN port 53 directly, keeping dnsmasq rebind protection enabled. Exclude the pool from `openclash_custom_localnetwork_ipv4.list` by replacing only the `10.0.0.0/8` entry with its complement.

```text
10.0.0.0/13
10.8.0.0/14
10.13.0.0/16
10.14.0.0/15
10.16.0.0/12
10.32.0.0/11
10.64.0.0/10
10.128.0.0/9
```

On the deployed router, `openclash_custom_firewall_rules.sh` runs `ip -4 route replace 10.12.0.0/16 dev utun table 354` only for that pool in `fake-ip-mix` or `fake-ip-tun`. Verify the device, mark and table on each installation. A throw route in that table can leave fake addresses unreachable.

## Verify or roll back

```sh
fw4 check
nginx -t -c /etc/nginx-edge/nginx.conf -p /etc/nginx-edge/
SAFE_PATHS="/usr/share/openclash:/etc/ssl:$STAGE" /etc/openclash/clash -t -d /etc/openclash -f "$STAGE/candidate.yaml"
ip -4 route get 10.12.1.5 mark 0x162
nslookup -type=A i.ytimg.com 127.0.0.1:7874
nslookup -type=A play.google.com 127.0.0.1:7874
nslookup -type=A auth.openai.com 127.0.0.1:7874
curl --noproxy '*' -fsS "http://$LAN_IPV4/blocked/?host=doubleclick.net"
```

Run the overwrite twice on a staged copy and compare the results. Validate before reloading. Confirm selector choices, local DNS, public media DNS, proxy traffic and both HTTP redirects from the LAN. Keep rollback armed until these checks pass. To revert, restore the saved settings and hooks together with the previous profile, restore nginx and AdGuard settings, and remove only the new includes and service files from that deployment. Revalidate, reload affected services and compare the selectors against the saved choices.
