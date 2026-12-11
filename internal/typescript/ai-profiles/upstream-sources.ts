import { readFileSync } from "node:fs";
import { join, resolve } from "node:path";

import { atomicWriteText, fetchHttpsBytes } from "./io-utils.js";
import { AI_CATALOG_DIR, AI_SOURCES_DIR } from "./settings.js";
import type { UpstreamSource, UpstreamSourceManifest } from "./types.js";
import {
  hasExactKeys,
  isPlainObject,
  requireHttpsUrl,
  requireNonEmptyString,
  requireVersionedMapping,
} from "./validation-primitives.js";

const REPOSITORY_PATTERN = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/;
const COMMIT_PATTERN = /^[0-9a-f]{40}$/;
const SOURCE_ID_PATTERN = /^[a-z][a-z0-9-]*$/;
const ROOT_KEYS = new Set(["schemaVersion", "sources"]);
const SOURCE_KEYS = new Set(["label", "repository", "trackingRef", "revision", "rawBaseUrl"]);

class UpstreamSourceManifestImpl implements UpstreamSourceManifest {
  public readonly path: string;
  public readonly sources: readonly UpstreamSource[];

  public constructor(manifestPath: string, sources: readonly UpstreamSource[]) {
    this.path = manifestPath;
    this.sources = sources;
  }

  public byId(): ReadonlyMap<string, UpstreamSource> {
    return new Map(this.sources.map((src) => [src.id, src]));
  }

  public byRepository(): ReadonlyMap<string, UpstreamSource> {
    return new Map(this.sources.map((src) => [src.repository, src]));
  }
}

export function loadUpstreamSourceManifest(options?: {
  path?: string;
  catalogDir?: string;
}): UpstreamSourceManifest {
  const catalogDir = options?.catalogDir ?? AI_CATALOG_DIR;
  const manifestPath =
    options?.path ??
    join(
      resolve(catalogDir) === resolve(AI_CATALOG_DIR)
        ? AI_SOURCES_DIR
        : join(catalogDir, "sources"),
      "upstream-sources.json",
    );

  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(manifestPath, "utf8")) as unknown;
  } catch (error) {
    throw new Error(`Upstream source manifest is unavailable: ${manifestPath}`, { cause: error });
  }
  const value = requireVersionedMapping(raw, {
    label: "Upstream source manifest",
    schemaVersion: 1,
    requiredKeys: ROOT_KEYS,
  });
  if (!isPlainObject(value.sources) || Object.keys(value.sources).length === 0) {
    throw new Error("Upstream source manifest must declare at least one source");
  }
  const sources: UpstreamSource[] = [];
  const repositories = new Set<string>();
  for (const [sourceId, entry] of Object.entries(value.sources)) {
    if (!SOURCE_ID_PATTERN.test(sourceId)) {
      throw new Error(`Invalid upstream source id: ${sourceId}`);
    }
    if (!isPlainObject(entry) || !hasExactKeys(entry, SOURCE_KEYS)) {
      throw new Error(`Upstream source ${sourceId} has an unknown or incomplete shape`);
    }
    const label = requireNonEmptyString(entry.label, `Upstream source ${sourceId}.label`);
    const repository = entry.repository;
    const trackingRef = entry.trackingRef;
    const revision = entry.revision;
    if (typeof repository !== "string" || !REPOSITORY_PATTERN.test(repository)) {
      throw new Error(`Upstream source ${sourceId} has an invalid repository`);
    }
    if (repositories.has(repository)) {
      throw new Error(`Duplicate upstream repository ownership: ${repository}`);
    }
    repositories.add(repository);
    if (typeof trackingRef !== "string" || !trackingRef || /\s/.test(trackingRef)) {
      throw new Error(`Upstream source ${sourceId} has an invalid trackingRef`);
    }
    if (typeof revision !== "string" || !COMMIT_PATTERN.test(revision)) {
      throw new Error(`Upstream source ${sourceId} revision must be a lowercase 40-hex commit`);
    }
    const rawBaseUrl = requireHttpsUrl(entry.rawBaseUrl, `Upstream source ${sourceId}.rawBaseUrl`, {
      allowQuery: false,
      allowFragment: false,
    }).replace(/\/+$/, "");
    sources.push({
      id: sourceId,
      label,
      repository,
      trackingRef,
      revision,
      rawBaseUrl,
    });
  }
  return new UpstreamSourceManifestImpl(manifestPath, sources);
}

async function defaultFetchJson(url: string): Promise<unknown> {
  const bytes = await fetchHttpsBytes(url, {
    timeoutMs: 30_000,
    headers: {
      Accept: "application/vnd.github+json",
      "User-Agent": "mythic3011-rules-upstream-refresh",
    },
  });
  return JSON.parse(bytes.toString("utf8")) as unknown;
}

export async function refreshUpstreamSourceManifest(options?: {
  catalogDir?: string;
  fetchJson?: (url: string) => Promise<unknown>;
}): Promise<string> {
  const manifest = loadUpstreamSourceManifest(
    options?.catalogDir !== undefined ? { catalogDir: options.catalogDir } : undefined,
  );
  const fetchJson = options?.fetchJson ?? defaultFetchJson;
  const doc = JSON.parse(readFileSync(manifest.path, "utf8")) as {
    schemaVersion: number;
    sources: Record<string, Record<string, unknown>>;
  };
  let changed = false;

  for (const source of manifest.sources) {
    const [owner = "", repo = ""] = source.repository.split("/", 2);
    const url = `https://api.github.com/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/commits/${encodeURIComponent(source.trackingRef)}`;
    const response = await fetchJson(url);
    const sha = isPlainObject(response) ? response.sha : undefined;
    if (typeof sha !== "string" || !COMMIT_PATTERN.test(sha)) {
      throw new Error(`GitHub returned an invalid commit for upstream source ${source.id}`);
    }
    if (sha === source.revision) continue;
    const entry = doc.sources[source.id];
    if (entry) {
      entry.revision = sha;
      changed = true;
    }
  }

  if (changed) {
    atomicWriteText(manifest.path, `${JSON.stringify(doc, null, 2)}\n`);
  }
  return manifest.path;
}
