import type { CompiledRegions } from "./schema.js";

export const UNKNOWN_REGION = "unknown" as const;

export type RegionClassification = string | typeof UNKNOWN_REGION;

type EvidenceKind =
  | "flag"
  | "alias"
  | "city"
  | "airportCode"
  | "alpha2"
  | "alpha3"
  | "prefix";

const DECISIVE_KINDS = new Set<EvidenceKind>(["flag", "alias", "city"]);

interface Hit {
  readonly kind: EvidenceKind;
  readonly regionId: string;
}

const TOKEN_SPLIT = /[^\p{L}\p{N}]+/u;
const HOST_PORT = /^(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}(?::\d+)?$/;
const IPV4_PORT = /^(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?$/;

function fold(value: string): string {
  return value.normalize("NFKC").toLocaleLowerCase("en-US");
}

function escapeRegex(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function unique(values: readonly string[]): string[] {
  return [...new Set(values)];
}

function looksLikeRawHost(nodeName: string): boolean {
  const trimmed = nodeName.trim();
  return HOST_PORT.test(trimmed) || IPV4_PORT.test(trimmed);
}

interface PhraseEntry {
  readonly key: string;
  readonly regionIds: readonly string[];
  readonly wordRegex: RegExp | undefined;
}

interface PrefixEntry {
  readonly regionId: string;
  readonly regex: RegExp;
}

interface CompiledRegionMatcher {
  readonly flags: readonly (readonly [string, readonly string[]])[];
  readonly aliases: readonly PhraseEntry[];
  readonly cities: readonly PhraseEntry[];
  readonly prefixes: readonly PrefixEntry[];
}

const MATCHER_CACHE = new WeakMap<CompiledRegions, CompiledRegionMatcher>();
const LEGACY_TERMS_CACHE = new Map<string, RegExp>();

function compilePhraseEntries(
  bucket: Readonly<Record<string, readonly string[]>>,
): PhraseEntry[] {
  return Object.entries(bucket).map(([key, regionIds]) => ({
    key,
    regionIds,
    wordRegex:
      key.length > 0 && /^[a-z0-9]/i.test(key) && /[a-z0-9]$/i.test(key)
        ? new RegExp(`(?:^|[^a-z0-9])${escapeRegex(key)}(?:$|[^a-z0-9])`, "iu")
        : undefined,
  }));
}

function matcherFor(compiled: CompiledRegions): CompiledRegionMatcher {
  let cached = MATCHER_CACHE.get(compiled);
  if (cached === undefined) {
    cached = {
      flags: Object.entries(compiled.evidence.flags),
      aliases: compilePhraseEntries(compiled.evidence.aliases),
      cities: compilePhraseEntries(compiled.evidence.cities),
      prefixes: compiled.evidence.prefixes.map((prefix) => ({
        regionId: prefix.regionId,
        regex: new RegExp(
          prefix.pattern.replace(
            "(?:[-_ ]?\\d+(?:[-_ ]?[A-Za-z]{2,})?)?",
            "[-_ ]?\\d+(?:[-_ ]?[A-Za-z]{2,})?",
          ),
          "iu",
        ),
      })),
    };
    MATCHER_CACHE.set(compiled, cached);
  }
  return cached;
}

function containsCompiledPhrase(haystack: string, entry: PhraseEntry): boolean {
  if (entry.key.length === 0) return false;
  if (entry.wordRegex !== undefined) return entry.wordRegex.test(haystack);
  return haystack.includes(entry.key);
}

function lookup(
  map: Readonly<Record<string, readonly string[]>>,
  token: string,
): readonly string[] {
  return map[fold(token)] ?? [];
}

function collectHits(compiled: CompiledRegions, nodeName: string): Hit[] {
  const hits: Hit[] = [];
  const matcher = matcherFor(compiled);
  const foldedName = fold(nodeName);
  const skipAmbiguous = looksLikeRawHost(nodeName);
  const tokens = nodeName
    .split(TOKEN_SPLIT)
    .map((token) => token.trim())
    .filter((token) => token.length > 0);
  const foldedTokens = new Set(tokens.map(fold));

  for (const [key, regionIds] of matcher.flags) {
    if (!foldedName.includes(key) && !foldedTokens.has(key)) continue;
    for (const regionId of regionIds) hits.push({ kind: "flag", regionId });
  }
  for (const entry of matcher.aliases) {
    if (!containsCompiledPhrase(foldedName, entry)) continue;
    for (const regionId of entry.regionIds) hits.push({ kind: "alias", regionId });
  }
  for (const entry of matcher.cities) {
    if (!containsCompiledPhrase(foldedName, entry)) continue;
    for (const regionId of entry.regionIds) hits.push({ kind: "city", regionId });
  }

  if (skipAmbiguous) return hits;

  for (const token of tokens) {
    if (/^[A-Za-z]{3}$/.test(token)) {
      for (const regionId of lookup(compiled.evidence.airportCodes, token)) {
        hits.push({ kind: "airportCode", regionId });
      }
      for (const regionId of lookup(compiled.evidence.countryAlpha3, token)) {
        hits.push({ kind: "alpha3", regionId });
      }
    }
  }

  for (const prefix of matcher.prefixes) {
    if (
      prefix.regex.test(nodeName)
      || prefix.regex.test(foldedName)
      || tokens.some((token) => prefix.regex.test(token))
    ) {
      hits.push({ kind: "prefix", regionId: prefix.regionId });
    }
  }

  return hits;
}

function uniqueRegions(hits: readonly Hit[]): string[] {
  return unique(hits.map((hit) => hit.regionId)).sort();
}

export function classifyNodeName(nodeName: string, compiled: CompiledRegions): RegionClassification {
  const hits = collectHits(compiled, nodeName);
  const decisive = uniqueRegions(hits.filter((hit) => DECISIVE_KINDS.has(hit.kind)));
  if (decisive.length === 1) {
    const [regionId] = decisive;
    return regionId ?? UNKNOWN_REGION;
  }
  if (decisive.length > 1) return UNKNOWN_REGION;
  const ambiguous = uniqueRegions(hits.filter((hit) => !DECISIVE_KINDS.has(hit.kind)));
  if (ambiguous.length === 1) {
    const [regionId] = ambiguous;
    return regionId ?? UNKNOWN_REGION;
  }
  return UNKNOWN_REGION;
}

export function exitRegionIds(compiled: CompiledRegions): readonly string[] {
  return compiled.primaryOrder.filter((id) => compiled.roles[id]?.includes("exit") === true);
}

export function isExitRegion(compiled: CompiledRegions, regionId: string): boolean {
  return compiled.roles[regionId]?.includes("exit") === true;
}

export function classifyLegacyTerms(
  nodeName: string,
  termsByRegion: Readonly<Record<string, string>>,
  order: readonly string[],
): RegionClassification {
  for (const regionId of order) {
    const terms = termsByRegion[regionId];
    if (terms === undefined) continue;
    let compiledRegex = LEGACY_TERMS_CACHE.get(terms);
    if (compiledRegex === undefined) {
      compiledRegex = new RegExp(terms, "iu");
      LEGACY_TERMS_CACHE.set(terms, compiledRegex);
    }
    if (compiledRegex.test(nodeName)) return regionId;
  }
  return UNKNOWN_REGION;
}
