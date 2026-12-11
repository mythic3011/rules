import { existsSync } from "node:fs";
import { join } from "node:path";

import { loadCatalog } from "./catalog.js";
import { loadYamlUnique } from "./io-utils.js";
import { AI_CATALOGS_DIR, processRulesEnabled } from "./settings.js";
import type { Catalog } from "./types.js";
import { isPlainObject } from "./validation-primitives.js";

export function loadProcessRuleSource(options?: {
  enabled?: boolean;
  sourcePath?: string;
}): Record<string, string[]> {
  if (!(options?.enabled ?? processRulesEnabled())) {
    return {};
  }
  const sourcePath = options?.sourcePath ?? join(AI_CATALOGS_DIR, "process-rules.yaml");
  if (!existsSync(sourcePath)) {
    throw new Error(
      `Missing process rules source: ${sourcePath}. ` +
        "Create internal/config/ai-routing/catalogs/process-rules.yaml before enabling process rules.",
    );
  }
  const raw = loadYamlUnique(sourcePath);
  if (raw === null || raw === undefined) {
    return {};
  }
  if (!isPlainObject(raw)) {
    throw new Error(`Process rules source must be a mapping: ${sourcePath}`);
  }
  const categories: Record<string, string[]> = {};
  for (const [key, values] of Object.entries(raw)) {
    if (!key.trim()) {
      throw new Error(`Invalid process rules category key: ${JSON.stringify(key)}`);
    }
    if (values === null || values === undefined) {
      categories[key] = [];
      continue;
    }
    if (
      !Array.isArray(values) ||
      values.some((item) => typeof item !== "string" || !item.trim())
    ) {
      throw new Error(`Process rules category ${JSON.stringify(key)} must be a list of strings`);
    }
    categories[key] = values.map((item) => (item as string).trim());
  }
  return categories;
}

export function dedupeProcessNames(
  processRules: Readonly<Record<string, readonly string[]>>,
  catalog?: Catalog,
): Record<string, string[]> {
  const resolvedCatalog = catalog ?? loadCatalog();
  const seen = new Set<string>();
  const deduped: Record<string, string[]> = {};
  for (const spec of resolvedCatalog.processRulesets) {
    const names = [...(processRules[spec.key] ?? [])].sort((a, b) =>
      a.toLowerCase().localeCompare(b.toLowerCase()),
    );
    const uniqueNames: string[] = [];
    for (const name of names) {
      const key = name.toLowerCase();
      if (seen.has(key)) continue;
      seen.add(key);
      uniqueNames.push(name);
    }
    deduped[spec.key] = uniqueNames;
  }
  return deduped;
}
