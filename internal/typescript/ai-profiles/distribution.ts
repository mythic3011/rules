import { readFileSync, statSync } from "node:fs";
import { join, resolve } from "node:path";

import { atomicWriteText } from "./io-utils.js";
import { AI_DISTRIBUTION_PATH, ROOT } from "./settings.js";
import type {
  Catalog,
  DistributionArtifact,
  DistributionCatalog,
  DistributionChannel,
} from "./types.js";
import {
  hasExactKeys,
  isPlainObject,
  requireBool,
  requireExactInt,
  requireHttpsUrl,
  requireNonEmptyString,
  requireVersionedMapping,
} from "./validation-primitives.js";

const CHANNEL_ALIASES: Readonly<Record<string, string>> = {
  "github-raw": "raw",
  jsdelivr: "cdn",
};

const CHANNEL_KEYS = new Set([
  "id",
  "type",
  "baseUrl",
  "priority",
  "enabled",
  "healthCheck",
  "immutableRevisionSupport",
  "version",
]);

const ARTIFACT_KEYS = new Set(["role", "path"]);

const ROOT_KEYS = new Set([
  "schemaVersion",
  "repository",
  "defaultRef",
  "bootstrapAlias",
  "manifestPath",
  "artifacts",
  "channels",
]);

class DistributionCatalogImpl implements DistributionCatalog {
  public readonly repository: string;
  public readonly defaultRef: string;
  public readonly bootstrapAlias: string;
  public readonly manifestPath: string;
  public readonly artifacts: readonly DistributionArtifact[];
  public readonly channels: readonly DistributionChannel[];

  public constructor(params: {
    repository: string;
    defaultRef: string;
    bootstrapAlias: string;
    manifestPath: string;
    artifacts: readonly DistributionArtifact[];
    channels: readonly DistributionChannel[];
  }) {
    this.repository = params.repository;
    this.defaultRef = params.defaultRef;
    this.bootstrapAlias = params.bootstrapAlias;
    this.manifestPath = params.manifestPath;
    this.artifacts = params.artifacts;
    this.channels = params.channels;
  }

  public channel(channelId: string): DistributionChannel {
    const resolvedId = CHANNEL_ALIASES[channelId] ?? channelId;
    const found = this.channels.find((ch) => ch.id === resolvedId);
    if (found === undefined) {
      throw new Error(`Unknown distribution channel: ${resolvedId}`);
    }
    return found;
  }

  public artifact(role: string): DistributionArtifact {
    const found = this.artifacts.find((item) => item.role === role);
    if (found === undefined) {
      throw new Error(`Unknown distribution artifact role: ${role}`);
    }
    return found;
  }

  public urlFor(
    channelId: string,
    artifactPath: string,
    options?: { ref?: string; sha?: string },
  ): string {
    const ch = this.channel(channelId);
    if (!ch.enabled) {
      throw new Error(`Distribution source is disabled: ${channelId}`);
    }
    const version =
      ch.versionSource === "ref"
        ? (options?.ref ?? this.defaultRef)
        : (options?.sha ?? "{sha}");
    const base = ch.baseUrl
      .replaceAll("{repository}", this.repository)
      .replaceAll("{version}", version)
      .replace(/\/+$/, "");
    const cleanPath = artifactPath.replace(/^\/+/, "");
    return `${base}/${cleanPath}`;
  }

  public baseUrl(channelId: string, options?: { ref?: string; sha?: string }): string {
    const marker = "__artifact__";
    const rendered = this.urlFor(channelId, marker, options);
    return rendered.endsWith(`/${marker}`)
      ? rendered.slice(0, -(marker.length + 1))
      : rendered;
  }
}

