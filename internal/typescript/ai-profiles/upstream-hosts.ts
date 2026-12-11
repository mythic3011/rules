import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";

import { loadCatalog } from "./catalog.js";
import { atomicWriteText, fetchHttpsBytes } from "./io-utils.js";
import { AI_CATALOG_DIR } from "./settings.js";
import {
  DOMAIN_PATTERN,
  type AdGuardDomainRule,
  type AdGuardHomeSpec,
  type SnapshotEntry,
  type SnapshotKind,
  type UpstreamHostSnapshot,
} from "./types.js";
import {
  hasExactKeys,
  isPlainObject,
  requireNonEmptyString,
  requireStringList,
  requireVersionedMapping,
} from "./validation-primitives.js";

export type FetchText = (url: string) => Promise<string>;

async function defaultFetchText(url: string): Promise<string> {
  const bytes = await fetchHttpsBytes(url, {
    timeoutMs: 30_000,
    headers: { "User-Agent": "mythic3011-rules-ai-profile-generator/1" },
  });
  return bytes.toString("utf8");
}

function domainListUrl(baseUrl: string, listName: string): string {
  // Preserve !@._- while escaping path separators and other unsafe characters.
  const encoded = encodeURIComponent(listName)
    .replaceAll("%21", "!")
    .replaceAll("%40", "@")
    .replaceAll("%2E", ".")
    .replaceAll("%5F", "_")
    .replaceAll("%2D", "-");
  return `${baseUrl.replace(/\/+$/, "")}/${encoded}`;
}

function stripComment(raw: string): string {
  const idx = raw.indexOf("#");
  return (idx === -1 ? raw : raw.slice(0, idx)).trim();
}

function parseDomainRecord(line: string): { kind: SnapshotKind; domain: string } | null {
  const token = line.split(/\s+/)[0] ?? "";
  if (token.startsWith("regexp:")) {
    const pattern = token.slice("regexp:".length);
    return pattern ? { kind: "regex", domain: pattern } : null;
  }
  if (token.startsWith("keyword:") || token.startsWith("include:")) {
    return null;
  }
  if (token.startsWith("full:")) {
    const domain = token.slice(5).replace(/\.+$/, "");
    if (!domain || !DOMAIN_PATTERN.test(domain)) {
      throw new Error(`Invalid upstream full domain: ${token}`);
    }
    return { kind: "exact", domain };
  }
  if (token.includes(":")) {
    throw new Error(`Unsupported upstream domain-list rule syntax: ${token}`);
  }
  const domain = token.replace(/\.+$/, "");
  if (!domain || !DOMAIN_PATTERN.test(domain)) {
    throw new Error(`Invalid upstream domain-list domain: ${token}`);
  }
  return { kind: "suffix", domain };
}

function nonemptyLines(text: string): string[] {
  const out: string[] = [];
  for (const raw of text.split(/\r?\n/)) {
    const cleaned = stripComment(raw);
    if (cleaned) out.push(cleaned);
  }
  return out;
}

export async function resolveDomainLists(options: {
  baseUrl: string;
  rootLists: readonly string[];
  fetchText?: FetchText;
}): Promise<readonly SnapshotEntry[]> {
  const fetchText = options.fetchText ?? defaultFetchText;
  const cache = new Map<string, string>();
  const parsedCache = new Map<string, string[]>();
  const visiting = new Set<string>();
  const completed = new Set<string>();
  const emitted: SnapshotEntry[] = [];
  const seen = new Set<string>();

  async function fetchLines(listName: string): Promise<string[]> {
    const cached = parsedCache.get(listName);
    if (cached !== undefined) return cached;
    let text = cache.get(listName);
    if (text === undefined) {
      text = await fetchText(domainListUrl(options.baseUrl, listName));
      cache.set(listName, text);
    }
    const lines = nonemptyLines(text);
    parsedCache.set(listName, lines);
    return lines;
  }

  function emitRecord(line: string, rootList: string): void {
    const parsed = parseDomainRecord(line);
    if (parsed === null) return;
    const key = `${parsed.kind}\0${parsed.domain.toLowerCase()}`;
    if (seen.has(key)) return;
    seen.add(key);
    emitted.push({ kind: parsed.kind, domain: parsed.domain, sourceList: rootList });
  }

  for (const root of options.rootLists) {
    if (visiting.has(root)) {
      throw new Error(`Upstream domain-list include cycle detected: ${root}`);
    }
    if (completed.has(root)) continue;
    visiting.add(root);
    const stack: Array<{ listName: string; lines: string[]; index: number; rootList: string }> = [
      { listName: root, lines: await fetchLines(root), index: 0, rootList: root },
    ];
    while (stack.length > 0) {
      const top = stack[stack.length - 1]!;
      if (top.index >= top.lines.length) {
        visiting.delete(top.listName);
        completed.add(top.listName);
        stack.pop();
        continue;
      }
      const line = top.lines[top.index]!;
      top.index += 1;
      const parts = line.split(/\s+/);
      const token = parts[0] ?? "";
      if (token.startsWith("include:")) {
        const includeName = token.slice("include:".length);
        if (includeName.includes("@") || parts.slice(1).some((p) => p.includes("@"))) {
          throw new Error(`Attributed upstream include cannot be materialized losslessly: ${line}`);
        }
        if (visiting.has(includeName)) {
          throw new Error(`Upstream domain-list include cycle detected: ${includeName}`);
        }
        if (completed.has(includeName)) continue;
        visiting.add(includeName);
        stack.push({
          listName: includeName,
          lines: await fetchLines(includeName),
          index: 0,
          rootList: top.rootList,
        });
        continue;
      }
      emitRecord(line, top.rootList);
    }
  }
  return emitted;
}

