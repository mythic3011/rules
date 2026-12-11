import { readFileSync, statSync } from "node:fs";
import { isIP } from "node:net";
import { resolve } from "node:path";

import { CatalogPaths } from "./paths.js";
import { loadProfileDocument, type ProfileDocument } from "./schema.js";
import {
  yamlString,
  type Catalog,
  type DnsPolicySpec,
} from "./types.js";
import {
  requireNonEmptyString,
  requireStringList,
  requireVersionedMapping,
} from "./validation-primitives.js";

const DNS_SCHEMA_VERSION = 1;
const DNS_KEYS = new Set([
  "schemaVersion",
  "dnsProxyGroupKey",
  "defaultResolverSet",
  "nameserverResolverSet",
  "bootstrapResolverSet",
  "directResolverSet",
  "listen",
  "ipv6",
  "enhancedMode",
  "fakeIpRange",
  "fakeIpFilter",
  "fakeIpFilterMode",
]);

export interface DnsSettings {
  readonly dnsProxyGroupKey: string;
  readonly defaultResolverSet: string;
  readonly nameserverResolverSet: string;
  readonly bootstrapResolverSet: string;
  readonly directResolverSet: string;
  readonly listen: string;
  readonly ipv6: false;
  readonly enhancedMode: string;
  readonly fakeIpRange: string;
  readonly fakeIpFilter: readonly string[];
  readonly fakeIpFilterMode: string;
}

interface DnsCacheEntry {
  readonly mtimeMs: number;
  readonly size: number;
  readonly settings: DnsSettings;
}

const dnsSettingsCache = new Map<string, DnsCacheEntry>();

export function clearDnsSettingsCache(): void {
  dnsSettingsCache.clear();
}

export function loadDnsSettings(filePath: string): DnsSettings {
  const resolved = resolve(filePath);
  let stat;
  try {
    stat = statSync(resolved);
  } catch (error) {
    throw new Error(`AI DNS settings are unavailable or invalid: ${filePath}`, { cause: error });
  }
  const cached = dnsSettingsCache.get(resolved);
  if (cached !== undefined && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    return cached.settings;
  }
  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(resolved, "utf8")) as unknown;
  } catch (error) {
    throw new Error(`AI DNS settings are unavailable or invalid: ${filePath}`, { cause: error });
  }
  const value = requireVersionedMapping(raw, {
    label: `AI DNS settings (${filePath})`,
    schemaVersion: DNS_SCHEMA_VERSION,
    requiredKeys: DNS_KEYS,
  });
  if (value.ipv6 !== false) {
    throw new Error("AI DNS ipv6 must remain disabled to prevent IPv6 DNS escape");
  }
  const enhancedMode = requireNonEmptyString(value.enhancedMode, "AI DNS enhancedMode");
  if (enhancedMode !== "fake-ip") {
    throw new Error("AI DNS enhancedMode must be fake-ip");
  }
  const fakeIpFilterMode = requireNonEmptyString(value.fakeIpFilterMode, "AI DNS fakeIpFilterMode");
  if (
    fakeIpFilterMode !== "blacklist" &&
    fakeIpFilterMode !== "whitelist" &&
    fakeIpFilterMode !== "rule"
  ) {
    throw new Error("AI DNS fakeIpFilterMode is unsupported");
  }
  const loaded: DnsSettings = {
    dnsProxyGroupKey: requireNonEmptyString(value.dnsProxyGroupKey, "AI DNS dnsProxyGroupKey"),
    defaultResolverSet: requireNonEmptyString(value.defaultResolverSet, "AI DNS defaultResolverSet"),
    nameserverResolverSet: requireNonEmptyString(
      value.nameserverResolverSet,
      "AI DNS nameserverResolverSet",
    ),
    bootstrapResolverSet: requireNonEmptyString(
      value.bootstrapResolverSet,
      "AI DNS bootstrapResolverSet",
    ),
    directResolverSet: requireNonEmptyString(value.directResolverSet, "AI DNS directResolverSet"),
    listen: requireNonEmptyString(value.listen, "AI DNS listen"),
    ipv6: false,
    enhancedMode,
    fakeIpRange: requireNonEmptyString(value.fakeIpRange, "AI DNS fakeIpRange"),
    fakeIpFilter: (() => {
      const list = requireStringList(value.fakeIpFilter, "AI DNS fakeIpFilter");
      if (list.length === 0) throw new Error("AI DNS fakeIpFilter must not be empty");
      return list;
    })(),
    fakeIpFilterMode,
  };
  dnsSettingsCache.set(resolved, { mtimeMs: stat.mtimeMs, size: stat.size, settings: loaded });
  return loaded;
}

