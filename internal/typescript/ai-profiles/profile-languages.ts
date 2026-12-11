import { readFileSync, statSync } from "node:fs";
import { resolve } from "node:path";

import { CATALOG_PATHS } from "./settings.js";
import { hasExactKeys, isPlainObject, requireVersionedMapping } from "./validation-primitives.js";

export type ProfileLanguage = "en" | "zh-Hant" | "zh-Hans";

const EXPECTED_LANGUAGES = new Set<string>(["en", "zh-Hant", "zh-Hans"]);
const EXPECTED_ENTRY_KEYS = new Set([
  "header",
  "footer",
  "sections",
  "optionalProviderNotes",
  "yaml",
]);
const EXPECTED_YAML_COPY = new Set([
  "header",
  "titles",
  "policyNotes",
  "optionalProviderNotes",
  "comments",
]);
const EXPECTED_YAML_COMMENTS = new Set([
  "profileMarker",
  "description",
  "generated",
  "secretWarning",
  "sections",
]);
const EXPECTED_YAML_SECTIONS = new Set([
  "ports",
  "proxyProviders",
  "geodata",
  "logging",
  "profile",
  "tun",
  "proxyGroups",
  "rules",
  "ruleProviders",
]);

export interface YamlLanguageCopy {
  readonly header: readonly string[];
  readonly titles: Readonly<{ balanced: string; strict: string }>;
  readonly policyNotes: Readonly<{ balanced: readonly string[]; strict: readonly string[] }>;
  readonly optionalProviderNotes: Readonly<{ adblock: string; customRuleProviders: string }>;
  readonly comments: Readonly<{
    profileMarker: string;
    description: readonly string[];
    generated: string;
    secretWarning: string;
    sections: Readonly<Record<string, string>>;
  }>;
}

export interface ProfileLanguageEntry {
  readonly header: readonly string[];
  readonly footer: readonly string[];
  readonly sections: Readonly<Record<string, string>>;
  readonly optionalProviderNotes: Readonly<{ adblock: string; customRuleProviders: string }>;
  readonly yaml: YamlLanguageCopy;
}

export interface ProfileLanguagesCatalog {
  readonly defaultLanguage: ProfileLanguage;
  readonly languages: Readonly<Record<ProfileLanguage, ProfileLanguageEntry>>;
}

function hasUnsafeControls(value: string): boolean {
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i);
    if (code < 0x20 || (code >= 0x7f && code <= 0x9f) || code === 0x2028 || code === 0x2029) {
      return true;
    }
  }
  return false;
}

function isYamlComment(value: unknown): value is string {
  return typeof value === "string" && value.startsWith("#") && !hasUnsafeControls(value);
}

function isIniComment(value: unknown): value is string {
  return typeof value === "string" && value.startsWith(";") && !hasUnsafeControls(value);
}

function isSafeText(value: unknown, allowEmpty = false): value is string {
  return typeof value === "string" && (allowEmpty || value.length > 0) && !hasUnsafeControls(value);
}

interface CacheEntry {
  readonly mtimeMs: number;
  readonly size: number;
  readonly catalog: ProfileLanguagesCatalog;
}

const langCache = new Map<string, CacheEntry>();

export function clearProfileLanguagesCache(): void {
  langCache.clear();
}

