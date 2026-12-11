import runtimeData from "./generated/runtime-data.mjs";

export class ProfileSpecError extends Error {
  constructor(message, code = "invalid_profile_spec") {
    super(message);
    this.name = "ProfileSpecError";
    this.code = code;
  }
}

export function normalizeAlias(value) {
  return String(value ?? "")
    .trim()
    .toLocaleLowerCase("en-US")
    .normalize("NFKC")
    .replace(/[^\p{L}\p{N}]+/gu, "");
}

export function dedupe(values) {
  const seen = new Set();
  const out = [];
  for (const value of values) {
    if (seen.has(value)) continue;
    seen.add(value);
    out.push(value);
  }
  return out;
}

export function iniRuleReference(rule) {
  const value = rule?.iniValue;
  if (typeof rule?.iniKind !== "string" || typeof value !== "string" || !value) return null;
  return JSON.stringify([rule.iniKind, value]);
}

export function buildRegionAliasMap(data = runtimeData) {
  const aliases = new Map();
  for (const region of data.regions) {
    const values = [region.id, region.name, ...region.countryCodes, ...region.aliases];
    for (const value of values) {
      const key = normalizeAlias(value);
      if (!key) continue;
      const existing = aliases.get(key);
      if (existing && existing !== region.id) {
        throw new ProfileSpecError(`Ambiguous region alias: ${value}`);
      }
      aliases.set(key, region.id);
    }
  }
  return aliases;
}

// Catalog objects are treated as immutable after the first lookup.
const catalogIndexes = new WeakMap();

export function getCatalogIndex(data = runtimeData) {
  let index = catalogIndexes.get(data);
  if (index) return index;

  let regionAliasMap = null;
  let regionsById = null;
  let regionIndexById = null;
  let routableSet = null;
  let templatesByKey = null;
  let servicesByFormat = null;
  let serviceIdsByFormat = null;
  let protectedTargets = null;
  let iniRuleOwners = null;
  let serviceGroupsByKey = null;
  let iniPlanGroupNames = null;

  const ensureRegions = () => {
    if (!regionsById) {
      regionsById = new Map();
      regionIndexById = new Map();
      const regions = data.regions ?? [];
      for (let i = 0; i < regions.length; i += 1) {
        regionsById.set(regions[i].id, regions[i]);
        regionIndexById.set(regions[i].id, i);
      }
    }
  };

  index = {
    get regionAliases() {
      if (!regionAliasMap) regionAliasMap = buildRegionAliasMap(data);
      return regionAliasMap;
    },
    get regionsById() {
      ensureRegions();
      return regionsById;
    },
    get regionIndexById() {
      ensureRegions();
      return regionIndexById;
    },
    get routableSet() {
      if (!routableSet) routableSet = new Set(data.routableRegionOrder ?? []);
      return routableSet;
    },
    templateFor(outputFormat, baseProfile) {
      if (!templatesByKey) {
        templatesByKey = new Map();
        for (const item of data.templates ?? []) {
          templatesByKey.set(`${item.outputFormat}\0${item.id}`, item);
        }
      }
      return templatesByKey.get(`${outputFormat}\0${baseProfile}`);
    },
    servicesForFormat(outputFormat) {
      if (!servicesByFormat) {
        servicesByFormat = new Map();
        serviceIdsByFormat = new Map();
      }
      let list = servicesByFormat.get(outputFormat);
      if (!list) {
        list = (data.services ?? []).filter(
          (service) => Array.isArray(service.outputFormats) && service.outputFormats.includes(outputFormat),
        );
        servicesByFormat.set(outputFormat, list);
        serviceIdsByFormat.set(outputFormat, new Set(list.map((service) => service.id)));
      }
      return { services: list, serviceIds: serviceIdsByFormat.get(outputFormat) };
    },
    serviceGroupsFor(outputFormat, baseProfile) {
      if (!serviceGroupsByKey) {
        serviceGroupsByKey = new Map();
        for (const group of data.serviceGroups ?? []) {
          const key = `${group?.outputFormat}\0${group?.baseProfile}`;
          const list = serviceGroupsByKey.get(key) ?? [];
          list.push(group);
          serviceGroupsByKey.set(key, list);
        }
      }
      return serviceGroupsByKey.get(`${outputFormat}\0${baseProfile}`) ?? [];
    },
    get iniPlanGroupNames() {
      if (!iniPlanGroupNames) {
        iniPlanGroupNames = new Set();
        for (const section of data.plan?.sections ?? []) {
          if (section.type === "groups") {
            for (const group of section.groups) iniPlanGroupNames.add(group.name);
          } else if (section.type === "selectors") {
            for (const selector of section.selectors) iniPlanGroupNames.add(selector.group.name);
          }
        }
      }
      return iniPlanGroupNames;
    },
    get protectedTargets() {
      if (!protectedTargets) {
        protectedTargets = new Set([
          data.accountProtection?.protectedGroup,
          data.groups?.["high-risk-account"],
          ...(data.serviceGroups ?? []).filter((group) => group?.protected).map((group) => group.name),
        ].filter((value) => typeof value === "string" && value));
      }
      return protectedTargets;
    },
    get iniRuleOwners() {
      if (!iniRuleOwners) {
        iniRuleOwners = new Map();
        const { services } = index.servicesForFormat("ini");
        for (const service of services) {
          for (const ruleRef of service.ruleRefs ?? []) {
            const reference = iniRuleReference(ruleRef);
            if (!reference) continue;
            const serviceOwners = iniRuleOwners.get(reference) ?? new Set();
            serviceOwners.add(service.id);
            iniRuleOwners.set(reference, serviceOwners);
          }
        }
      }
      return iniRuleOwners;
    },
  };
  catalogIndexes.set(data, index);
  return index;
}