function parseChannel(record: unknown, field: string): DistributionChannel {
  if (!isPlainObject(record) || !hasExactKeys(record, CHANNEL_KEYS)) {
    throw new Error(`Distribution channel has invalid shape: ${field}`);
  }
  const id = requireNonEmptyString(record.id, `Distribution ${field}.id`);
  const type = requireNonEmptyString(record.type, `Distribution ${field}.type`);
  const baseUrl = requireHttpsUrl(record.baseUrl, `${field}.baseUrl`);
  if (!baseUrl.includes("{repository}") || !baseUrl.includes("{version}")) {
    throw new Error(`Distribution source has invalid URL template: ${field}.baseUrl`);
  }
  const priority = requireExactInt(record.priority, `${field}.priority`, 0);
  const enabled = requireBool(record.enabled, `${field}.enabled`);
  const healthCheck =
    record.healthCheck === null
      ? null
      : requireHttpsUrl(record.healthCheck, `${field}.healthCheck`);
  const immutableRevisionSupport = requireBool(
    record.immutableRevisionSupport,
    `${field}.immutableRevisionSupport`,
  );
  const version = record.version;
  if (version !== "ref" && version !== "sha") {
    throw new Error(`Unknown distribution version source: ${field}.version`);
  }
  if (type !== "cdn" && type !== "github-raw" && type !== "mirror") {
    throw new Error(`Unknown distribution source type: ${field}.type`);
  }
  return {
    id,
    type,
    baseUrl,
    priority,
    enabled,
    healthCheck,
    immutableRevisionSupport,
    versionSource: version,
  };
}

interface DistCacheEntry {
  readonly mtimeMs: number;
  readonly size: number;
  readonly catalog: DistributionCatalog;
}

const distributionCache = new Map<string, DistCacheEntry>();

export function clearDistributionCache(): void {
  distributionCache.clear();
}

export function loadDistribution(filePath: string = AI_DISTRIBUTION_PATH): DistributionCatalog {
  const resolved = resolve(filePath);
  let stat;
  try {
    stat = statSync(resolved);
  } catch (error) {
    throw new Error(`Distribution catalog is unavailable or invalid: ${filePath}`, { cause: error });
  }
  const cached = distributionCache.get(resolved);
  if (cached !== undefined && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    return cached.catalog;
  }
  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(resolved, "utf8")) as unknown;
  } catch (error) {
    throw new Error(`Distribution catalog is unavailable or invalid: ${filePath}`, { cause: error });
  }
  const value = requireVersionedMapping(raw, {
    label: `Distribution catalog (${filePath})`,
    schemaVersion: 1,
    requiredKeys: ROOT_KEYS,
  });
  if (!Array.isArray(value.channels) || value.channels.length === 0) {
    throw new Error("Distribution catalog requires channels");
  }
  const channels = value.channels.map((item, idx) => parseChannel(item, `channels[${idx}]`));
  const ids = new Set(channels.map((ch) => ch.id));
  if (ids.size !== channels.length) {
    throw new Error("Distribution channel IDs must be unique");
  }
  for (const requiredId of ["rolling", "cdn", "raw", "immutable"]) {
    if (!ids.has(requiredId)) {
      throw new Error("Distribution catalog is missing required channels");
    }
  }
  if (!Array.isArray(value.artifacts) || value.artifacts.length === 0) {
    throw new Error("Distribution catalog requires artifacts");
  }
  const artifacts: DistributionArtifact[] = [];
  const roles = new Set<string>();
  for (let i = 0; i < value.artifacts.length; i += 1) {
    const item = value.artifacts[i];
    if (!isPlainObject(item) || !hasExactKeys(item, ARTIFACT_KEYS)) {
      throw new Error(`Distribution artifact has invalid shape: artifacts[${i}]`);
    }
    const role = requireNonEmptyString(item.role, `Distribution artifacts[${i}].role`);
    const artifactPath = requireNonEmptyString(item.path, `Distribution artifacts[${i}].path`);
    if (artifactPath.startsWith("/") || artifactPath.split("/").includes("..")) {
      throw new Error(`Distribution artifact path is not relative: artifacts[${i}].path`);
    }
    if (roles.has(role)) {
      throw new Error("Distribution artifact roles must be unique");
    }
    roles.add(role);
    artifacts.push({ role, path: artifactPath });
  }
  const catalog = new DistributionCatalogImpl({
    repository: requireNonEmptyString(value.repository, "Distribution repository"),
    defaultRef: requireNonEmptyString(value.defaultRef, "Distribution defaultRef"),
    bootstrapAlias: requireNonEmptyString(value.bootstrapAlias, "Distribution bootstrapAlias"),
    manifestPath: requireNonEmptyString(value.manifestPath, "Distribution manifestPath"),
    artifacts,
    channels,
  });
  distributionCache.set(resolved, { mtimeMs: stat.mtimeMs, size: stat.size, catalog });
  return catalog;
}

