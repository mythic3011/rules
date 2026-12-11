import { readFileSync, statSync } from "node:fs";
import { resolve } from "node:path";

import { ROOT } from "./settings.js";

interface CacheEntry {
  readonly mtimeMs: number;
  readonly size: number;
  readonly text: string;
}

const textCache = new Map<string, CacheEntry>();

export function clearTemplateCaches(): void {
  textCache.clear();
}

function resolvePath(filePath: string): string {
  return resolve(ROOT, filePath);
}

export function loadText(filePath: string): string {
  const resolved = resolvePath(filePath);
  const stat = statSync(resolved);
  const cached = textCache.get(resolved);
  if (cached !== undefined && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    return cached.text;
  }
  const text = readFileSync(resolved, "utf8");
  textCache.set(resolved, { mtimeMs: stat.mtimeMs, size: stat.size, text });
  return text;
}

export function loadJson(filePath: string): unknown {
  return JSON.parse(loadText(filePath)) as unknown;
}

const TEMPLATE_TOKEN = /\$(?:(\$)|([_a-zA-Z][_a-zA-Z0-9]*)|\{([_a-zA-Z][_a-zA-Z0-9]*)\}|(.?))/g;

export function substituteTemplate(
  template: string,
  context: Readonly<Record<string, unknown>>,
): string {
  return template.replace(
    TEMPLATE_TOKEN,
    (match, escaped: string | undefined, named: string | undefined, braced: string | undefined) => {
      if (escaped !== undefined) return "$";
      const key = named ?? braced;
      if (key !== undefined) {
        if (!Object.hasOwn(context, key)) {
          throw new Error(`Missing template key: ${key}`);
        }
        return String(context[key]);
      }
      throw new Error(`Invalid template placeholder: ${match}`);
    },
  );
}

export function renderTemplate(
  filePath: string,
  context: Readonly<Record<string, unknown>>,
): string {
  return substituteTemplate(loadText(filePath), context);
}