export function splitTopLevelRule(rule) {
  if (typeof rule !== "string") return null;
  const fields = [];
  let start = 0;
  let depth = 0;
  for (let index = 0; index < rule.length; index += 1) {
    const ch = rule.charCodeAt(index);
    if (ch === 40) depth += 1;
    else if (ch === 41 && depth > 0) depth -= 1;
    else if (ch === 44 && depth === 0) {
      fields.push(rule.slice(start, index));
      start = index + 1;
    }
  }
  fields.push(rule.slice(start));
  return fields;
}

export function splitRule(rule) {
  const fields = splitTopLevelRule(rule);
  if (!fields || fields.length < 2) return null;
  const targetIndex = fields.at(-1)?.trim().toLowerCase() === "no-resolve"
    ? fields.length - 2
    : fields.length - 1;
  return targetIndex > 0 ? { fields, targetIndex } : null;
}

export function ruleTarget(rule) {
  const parsed = splitRule(rule);
  return parsed?.fields[parsed.targetIndex]?.trim().replace(/^['"]|['"]$/g, "") ?? null;
}

export function ruleWithTarget(rule, target) {
  const parsed = splitRule(rule);
  if (!parsed) return rule;
  parsed.fields[parsed.targetIndex] = target;
  return parsed.fields.join(",");
}

export function yamlRuleRef(rule) {
  if (typeof rule !== "string") return null;
  const fields = rule.split(",");
  const kind = fields[0]?.trim().replace(/^['"]|['"]$/g, "").toUpperCase();
  const value = fields[1]?.trim().replace(/^['"]|['"]$/g, "");
  return kind && value ? `${kind}:${value}` : null;
}

export function combineFilter(existing, terms, positive = false) {
  if (!terms.length) return existing;
  const joined = terms.map((term) => `(?:${term})`).join("|");
  const lookahead = positive ? `(?=.*(?:${joined}))` : `(?!.*(?:${joined}))`;
  if (!existing) return `(?i)^${lookahead}.*$`;

  const body = existing.startsWith("(?i)") ? existing.slice(4) : existing;
  if (body.startsWith("^") && body.endsWith("$")) {
    return `(?i)^${lookahead}(?:${body.slice(1, -1)})$`;
  }
  return `(?i)^${lookahead}(?=.*(?:${body})).*$`;
}

export function negativeFilter(existing, blockedTerms) {
  return combineFilter(existing, blockedTerms, false);
}

export function positiveFilter(existing, allowedTerms) {
  return combineFilter(existing, allowedTerms, true);
}
