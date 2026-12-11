import { basename } from "node:path";

export function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function hasExactKeys(
  value: Record<string, unknown>,
  expected: ReadonlySet<string>,
): boolean {
  const keys = Object.keys(value);
  if (keys.length !== expected.size) return false;
  return keys.every((key) => expected.has(key));
}

export function requireNonEmptyString(value: unknown, label: string): string {
  if (typeof value !== "string" || value.trim().length === 0) {
    throw new Error(`${label} must be a non-empty string`);
  }
  return value;
}

export function requireSafeBasename(value: unknown, label: string): string {
  const text = requireNonEmptyString(value, label);
  if (basename(text) !== text || text === "." || text === ".." || text.includes("/") || text.includes("\\")) {
    throw new Error(`${label} must be a safe basename`);
  }
  return text;
}

export function requireBool(value: unknown, label: string): boolean {
  if (typeof value !== "boolean") {
    throw new Error(`${label} must be a boolean`);
  }
  return value;
}

export function requireExactInt(value: unknown, label: string, minimum = 0): number {
  if (typeof value !== "number" || !Number.isInteger(value) || value < minimum) {
    throw new Error(`${label} must be an integer >= ${minimum}`);
  }
  return value;
}

export function requireStringList(value: unknown, label: string): readonly string[] {
  if (!Array.isArray(value)) {
    throw new Error(`${label} must be a list of non-empty strings`);
  }
  const out: string[] = [];
  for (let i = 0; i < value.length; i += 1) {
    const item = value[i];
    if (typeof item !== "string" || item.trim().length === 0) {
      throw new Error(`${label}[${i}] must be a non-empty string`);
    }
    out.push(item);
  }
  return out;
}

export function requireUniqueStringList(value: unknown, label: string): readonly string[] {
  const list = requireStringList(value, label);
  if (new Set(list).size !== list.length) {
    throw new Error(`${label} must not contain duplicates`);
  }
  return list;
}

export function requireLineList(value: unknown, label: string): readonly string[] {
  if (!Array.isArray(value) || value.some((item) => typeof item !== "string")) {
    throw new Error(`${label} must be a list of strings`);
  }
  return [...value];
}

export function requireHttpsUrl(
  value: unknown,
  label: string,
  options?: { allowQuery?: boolean; allowFragment?: boolean },
): string {
  const text = requireNonEmptyString(value, label);
  let parsed: URL;
  try {
    parsed = new URL(text);
  } catch {
    throw new Error(`${label} must be a valid HTTPS URL`);
  }
  if (parsed.protocol !== "https:" || !parsed.hostname) {
    throw new Error(`${label} must use HTTPS with a host`);
  }
  if (parsed.username || parsed.password) {
    throw new Error(`${label} must not embed credentials`);
  }
  if (options?.allowQuery === false && parsed.search) {
    throw new Error(`${label} must not include a query string`);
  }
  if (options?.allowFragment === false && parsed.hash) {
    throw new Error(`${label} must not include a URL fragment`);
  }
  return text;
}

export function requireVersionedMapping(
  value: unknown,
  options: {
    label: string;
    schemaVersion: number;
    requiredKeys?: ReadonlySet<string>;
    optionalKeys?: ReadonlySet<string>;
  },
): Record<string, unknown> {
  if (!isPlainObject(value)) {
    throw new Error(`${options.label} must be an object`);
  }
  if (value.schemaVersion !== options.schemaVersion) {
    throw new Error(`${options.label} must have schemaVersion ${options.schemaVersion}`);
  }
  if (options.requiredKeys !== undefined) {
    const allowed = new Set(options.requiredKeys);
    if (options.optionalKeys) {
      for (const key of options.optionalKeys) allowed.add(key);
    }
    for (const key of options.requiredKeys) {
      if (!(key in value)) {
        throw new Error(`${options.label} is missing required key: ${key}`);
      }
    }
    for (const key of Object.keys(value)) {
      if (!allowed.has(key)) {
        throw new Error(`${options.label} has unknown key: ${key}`);
      }
    }
  }
  return value;
}