interface ParsedIp {
  readonly version: 4 | 6;
  readonly isLoopback: boolean;
  readonly isGlobal: boolean;
}

function classifyIp(hostname: string): ParsedIp | null {
  const bare = hostname.startsWith("[") && hostname.endsWith("]")
    ? hostname.slice(1, -1)
    : hostname;
  const ver = isIP(bare);
  if (ver === 4) {
    const octets = bare.split(".").map((part) => Number.parseInt(part, 10));
    const [a = 0, b = 0, c = 0] = octets;
    const isLoopback = a === 127;
    const isPrivateOrReserved =
      a === 0 || // 0.0.0.0/8
      a === 10 || // 10.0.0.0/8
      (a === 100 && b >= 64 && b <= 127) || // 100.64.0.0/10
      a === 127 || // 127.0.0.0/8
      (a === 169 && b === 254) || // 169.254.0.0/16
      (a === 172 && b >= 16 && b <= 31) || // 172.16.0.0/12
      (a === 192 && b === 0 && c === 0) || // 192.0.0.0/24
      (a === 192 && b === 0 && c === 2) || // 192.0.2.0/24
      (a === 192 && b === 168) || // 192.168.0.0/16
      (a === 198 && (b === 18 || b === 19)) || // 198.18.0.0/15
      (a === 198 && b === 51 && c === 100) || // 198.51.100.0/24
      (a === 203 && b === 0 && c === 113) || // 203.0.113.0/24
      a >= 224; // multicast + reserved + broadcast
    return { version: 4, isLoopback, isGlobal: !isPrivateOrReserved };
  }
  if (ver === 6) {
    const lower = bare.toLowerCase();
    // Expand compressed IPv6 to 8 16-bit groups
    const halves = lower.split("::");
    let groups: number[] = [];
    if (halves.length === 1) {
      groups = halves[0]!.split(":").map((g) => Number.parseInt(g, 16));
    } else if (halves.length === 2) {
      const left = halves[0] ? halves[0].split(":").map((g) => Number.parseInt(g, 16)) : [];
      const right = halves[1] ? halves[1].split(":").map((g) => Number.parseInt(g, 16)) : [];
      const zeros = new Array<number>(8 - left.length - right.length).fill(0);
      groups = [...left, ...zeros, ...right];
    }
    const [g0 = 0, g1 = 0, g2 = 0, g3 = 0, g4 = 0, g5 = 0, g6 = 0, g7 = 0] = groups;
    const isUnspecified = groups.every((g) => g === 0);
    const isLoopback =
      g0 === 0 && g1 === 0 && g2 === 0 && g3 === 0 && g4 === 0 && g5 === 0 && g6 === 0 && g7 === 1;
    const isUniqueLocal = (g0 & 0xfe00) === 0xfc00;
    const isLinkLocal = (g0 & 0xffc0) === 0xfe80;
    const isMulticast = (g0 & 0xff00) === 0xff00;
    const isDoc = g0 === 0x2001 && g1 === 0x0db8;
    const isGlobal =
      !isUnspecified && !isLoopback && !isUniqueLocal && !isLinkLocal && !isMulticast && !isDoc;
    return { version: 6, isLoopback, isGlobal };
  }
  return null;
}

function resolverParts(
  resolver: string,
  field: string,
): { scheme: string; hostname: string; address: ParsedIp | null } {
  if (resolver.includes("#") || /\s/.test(resolver)) {
    throw new Error(`AI DNS resolver must not contain an egress suffix or whitespace: ${field}`);
  }
  let parsed: URL;
  try {
    parsed = new URL(resolver);
  } catch (error) {
    throw new Error(`AI DNS resolver URL is invalid: ${field}`, { cause: error });
  }
  const scheme = parsed.protocol.replace(/:$/, "");
  const hostname = parsed.hostname;
  if (
    (scheme !== "https" && scheme !== "tls" && scheme !== "quic") ||
    !hostname ||
    parsed.username ||
    parsed.password
  ) {
    throw new Error(`AI DNS resolvers must use an encrypted URL without credentials: ${field}`);
  }
  return { scheme, hostname, address: classifyIp(hostname) };
}

function resolverSet(profile: ProfileDocument, name: string, field: string): readonly string[] {
  const result = profile.dnsResolverSets[name];
  if (result === undefined) {
    throw new Error(`AI DNS setting references unknown resolver set: ${field}=${name}`);
  }
  return result;
}