export function loadProfileLanguages(filePath?: string): ProfileLanguagesCatalog {
  const resolved = resolve(filePath ?? CATALOG_PATHS.resolve("profile-languages"));
  const stat = statSync(resolved);
  const cached = langCache.get(resolved);
  if (cached !== undefined && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    return cached.catalog;
  }

  const raw = JSON.parse(readFileSync(resolved, "utf8")) as unknown;
  const doc = requireVersionedMapping(raw, {
    label: "Profile language catalog",
    schemaVersion: 1,
  });
  const defaultLanguage = doc.defaultLanguage;
  const rawLanguages = doc.languages;
  if (!isPlainObject(rawLanguages) || !hasExactKeys(rawLanguages, EXPECTED_LANGUAGES)) {
    throw new Error("Profile language catalog must define en, zh-Hant, and zh-Hans");
  }
  if (typeof defaultLanguage !== "string" || !EXPECTED_LANGUAGES.has(defaultLanguage)) {
    throw new Error("Profile language catalog default is unknown");
  }

  const parsed = {} as Record<ProfileLanguage, ProfileLanguageEntry>;
  for (const [language, entry] of Object.entries(rawLanguages)) {
    if (!isPlainObject(entry) || !hasExactKeys(entry, EXPECTED_ENTRY_KEYS)) {
      throw new Error(`Profile language entry is invalid: ${language}`);
    }
    const { header, footer, sections, optionalProviderNotes: iniNotes, yaml: yamlCopy } = entry;
    if (!Array.isArray(header) || header.length === 0 || header.some((l) => !isSafeText(l))) {
      throw new Error(`Profile language header is invalid: ${language}`);
    }
    if (!Array.isArray(footer) || footer.length === 0 || footer.some((l) => !isIniComment(l))) {
      throw new Error(
        `Profile language footer must contain semicolon-prefixed comments: ${language}`,
      );
    }
    if (
      !isPlainObject(sections) ||
      Object.entries(sections).some(([k, v]) => !isSafeText(k) || !isSafeText(v))
    ) {
      throw new Error(`Profile language section names are invalid: ${language}`);
    }
    if (
      !isPlainObject(iniNotes) ||
      !hasExactKeys(iniNotes, new Set(["adblock", "customRuleProviders"])) ||
      Object.values(iniNotes).some((v) => !isIniComment(v))
    ) {
      throw new Error(`Profile INI provider notes must contain safe comment lines: ${language}`);
    }
    if (!isPlainObject(yamlCopy) || !hasExactKeys(yamlCopy, EXPECTED_YAML_COPY)) {
      throw new Error(`Profile YAML language entry is invalid: ${language}`);
    }
    const {
      header: yamlHeader,
      titles,
      policyNotes,
      optionalProviderNotes: yamlNotes,
      comments,
    } = yamlCopy;
    if (
      !Array.isArray(yamlHeader) ||
      yamlHeader.length === 0 ||
      yamlHeader.some((l) => !isYamlComment(l))
    ) {
      throw new Error(`Profile YAML header must contain safe comment lines: ${language}`);
    }
    if (
      !isPlainObject(titles) ||
      !hasExactKeys(titles, new Set(["balanced", "strict"])) ||
      Object.values(titles).some((t) => !isSafeText(t))
    ) {
      throw new Error(`Profile YAML titles are invalid: ${language}`);
    }
    if (
      !isPlainObject(policyNotes) ||
      !hasExactKeys(policyNotes, new Set(["balanced", "strict"])) ||
      Object.values(policyNotes).some(
        (lines) => !Array.isArray(lines) || lines.length === 0 || lines.some((l) => !isYamlComment(l)),
      )
    ) {
      throw new Error(`Profile YAML policy notes must contain safe comment lines: ${language}`);
    }
    if (
      !isPlainObject(yamlNotes) ||
      !hasExactKeys(yamlNotes, new Set(["adblock", "customRuleProviders"])) ||
      Object.values(yamlNotes).some((v) => !isYamlComment(v))
    ) {
      throw new Error(`Profile YAML provider notes must contain safe comment lines: ${language}`);
    }
    if (!isPlainObject(comments) || !hasExactKeys(comments, EXPECTED_YAML_COMMENTS)) {
      throw new Error(`Profile YAML comments are invalid: ${language}`);
    }
    const { profileMarker, description, generated, secretWarning, sections: secComments } = comments;
    if (
      !isYamlComment(profileMarker) ||
      !isYamlComment(generated) ||
      !isYamlComment(secretWarning) ||
      !Array.isArray(description) ||
      description.length === 0 ||
      description.some((l) => !isYamlComment(l)) ||
      !isPlainObject(secComments) ||
      !hasExactKeys(secComments, EXPECTED_YAML_SECTIONS) ||
      Object.values(secComments).some((l) => !isYamlComment(l))
    ) {
      throw new Error(`Profile YAML comment lines are invalid: ${language}`);
    }
    parsed[language as ProfileLanguage] = {
      header: [...(header as string[])],
      footer: [...(footer as string[])],
      sections: { ...(sections as Record<string, string>) },
      optionalProviderNotes: {
        adblock: iniNotes.adblock as string,
        customRuleProviders: iniNotes.customRuleProviders as string,
      },
      yaml: {
        header: [...(yamlHeader as string[])],
        titles: {
          balanced: titles.balanced as string,
          strict: titles.strict as string,
        },
        policyNotes: {
          balanced: [...(policyNotes.balanced as string[])],
          strict: [...(policyNotes.strict as string[])],
        },
        optionalProviderNotes: {
          adblock: yamlNotes.adblock as string,
          customRuleProviders: yamlNotes.customRuleProviders as string,
        },
        comments: {
          profileMarker,
          description: [...(description as string[])],
          generated,
          secretWarning,
          sections: { ...(secComments as Record<string, string>) },
        },
      },
    };
  }

  const catalog: ProfileLanguagesCatalog = {
    defaultLanguage: defaultLanguage as ProfileLanguage,
    languages: parsed,
  };
  langCache.set(resolved, { mtimeMs: stat.mtimeMs, size: stat.size, catalog });
  return catalog;
}
