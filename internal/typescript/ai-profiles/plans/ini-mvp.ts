import { readFileSync, statSync } from "node:fs";
import { resolve } from "node:path";

import {
  IniMvpPlanSchema,
  compileIniMvpPlan,
  type IniMvpPlan,
} from "../../routing/ini-mvp-plan.js";
import { DEFAULT_ROUTING_PROJECT, loadRoutingContext } from "../../routing/project/loader.js";
import { INI_MVP_PLAN_PATH } from "../settings.js";

export type { IniMvpPlan };
export { IniMvpPlanSchema };

export function accountProtectionGroupCandidates(plan: IniMvpPlan): readonly string[] {
  const protectedName = plan.accountProtection.protectedGroup;
  const group = plan.groups.find((item) => item.name === protectedName);
  if (group === undefined) {
    throw new Error("INI MVP account-protected group is missing");
  }
  return group.candidates.map((candidate) => candidate.value);
}

interface CacheEntry {
  readonly mtimeMs: number;
  readonly size: number;
  readonly plan: IniMvpPlan;
}

const planCache = new Map<string, CacheEntry>();

export function clearIniMvpPlanCache(): void {
  planCache.clear();
}

export function loadIniMvpPlanFromFile(filePath: string = INI_MVP_PLAN_PATH): IniMvpPlan {
  const resolved = resolve(filePath);
  let stat;
  try {
    stat = statSync(resolved);
  } catch (error) {
    throw new Error(`INI MVP plan is unavailable: ${filePath}`, { cause: error });
  }
  const cached = planCache.get(resolved);
  if (cached !== undefined && cached.mtimeMs === stat.mtimeMs && cached.size === stat.size) {
    return structuredClone(cached.plan);
  }
  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(resolved, "utf8")) as unknown;
  } catch (error) {
    throw new Error(`INI MVP plan is unavailable: ${filePath}`, { cause: error });
  }
  const parsed = IniMvpPlanSchema.safeParse(raw);
  if (!parsed.success) {
    const first = parsed.error.issues[0];
    throw new Error(`INI MVP plan is invalid: ${first?.message ?? parsed.error.message}`);
  }
  if (parsed.data.profile !== "hk") {
    throw new Error("INI MVP plan has an unsupported version or profile");
  }
  for (const rule of [...parsed.data.rules.beforeLegacy, ...parsed.data.rules.afterLegacy]) {
    if (rule.kind === "remote-classical") {
      const parsedUrl = new URL(rule.url);
      if (
        parsedUrl.protocol !== "https:" ||
        !parsedUrl.host ||
        parsedUrl.username ||
        parsedUrl.password ||
        parsedUrl.search ||
        parsedUrl.hash
      ) {
        throw new Error("INI MVP remote-classical URL must be credential-free HTTPS");
      }
    }
  }
  planCache.set(resolved, { mtimeMs: stat.mtimeMs, size: stat.size, plan: structuredClone(parsed.data) });
  return parsed.data;
}

/**
 * Compile the canonical INI MVP plan directly from the TypeScript routing project,
 * bypassing the legacy JSON handoff file.
 */
export async function resolveIniMvpPlan(configPath: string = DEFAULT_ROUTING_PROJECT): Promise<IniMvpPlan> {
  const context = await loadRoutingContext(configPath);
  return compileIniMvpPlan(context.config, context.projection);
}