export function managedOutputPaths(options: {
  catalog: Catalog;
  distribution?: DistributionCatalog;
  includeProcessRules?: boolean;
}): readonly string[] {
  const resolvedDist = options.distribution ?? loadDistribution(AI_DISTRIBUTION_PATH);
  const paths: string[] = [
    "cfg/Custom_Clash_AI.ini",
    "cfg/yaml/Custom_Clash_AI.yaml",
    "cfg/yaml/Custom_Clash_AI_Strict.yaml",
  ];
  for (const service of options.catalog.services) {
    if (service.payload.length > 0) paths.push(`rule/${service.file}`);
  }
  for (const rule of options.catalog.companionRulesets) {
    paths.push(`rule/${rule.file}`);
  }
  if (options.includeProcessRules) {
    for (const rule of options.catalog.processRulesets) {
      paths.push(`rule/${rule.file}`);
    }
  }
  paths.push(resolvedDist.manifestPath);
  paths.push(
    "setup/openclash/install.sh",
    "shell/lib/distribution.sh",
    "README.md",
    "docs/openclash-guard.md",
  );
  return [...new Set(paths)];
}

export function managedGitPathspecs(options: {
  catalog: Catalog;
  distribution?: DistributionCatalog;
  includeProcessRules?: boolean;
}): readonly string[] {
  const resolvedDist = options.distribution ?? loadDistribution(AI_DISTRIBUTION_PATH);
  const specs: string[] = [
    "cfg/Custom_Clash_AI.ini",
    "cfg/yaml/Custom_Clash_AI.yaml",
    "cfg/yaml/Custom_Clash_AI_Strict.yaml",
    ":(glob)rule/AI_*_Classical.yaml",
  ];
  for (const rule of options.catalog.companionRulesets) {
    specs.push(`rule/${rule.file}`);
  }
  if (options.includeProcessRules) {
    for (const rule of options.catalog.processRulesets) {
      specs.push(`rule/${rule.file}`);
    }
  }
  specs.push(resolvedDist.manifestPath);
  specs.push(
    "setup/openclash/install.sh",
    "shell/lib/distribution.sh",
    "README.md",
    "docs/openclash-guard.md",
  );
  return [...new Set(specs)];
}

export function renderDistributionManifest(options: {
  catalog: Catalog;
  distribution?: DistributionCatalog;
  includeProcessRules?: boolean;
}): string {
  const resolvedDist = options.distribution ?? loadDistribution(AI_DISTRIBUTION_PATH);
  const enabledChannels = resolvedDist.channels.filter((ch) => ch.enabled);
  const artifacts = managedOutputPaths({
    catalog: options.catalog,
    distribution: resolvedDist,
    ...(options.includeProcessRules !== undefined
      ? { includeProcessRules: options.includeProcessRules }
      : {}),
  }).map((artifactPath) => {
    const urls: Record<string, string> = {};
    for (const ch of enabledChannels) {
      urls[ch.id] = resolvedDist.urlFor(ch.id, artifactPath);
    }
    return { path: artifactPath, urls };
  });
  return `${JSON.stringify(
    {
      schemaVersion: 1,
      repository: resolvedDist.repository,
      ref: resolvedDist.defaultRef,
      artifacts,
    },
    null,
    2,
  )}\n`;
}

export function writeDistributionManifest(options: {
  catalog: Catalog;
  distribution?: DistributionCatalog;
  includeProcessRules?: boolean;
}): string {
  const resolvedDist = options.distribution ?? loadDistribution(AI_DISTRIBUTION_PATH);
  const filePath = join(ROOT, resolvedDist.manifestPath);
  atomicWriteText(
    filePath,
    renderDistributionManifest({
      catalog: options.catalog,
      distribution: resolvedDist,
      ...(options.includeProcessRules !== undefined
        ? { includeProcessRules: options.includeProcessRules }
        : {}),
    }),
  );
  return filePath;
}
