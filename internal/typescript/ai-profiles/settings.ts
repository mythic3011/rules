import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { CatalogPaths } from "./paths.js";
import { loadDistribution } from "./distribution.js";
import type { DistributionCatalog } from "./types.js";

const MODULE_DIR = dirname(fileURLToPath(import.meta.url));
export const ROOT = resolve(MODULE_DIR, "../../..");

export const RULE_DIR = join(ROOT, "rule");
export const CFG_DIR = join(ROOT, "cfg");
export const YAML_DIR = join(CFG_DIR, "yaml");
export const DOCS_DIR = join(ROOT, "docs");
export const DATA_DIR = join(ROOT, "internal", "config");
export const AI_CATALOG_DIR = join(DATA_DIR, "ai-routing");
export const CATALOG_PATHS = new CatalogPaths(AI_CATALOG_DIR);
export const AI_CORE_DIR = join(AI_CATALOG_DIR, "core");
export const AI_PROJECTIONS_DIR = join(AI_CATALOG_DIR, "projections");
export const AI_CATALOGS_DIR = join(AI_CATALOG_DIR, "catalogs");
export const AI_SOURCES_DIR = join(AI_CATALOG_DIR, "sources");
export const AI_DISTRIBUTION_PATH = CATALOG_PATHS.resolve("distribution");
export const TEMPLATE_DIR = join(ROOT, "internal", "templates", "ai-routing");
export const INI_MVP_PLAN_PATH = join(ROOT, "internal", "generated", "ai-routing", "hk.ini-mvp-plan.json");

function getDistribution(): DistributionCatalog {
  return loadDistribution(AI_DISTRIBUTION_PATH);
}

export function openclashSecret(): string {
  return (process.env.OPENCLASH_SECRET ?? "").trim();
}

export function processRulesEnabled(): boolean {
  return (process.env.ENABLE_PROCESS_RULES ?? "false").toLowerCase() === "true";
}

export function repoSlug(): string {
  return getDistribution().repository;
}

export function repoUrl(): string {
  return `https://github.com/${repoSlug()}`;
}

export function baseUrl(): string {
  return getDistribution().baseUrl("rolling");
}
