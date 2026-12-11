import { existsSync, readFileSync, statSync } from "node:fs";
import { extname, relative, resolve } from "node:path";

import { CATALOG_PATHS, ROOT } from "./settings.js";
import type { OutputFormat } from "./types.js";
import {
  isPlainObject,
  requireBool,
  requireNonEmptyString,
  requireVersionedMapping,
} from "./validation-primitives.js";

export const PROFILE_TEMPLATE_ID_RE = /^[a-z0-9][a-z0-9-]{0,62}$/;
export const DEFAULT_PROFILE_TEMPLATE = "ai-balanced";

export interface ProfileTemplate {
  readonly id: string;
  readonly outputFormat: OutputFormat;
  readonly path: string;
  readonly name: string;
  readonly description: string;
  readonly supportsProfileOptions: boolean;
  readonly dnsEgressGroup: string | null;
}

export class ProfileTemplateRegistry {
  public readonly defaultByFormat: Readonly<Record<OutputFormat, string>>;
  public readonly templates: readonly ProfileTemplate[];
  private readonly byKey: ReadonlyMap<string, ProfileTemplate>;

  public constructor(
    defaultByFormat: Readonly<Record<OutputFormat, string>>,
    templates: readonly ProfileTemplate[],
    byKey: ReadonlyMap<string, ProfileTemplate>,
  ) {
    this.defaultByFormat = defaultByFormat;
    this.templates = templates;
    this.byKey = byKey;
  }

  public get(outputFormat: OutputFormat, templateId: string): ProfileTemplate {
    const found = this.byKey.get(`${outputFormat}\0${templateId}`);
    if (found === undefined) {
      throw new Error(`Unknown ${outputFormat} profile template: ${templateId}`);
    }
    return found;
  }

  public forFormat(outputFormat: OutputFormat): readonly ProfileTemplate[] {
    return this.templates.filter((t) => t.outputFormat === outputFormat);
  }
}

interface CacheEntry {
  readonly mtimeMs: number;
  readonly size: number;
  readonly registry: ProfileTemplateRegistry;
}

const templateCache = new Map<string, CacheEntry>();

export function clearProfileTemplateCache(): void {
  templateCache.clear();
}

export function loadProfileTemplateRegistry(filePath?: string): ProfileTemplateRegistry {
  const resolved = resolve(filePath ?? CATALOG_PATHS.resolve("profile-templates"));
  const stat = statSync(resolved);
  const cached = templateCache.get(resolved);
  if (cached !== undefined && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    return cached.registry;
  }

  const raw = JSON.parse(readFileSync(resolved, "utf8")) as unknown;
  const doc = requireVersionedMapping(raw, {
    label: "Profile template catalog",
    schemaVersion: 1,
  });
  const entries = doc.templates;
  const defaults = doc.defaultByFormat;
  if (!Array.isArray(entries) || !isPlainObject(defaults)) {
    throw new Error("Profile template catalog must define templates and defaults");
  }

  const resolvedRoot = resolve(ROOT);
  const templates: ProfileTemplate[] = [];
  const byKey = new Map<string, ProfileTemplate>();

  for (const entry of entries) {
    if (!isPlainObject(entry)) {
      throw new Error("Profile template entries must be objects");
    }
    const templateId = entry.id;
    const outputFormat = entry.outputFormat;
    if (typeof templateId !== "string" || !PROFILE_TEMPLATE_ID_RE.test(templateId)) {
      throw new Error("Profile template ID is invalid");
    }
    if (outputFormat !== "ini" && outputFormat !== "yaml") {
      throw new Error(`Unsupported profile output format: ${String(outputFormat)}`);
    }
    const relativePath = requireNonEmptyString(
      entry.path,
      `Profile template path (${templateId})`,
    );
    const name = requireNonEmptyString(entry.name, `Profile template name (${templateId})`);
    const description = entry.description;
    if (typeof description !== "string") {
      throw new Error(`Profile template metadata is incomplete: ${templateId}`);
    }
    const supportsProfileOptions = requireBool(
      entry.supportsProfileOptions,
      `Profile template option metadata (${templateId})`,
    );
    const dnsEgressGroupRaw = entry.dnsEgressGroup ?? null;
    if (
      dnsEgressGroupRaw !== null &&
      (outputFormat !== "yaml" || typeof dnsEgressGroupRaw !== "string" || !dnsEgressGroupRaw)
    ) {
      throw new Error(`Profile template DNS egress group is invalid: ${templateId}`);
    }
    if (outputFormat === "yaml" && !supportsProfileOptions && dnsEgressGroupRaw === null) {
      throw new Error(`Static YAML template must declare its DNS egress group: ${templateId}`);
    }
    const sourcePath = resolve(resolvedRoot, relativePath);
    const rel = relative(resolvedRoot, sourcePath);
    if (
      rel.startsWith("..") ||
      !existsSync(sourcePath) ||
      !statSync(sourcePath).isFile()
    ) {
      throw new Error(`Profile template path is not a checked-in file: ${relativePath}`);
    }
    const expectedSuffix = outputFormat === "ini" ? ".ini" : ".yaml";
    if (extname(sourcePath) !== expectedSuffix) {
      throw new Error(`Profile template path does not match ${outputFormat}: ${relativePath}`);
    }
    const key = `${outputFormat}\0${templateId}`;
    if (byKey.has(key)) {
      throw new Error(`Duplicate profile template: ${outputFormat}/${templateId}`);
    }
    const template: ProfileTemplate = {
      id: templateId,
      outputFormat,
      path: relativePath,
      name,
      description,
      supportsProfileOptions,
      dnsEgressGroup: dnsEgressGroupRaw,
    };
    templates.push(template);
    byKey.set(key, template);
  }

  const defaultKeys = Object.keys(defaults);
  if (defaultKeys.length !== 2 || !("ini" in defaults) || !("yaml" in defaults)) {
    throw new Error("Profile template defaults must cover INI and YAML");
  }
  for (const fmt of ["ini", "yaml"] as const) {
    const defId = defaults[fmt];
    if (typeof defId !== "string" || !byKey.has(`${fmt}\0${defId}`)) {
      throw new Error(`Unknown default profile template: ${fmt}/${String(defId)}`);
    }
  }

  const registry = new ProfileTemplateRegistry(
    { ini: defaults.ini as string, yaml: defaults.yaml as string },
    templates,
    byKey,
  );
  templateCache.set(resolved, { mtimeMs: stat.mtimeMs, size: stat.size, registry });
  return registry;
}
