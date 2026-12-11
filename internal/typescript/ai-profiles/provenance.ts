import { createHash } from "node:crypto";

import { repoUrl } from "./settings.js";
import { loadJson } from "./templates.js";
import { isPlainObject, requireNonEmptyString } from "./validation-primitives.js";

const PROVENANCE_CONFIG = "internal/config/generation/provenance.json";

export function canonicalJsonStringify(value: unknown): string {
  if (value === null) return "null";
  if (typeof value === "boolean" || typeof value === "number" || typeof value === "string") {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    return `[${value.map((item) => canonicalJsonStringify(item)).join(",")}]`;
  }
  if (typeof value === "object") {
    const record = value as Record<string, unknown>;
    const keys = Object.keys(record).sort();
    const parts: string[] = [];
    for (const key of keys) {
      const entry = record[key];
      if (entry === undefined) continue;
      parts.push(`${JSON.stringify(key)}:${canonicalJsonStringify(entry)}`);
    }
    return `{${parts.join(",")}}`;
  }
  return JSON.stringify(value);
}

export function canonicalDigest(data: unknown): string {
  const encoded = canonicalJsonStringify(data);
  return createHash("sha256").update(encoded, "utf8").digest("hex");
}

export interface ProvenanceContext {
  readonly generator: string;
  readonly repository: string;
  readonly source: string;
}

export function loadProvenance(): ProvenanceContext {
  const raw = loadJson(PROVENANCE_CONFIG);
  if (!isPlainObject(raw)) {
    throw new Error(`Invalid provenance config: ${PROVENANCE_CONFIG}`);
  }
  const generator = requireNonEmptyString(raw.generator, "provenance.generator");
  const sourcePath = requireNonEmptyString(raw.sourcePath, "provenance.sourcePath");
  const currentRepoUrl = repoUrl();
  return {
    generator,
    repository: currentRepoUrl,
    source: `${currentRepoUrl}/blob/main/${sourcePath}`,
  };
}