function validateResolverSet(
  resolvers: readonly string[],
  field: string,
  options?: { literalPublic?: boolean; localOnly?: boolean },
): void {
  const literalPublic = options?.literalPublic ?? false;
  const localOnly = options?.localOnly ?? false;
  for (let i = 0; i < resolvers.length; i += 1) {
    const { scheme, address } = resolverParts(resolvers[i]!, `${field}[${i}]`);
    if (literalPublic && (address === null || !address.isGlobal)) {
      throw new Error(`AI DNS resolver set must use public IP-literal endpoints: ${field}[${i}]`);
    }
    if (address !== null && !address.isGlobal && !localOnly) {
      throw new Error(`AI DNS public resolver set contains a non-public IP endpoint: ${field}[${i}]`);
    }
    if (localOnly && (address === null || !address.isLoopback || scheme !== "https")) {
      throw new Error(`AI DNS direct resolver set must use HTTPS loopback endpoints: ${field}[${i}]`);
    }
  }
}

function validateDnsGroup(profile: ProfileDocument, groupKey: string): void {
  const groups = profile.policyGroups.filter((g) => g.groupKey === groupKey);
  if (groups.length !== 1) {
    throw new Error("AI DNS proxy group must have exactly one policyGroups declaration");
  }
  const group = groups[0]!;
  const allowed = new Set(["group-ref:auto", "group-ref:reject", "builtin:REJECT"]);
  const actual = new Set(group.candidates.map((c) => `${c.kind}:${c.value}`));
  const hasAuto = actual.has("group-ref:auto");
  const hasReject = actual.has("group-ref:reject") || actual.has("builtin:REJECT");
  const defaultsToAuto =
    group.defaultSelected !== null &&
    group.defaultSelected.kind === "group-ref" &&
    group.defaultSelected.value === "auto";
  const allAllowed = [...actual].every((entry) => allowed.has(entry));

  if (
    group.kind !== "select" ||
    !hasAuto ||
    !hasReject ||
    !allAllowed ||
    group.includeProviderNodes ||
    group.mihomoWhen !== "always" ||
    group.subconverter ||
    !defaultsToAuto
  ) {
    throw new Error(
      `AI DNS policy group ${groupKey} must select only auto and reject, with no provider nodes`,
    );
  }
}

function routedResolver(
  resolver: string,
  knownResolvers: ReadonlySet<string>,
  directResolvers: ReadonlySet<string>,
  bootstrapResolvers: ReadonlySet<string>,
  dnsGroup: string,
  field: string,
): string {
  if (!knownResolvers.has(resolver)) {
    throw new Error(`AI DNS policy references an undeclared resolver: ${field}`);
  }
  const { address } = resolverParts(resolver, field);
  if (bootstrapResolvers.has(resolver)) {
    throw new Error(
      `AI DNS bootstrap resolvers are reserved for proxy-server hostname lookups: ${field}`,
    );
  }
  if (!directResolvers.has(resolver) && address !== null && !address.isGlobal) {
    throw new Error(`AI DNS policy public resolvers must not target local addresses: ${field}`);
  }
  const route = directResolvers.has(resolver) ? "DIRECT" : dnsGroup;
  return `${resolver}#${route}`;
}

function pushYamlList(lines: string[], key: string, values: readonly string[]): void {
  lines.push(`  ${key}:`);
  for (const val of values) {
    lines.push(`    - ${yamlString(val)}`);
  }
}

