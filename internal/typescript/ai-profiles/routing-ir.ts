import { baseUrl } from "./settings.js";
import {
  DEFAULT_REMOTE_RULE_INTERVAL,
  INI_RULESET_INTERVAL,
  type IniRule,
  type IniRuleCluster,
  type ProviderBehavior,
  type RoutingRule,
  type RuleProviderPlan,
} from "./types.js";

export { INI_RULESET_INTERVAL };

export function rulesetRule(
  providerKey: string,
  target: string,
  providerFile: string,
  providerBehavior: ProviderBehavior = "classical",
): RoutingRule {
  return {
    entryType: "rule",
    kind: "RULE-SET",
    value: providerKey,
    target,
    options: [],
    providerFile,
    providerBehavior,
    providerUrl: null,
    providerInterval: DEFAULT_REMOTE_RULE_INTERVAL,
    providerIniInterval: INI_RULESET_INTERVAL,
  };
}

export function projectRuleProvider(rule: RoutingRule, currentBaseUrl?: string): RuleProviderPlan {
  if (rule.kind !== "RULE-SET" || rule.providerBehavior === null) {
    throw new Error("RULE-SET provider projection requires provider metadata");
  }
  let url: string;
  if (rule.providerUrl !== null) {
    url = rule.providerUrl;
  } else if (rule.providerFile !== null) {
    url = `${currentBaseUrl ?? baseUrl()}/rule/${rule.providerFile}`;
  } else {
    throw new Error("RULE-SET provider projection requires provider URL or file");
  }
  return {
    name: rule.value,
    behavior: rule.providerBehavior,
    url,
    interval: rule.providerInterval,
    format: "yaml",
  };
}

export function projectIniRule(rule: RoutingRule, currentBaseUrl?: string): IniRule {
  if (rule.target === null) {
    throw new Error(`Subconverter projection requires a target: ${rule.kind},${rule.value}`);
  }
  if (rule.kind === "RULE-SET") {
    if (rule.providerBehavior === null) {
      throw new Error("RULE-SET subconverter projection requires provider metadata");
    }
    let url: string;
    let interval: number;
    if (rule.providerUrl !== null) {
      url = rule.providerUrl;
      interval = rule.providerIniInterval;
    } else if (rule.providerFile !== null) {
      url = `${currentBaseUrl ?? baseUrl()}/rule/${rule.providerFile}`;
      interval = INI_RULESET_INTERVAL;
    } else {
      throw new Error("RULE-SET subconverter projection requires provider URL or file");
    }
    return {
      kind: rule.providerBehavior === "domain" ? "remote-domain" : "remote-classical",
      target: rule.target,
      url,
      interval,
      value: null,
      options: [],
    };
  }
  if (rule.kind === "GEOSITE") {
    return {
      kind: "geosite",
      target: rule.target,
      url: null,
      interval: null,
      value: rule.value,
      options: [],
    };
  }
  if (rule.kind === "GEOIP") {
    return {
      kind: "geoip",
      target: rule.target,
      url: null,
      interval: null,
      value: rule.value,
      options: rule.options,
    };
  }
  if (rule.kind === "MATCH") {
    return {
      kind: "final",
      target: rule.target,
      url: null,
      interval: null,
      value: null,
      options: [],
    };
  }
  throw new Error(`Unsupported subconverter routing projection: ${rule.kind}`);
}

export function clusterIniRules(
  projections: readonly (readonly [string | null, readonly RoutingRule[]])[],
  options: { emitUnclustered: boolean; currentBaseUrl?: string },
): readonly IniRuleCluster[] {
  const clusters: IniRuleCluster[] = [];
  let activeCluster: string | null = null;
  let activeRules: IniRule[] = [];

  const flush = (): void => {
    if (activeRules.length > 0) {
      clusters.push({ rules: activeRules, source: null });
    }
    activeCluster = null;
    activeRules = [];
  };

  for (const [cluster, routingRules] of projections) {
    const projected = routingRules.map((r) => projectIniRule(r, options.currentBaseUrl));
    if (cluster === null) {
      flush();
      if (options.emitUnclustered) {
        clusters.push({ rules: projected, source: null });
      }
      continue;
    }
    if (activeCluster !== null && activeCluster !== cluster) {
      flush();
    }
    activeCluster = cluster;
    activeRules.push(...projected);
  }
  flush();
  return clusters;
}