export function loadUpstreamHostSnapshot(filePath: string): UpstreamHostSnapshot {
  if (!existsSync(filePath)) {
    return { refreshedAt: "", baseUrl: "", rootLists: [], entries: [] };
  }
  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(filePath, "utf8")) as unknown;
  } catch (error) {
    throw new Error(`Invalid AdGuard upstream snapshot: ${filePath}`, { cause: error });
  }
  const doc = requireVersionedMapping(raw, {
    label: `AdGuard upstream snapshot (${filePath})`,
    schemaVersion: 1,
  });
  const refreshedAt = doc.refreshedAt;
  const baseUrl = doc.baseUrl;
  if (typeof refreshedAt !== "string" || typeof baseUrl !== "string") {
    throw new Error(`Invalid AdGuard upstream snapshot metadata: ${filePath}`);
  }
  const rootLists = requireStringList(
    doc.rootLists,
    `AdGuard upstream snapshot rootLists (${filePath})`,
  );
  const rules = doc.rules;
  if (!Array.isArray(rules)) {
    throw new Error(`Invalid AdGuard upstream snapshot rules: ${filePath}`);
  }
  const shape = new Set(["kind", "domain", "sourceList"]);
  const entries: SnapshotEntry[] = rules.map((record, i) => {
    if (!isPlainObject(record) || !hasExactKeys(record, shape)) {
      throw new Error(`Invalid AdGuard upstream snapshot rule[${i}]: ${filePath}`);
    }
    const kind = record.kind;
    if (kind !== "exact" && kind !== "suffix" && kind !== "regex") {
      throw new Error(`Invalid AdGuard upstream snapshot rule[${i}]: ${filePath}`);
    }
    return {
      kind,
      domain: requireNonEmptyString(record.domain, `rule[${i}].domain`),
      sourceList: requireNonEmptyString(record.sourceList, `rule[${i}].sourceList`),
    };
  });
  return { refreshedAt, baseUrl, rootLists, entries };
}

export async function refreshUpstreamHostSnapshot(options?: {
  spec?: AdGuardHomeSpec | null;
  catalogDir?: string;
  fetchText?: FetchText;
  now?: Date;
}): Promise<string> {
  const catalogDir = options?.catalogDir ?? AI_CATALOG_DIR;
  const spec = options?.spec ?? loadCatalog(catalogDir).adguardHome;
  if (
    spec === null ||
    !spec.upstreamSnapshotFile ||
    !spec.upstreamBaseUrl ||
    spec.upstreamLists.length === 0
  ) {
    throw new Error("AdGuard Home upstream snapshot refresh is not configured");
  }
  const entries = await resolveDomainLists({
    baseUrl: spec.upstreamBaseUrl,
    rootLists: spec.upstreamLists,
    ...(options?.fetchText !== undefined ? { fetchText: options.fetchText } : {}),
  });
  const filePath = join(catalogDir, "sources", spec.upstreamSnapshotFile);
  const existing = loadUpstreamHostSnapshot(filePath);
  if (
    existing.baseUrl === spec.upstreamBaseUrl &&
    JSON.stringify(existing.rootLists) === JSON.stringify(spec.upstreamLists) &&
    JSON.stringify(existing.entries) === JSON.stringify(entries)
  ) {
    return filePath;
  }
  const refreshedAt = (options?.now ?? new Date()).toISOString().replace(/\.\d{3}Z$/, "Z");
  const doc = {
    schemaVersion: 1,
    refreshedAt,
    baseUrl: spec.upstreamBaseUrl,
    rootLists: [...spec.upstreamLists],
    rules: entries.map((e) => ({
      kind: e.kind,
      domain: e.domain,
      sourceList: e.sourceList,
    })),
  };
  atomicWriteText(filePath, `${JSON.stringify(doc, null, 2)}\n`);
  return filePath;
}

export function snapshotToAdguardRules(snapshot: UpstreamHostSnapshot): readonly AdGuardDomainRule[] {
  return snapshot.entries.map((entry) => ({
    kind: entry.kind,
    domain: entry.domain,
    serviceId: `upstream:${entry.sourceList}`,
    serviceGroup: `Upstream ${entry.sourceList}`,
    sourceRule: `DLC:${entry.sourceList}:${entry.kind}:${entry.domain}`,
  }));
}