export function renderDnsConfig(
  catalog: Catalog,
  policies: readonly DnsPolicySpec[],
  options?: { profile?: ProfileDocument; dnsSettings?: DnsSettings },
): string {
  const paths = new CatalogPaths(catalog.catalogDir);
  const settings = options?.dnsSettings ?? loadDnsSettings(paths.resolve("dns"));
  const profile = options?.profile ?? loadProfileDocument(paths.resolve("profile"));
  const groupKey = settings.dnsProxyGroupKey;
  let dnsGroup: string;
  try {
    dnsGroup = catalog.group(groupKey);
  } catch (error) {
    throw new Error(`AI DNS setting references unknown proxy group key: ${groupKey}`, {
      cause: error,
    });
  }
  if (profile.coreGroups[groupKey] !== dnsGroup) {
    throw new Error(`AI DNS group key is not declared by profile.json: ${groupKey}`);
  }
  validateDnsGroup(profile, groupKey);
  if (dnsGroup.includes("#")) {
    throw new Error("AI DNS proxy group name must not contain '#'");
  }

  const defaultResolvers = resolverSet(profile, settings.defaultResolverSet, "defaultResolverSet");
  const nameserverResolvers = resolverSet(
    profile,
    settings.nameserverResolverSet,
    "nameserverResolverSet",
  );
  const bootstrapResolvers = resolverSet(
    profile,
    settings.bootstrapResolverSet,
    "bootstrapResolverSet",
  );
  const directResolvers = resolverSet(profile, settings.directResolverSet, "directResolverSet");

  validateResolverSet(defaultResolvers, "defaultResolverSet", { literalPublic: true });
  validateResolverSet(nameserverResolvers, "nameserverResolverSet");
  validateResolverSet(bootstrapResolvers, "bootstrapResolverSet", { literalPublic: true });
  validateResolverSet(directResolvers, "directResolverSet", { localOnly: true });

  const directSet = new Set(directResolvers);
  const bootstrapSet = new Set(bootstrapResolvers);
  if (nameserverResolvers.some((r) => directSet.has(r))) {
    throw new Error("AI DNS local resolver set cannot be used as the public nameserver set");
  }
  if (defaultResolvers.some((r) => bootstrapSet.has(r))) {
    throw new Error("AI DNS bootstrap resolver set must be independent from public DNS defaults");
  }
  if (nameserverResolvers.some((r) => bootstrapSet.has(r))) {
    throw new Error("AI DNS bootstrap resolver set must be independent from public nameservers");
  }

  const sortedPolicies = [...policies].sort((a, b) => a.order - b.order);
  const orders = sortedPolicies.map((p) => p.order);
  const selectors = sortedPolicies.map((p) => p.selector);
  if (orders.some((o) => !Number.isInteger(o) || o <= 0)) {
    throw new Error("AI DNS policy orders must be positive integers");
  }
  if (new Set(orders).size !== orders.length || new Set(selectors).size !== selectors.length) {
    throw new Error("AI DNS policies must have unique orders and selectors");
  }

  const knownResolvers = new Set<string>(
    Object.values(profile.dnsResolverSets).flat(),
  );
  const routedPolicies: Array<{ selector: string; resolvers: readonly string[] }> = [];
  for (let i = 0; i < sortedPolicies.length; i += 1) {
    const policy = sortedPolicies[i]!;
    const selector = requireNonEmptyString(policy.selector, `AI DNS policies[${i}].selector`);
    if (policy.nameservers.length === 0) {
      throw new Error(`AI DNS policy must include resolvers: ${selector}`);
    }
    const resolvers = policy.nameservers.map((resolver, j) =>
      routedResolver(
        resolver,
        knownResolvers,
        directSet,
        bootstrapSet,
        dnsGroup,
        `policies[${i}].nameservers[${j}]`,
      ),
    );
    routedPolicies.push({ selector, resolvers });
  }

  const lines: string[] = [
    "dns:",
    "  enable: true",
    `  listen: ${yamlString(settings.listen)}`,
    "  ipv6: false",
    `  enhanced-mode: ${yamlString(settings.enhancedMode)}`,
    `  fake-ip-range: ${yamlString(settings.fakeIpRange)}`,
    "  fake-ip-filter:",
    ...settings.fakeIpFilter.map((item) => `    - ${yamlString(item)}`),
    `  fake-ip-filter-mode: ${yamlString(settings.fakeIpFilterMode)}`,
    "  use-system-hosts: false",
    "  respect-rules: false",
  ];
  pushYamlList(
    lines,
    "default-nameserver",
    defaultResolvers.map((r) => `${r}#${dnsGroup}`),
  );
  pushYamlList(
    lines,
    "nameserver",
    nameserverResolvers.map((r) => `${r}#${dnsGroup}`),
  );
  pushYamlList(
    lines,
    "proxy-server-nameserver",
    bootstrapResolvers.map((r) => `${r}#DIRECT`),
  );
  pushYamlList(
    lines,
    "direct-nameserver",
    directResolvers.map((r) => `${r}#DIRECT`),
  );
  lines.push("  direct-nameserver-follow-policy: false");
  if (routedPolicies.length > 0) {
    lines.push("  nameserver-policy:");
    for (const { selector, resolvers } of routedPolicies) {
      lines.push(`    ${yamlString(selector)}:`);
      for (const resolver of resolvers) {
        lines.push(`      - ${yamlString(resolver)}`);
      }
    }
  } else {
    lines.push("  nameserver-policy: {}");
  }
  return lines.join("\n");
}
