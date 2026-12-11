import type { RuleFileSpec, ServiceSpec } from "./types.js";

export const NARROW_PAYLOAD_KINDS: ReadonlySet<string> = new Set([
  "DOMAIN",
  "DOMAIN-SUFFIX",
  "DOMAIN-KEYWORD",
]);

export const GOOGLE_OWNED_DOMAIN_SUFFIXES: readonly string[] = [
  "google",
  "goog",
  "googleapis.com",
  "withgoogle.com",
  "google.com",
];

export const FORBIDDEN_BROAD_GOOGLE_PAYLOADS: ReadonlySet<string> = new Set([
  "DOMAIN,oauth2.googleapis.com",
  "DOMAIN,people.googleapis.com",
  "DOMAIN-SUFFIX,google.com",
  "DOMAIN-SUFFIX,googleapis.com",
  "DOMAIN-SUFFIX,goog",
  "DOMAIN-SUFFIX,withgoogle.com",
  "DOMAIN-KEYWORD,google",
]);

export interface PayloadScopePolicy {
  readonly allowedKinds: ReadonlySet<string>;
  readonly forbiddenPayloads: ReadonlySet<string>;
  readonly allowedDomainSuffixes: readonly string[];
}

export const DEFAULT_GOOGLE_AI_POLICY: PayloadScopePolicy = {
  allowedKinds: NARROW_PAYLOAD_KINDS,
  forbiddenPayloads: FORBIDDEN_BROAD_GOOGLE_PAYLOADS,
  allowedDomainSuffixes: GOOGLE_OWNED_DOMAIN_SUFFIXES,
};

export function payloadHost(entry: string): string {
  const idx = entry.indexOf(",");
  return idx === -1 ? "" : entry.slice(idx + 1);
}

export function isNarrowPayloadEntry(
  entry: string,
  allowedKinds: ReadonlySet<string> = NARROW_PAYLOAD_KINDS,
): boolean {
  const idx = entry.indexOf(",");
  if (idx === -1) return false;
  const kind = entry.slice(0, idx);
  const host = entry.slice(idx + 1);
  return allowedKinds.has(kind) && host.length > 0;
}

function hostMatchesSuffix(host: string, suffix: string): boolean {
  const normalized = suffix.replace(/^\.+/, "");
  return host === normalized || host.endsWith(`.${normalized}`);
}

export function validateServicePayloadScope(
  service: ServiceSpec,
  policy: PayloadScopePolicy = DEFAULT_GOOGLE_AI_POLICY,
): void {
  if (service.payload.length === 0) {
    throw new Error(`${service.id}: payload cannot be empty`);
  }
  for (const entry of service.payload) {
    if (policy.forbiddenPayloads.has(entry)) {
      throw new Error(`${service.id}: payload entry is forbidden broad rule: ${entry}`);
    }
    if (!isNarrowPayloadEntry(entry, policy.allowedKinds)) {
      throw new Error(`${service.id}: payload entry is not a narrow rule: ${entry}`);
    }
    const host = payloadHost(entry);
    if (
      policy.allowedDomainSuffixes.length > 0 &&
      !policy.allowedDomainSuffixes.some((suffix) => hostMatchesSuffix(host, suffix))
    ) {
      throw new Error(
        `${service.id}: payload entry host does not match allowed domain suffixes: ${entry}`,
      );
    }
  }
}

export function validateCompanionRulePayloadScope(
  rule: RuleFileSpec,
  allowedKinds: ReadonlySet<string> = NARROW_PAYLOAD_KINDS,
): void {
  if (rule.payload.length === 0) {
    throw new Error(`${rule.id}: payload cannot be empty`);
  }
  for (const entry of rule.payload) {
    if (!isNarrowPayloadEntry(entry, allowedKinds)) {
      throw new Error(`${rule.id}: payload entry is not a narrow rule: ${entry}`);
    }
  }
}
