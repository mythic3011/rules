import { statSync } from "node:fs";
import { join, resolve } from "node:path";

import { CatalogPaths } from "./paths.js";
import {
  type CatalogDocuments,
  type CompanionRuleDecl,
  type DnsPolicyDecl,
  type ExternalRouteDecl,
  type ProcessRuleDecl,
  type ProfileDocument,
  type ProfileRouteDecl,
  type ServiceDecl,
  type SubconverterGroupDecl,
  type UpstreamRuleDecl,
  loadCatalogDocuments,
} from "./schema.js";
import { AI_CATALOG_DIR, AI_SOURCES_DIR } from "./settings.js";
import type {
  AdGuardHomeSpec,
  Catalog,
  DnsPolicySpec,
  ExternalRouteSpec,
  PolicyGroupCandidateSpec,
  ProcessRuleSpec,
  ProfilePolicyGroupDecl,
  ProfilePolicyGroupSpec,
  ProfileRouteSpec,
  RegionSpec,
  RuleFileSpec,
  ServiceSpec,
  SubconverterCandidateSpec,
  SubconverterGroupSpec,
  UpstreamRuleSource,
  UpstreamSourceManifest,
} from "./types.js";
import { loadUpstreamSourceManifest } from "./upstream-sources.js";

function resolveDnsPolicies(
  declarations: readonly DnsPolicyDecl[],
  resolverSets: Readonly<Record<string, readonly string[]>>,
): readonly DnsPolicySpec[] {
  return declarations.map((decl) => {
    const nameservers = resolverSets[decl.resolverSet];
    if (nameservers === undefined) {
      throw new Error(`AI catalog DNS policy references unknown resolver set: ${decl.resolverSet}`);
    }
    return {
      order: decl.order,
      selector: decl.selector,
      nameservers,
    };
  });
}

function validateDnsPolicySpace(policies: readonly DnsPolicySpec[]): void {
  const orders = new Set(policies.map((p) => p.order));
  const selectors = new Set(policies.map((p) => p.selector));
  if (orders.size !== policies.length) {
    throw new Error("AI catalog DNS policy orders must be globally unique");
  }
  if (selectors.size !== policies.length) {
    throw new Error("AI catalog DNS policy selectors must be globally unique");
  }
}

function ruleFileFromDecl(value: CompanionRuleDecl, groups: Record<string, string>): RuleFileSpec {
  const group = groups[value.groupKey];
  if (group === undefined) {
    throw new Error(`Unknown companion rule group key: ${value.groupKey}`);
  }
  return {
    id: value.id,
    category: value.category,
    providerKey: value.providerKey,
    group,
    file: value.file,
    renderMode: value.renderMode,
    payload: value.payload,
    comments: value.comments,
    commentLines: value.commentLines,
    mihomo: value.mihomo,
    subconverterCluster: value.subconverterCluster,
  };
}

function processRuleFromDecl(value: ProcessRuleDecl, groups: Record<string, string>): ProcessRuleSpec {
  const group = groups[value.groupKey];
  if (group === undefined) {
    throw new Error(`Unknown process rule group key: ${value.groupKey}`);
  }
  return {
    key: value.key,
    providerKey: value.providerKey,
    file: value.file,
    group,
  };
}

function validateClusterContiguity(clusters: readonly (string | null)[], kind: string): void {
  const closed = new Set<string>();
  let active: string | null = null;
  for (const cluster of clusters) {
    if (cluster !== active) {
      if (active !== null) closed.add(active);
      if (cluster !== null && closed.has(cluster)) {
        throw new Error(`${kind} must be contiguous: ${cluster}`);
      }
      active = cluster;
    }
  }
}

function profileRouteFromDecl(value: ProfileRouteDecl, groups: Record<string, string>): ProfileRouteSpec {
  const target = groups[value.targetGroupKey];
  if (target === undefined) {
    throw new Error(`Unknown foundation route group key: ${value.targetGroupKey}`);
  }
  return {
    kind: value.kind,
    value: value.value,
    target,
    options: value.options,
    subconverter: value.subconverter,
  };
}

function subconverterGroupFromDecl(
  value: SubconverterGroupDecl,
  groups: Record<string, string>,
): SubconverterGroupSpec {
  const name = groups[value.groupKey];
  if (name === undefined) {
    throw new Error(`Unknown profile subconverter group key: ${value.groupKey}`);
  }
  const candidates: SubconverterCandidateSpec[] = value.candidates.map((cand) => {
    if (cand.kind === "group-ref") {
      const resolved = groups[cand.value];
      if (resolved === undefined) {
        throw new Error(`Unknown profile subconverter candidate group key: ${cand.value}`);
      }
      return { kind: "group-ref", value: resolved };
    }
    return { kind: "node-filter", value: cand.value };
  });
  return { name, candidates };
}

function profilePolicyGroupFromDecl(
  value: ProfilePolicyGroupDecl,
  groups: Record<string, string>,
): ProfilePolicyGroupSpec {
  const name = groups[value.groupKey];
  if (name === undefined) {
    throw new Error(`Unknown profile policy group key: ${value.groupKey}`);
  }
  const candidates: PolicyGroupCandidateSpec[] = value.candidates.map((cand) => {
    if (cand.kind === "group-ref") {
      const resolved = groups[cand.value];
      if (resolved === undefined) {
        throw new Error(`Unknown profile policy candidate group key: ${cand.value}`);
      }
      return { kind: "group-ref", value: resolved };
    }
    if (cand.value !== "DIRECT" && cand.value !== "REJECT") {
      throw new Error(`Unknown profile policy builtin candidate: ${cand.value}`);
    }
    return { kind: "builtin", value: cand.value };
  });
  let defaultSelected: string | null = null;
  if (value.defaultSelected !== null) {
    if (value.defaultSelected.kind === "group-ref") {
      const resolved = groups[value.defaultSelected.value];
      if (resolved === undefined) {
        throw new Error(
          `Unknown profile policy default-selected group key: ${value.defaultSelected.value}`,
        );
      }
      defaultSelected = resolved;
    } else {
      if (value.defaultSelected.value !== "DIRECT" && value.defaultSelected.value !== "REJECT") {
        throw new Error(
          `Unknown profile policy default-selected builtin: ${value.defaultSelected.value}`,
        );
      }
      defaultSelected = value.defaultSelected.value;
    }
  }
  return {
    id: value.id,
    name,
    kind: value.kind,
    candidates,
    defaultSelected,
    includeProviderNodes: value.includeProviderNodes,
    mihomoWhen: value.mihomoWhen,
    subconverter: value.subconverter,
  };
}

function externalRouteFromDecl(value: ExternalRouteDecl, groups: Record<string, string>): ExternalRouteSpec {
  const target = groups[value.targetGroupKey];
  if (target === undefined) {
    throw new Error(`Unknown external route group key: ${value.targetGroupKey}`);
  }
  let strictTarget: string | null = null;
  if (value.strictTargetGroupKey !== null) {
    const resolved = groups[value.strictTargetGroupKey];
    if (resolved === undefined) {
      throw new Error(`Unknown external strict route group key: ${value.strictTargetGroupKey}`);
    }
    strictTarget = resolved;
  }
  return {
    id: value.id,
    kind: value.kind,
    value: value.value,
    targetGroupKey: value.targetGroupKey,
    target,
    strictTargetGroupKey: value.strictTargetGroupKey,
    strictTarget,
    options: value.options,
    mihomoWhen: value.mihomoWhen,
    providerBehavior: value.provider?.behavior ?? null,
    providerFile: value.provider?.file ?? null,
    subconverterCluster: value.subconverterCluster,
  };
}

function resolveUpstreamRules(
  declarations: readonly UpstreamRuleDecl[],
  sourceManifest: UpstreamSourceManifest,
): readonly UpstreamRuleSource[] {
  const byId = sourceManifest.byId();
  return declarations.map((decl) => {
    if (decl.kind === "geosite") {
      return { kind: "geosite", value: decl.value };
    }
    let url: string;
    if (decl.url !== null) {
      url = decl.url;
    } else {
      const source = byId.get(decl.source ?? "");
      if (source === undefined) {
        throw new Error(`AI catalog upstream rule references unknown source: ${decl.source}`);
      }
      if (decl.path === null) {
        throw new Error("Manifest-backed upstream rule is missing path");
      }
      url = `${source.rawBaseUrl}/${source.revision}/${decl.path}`;
    }
    return {
      kind: "remote",
      providerKey: decl.providerKey,
      url,
      behavior: decl.behavior,
      format: decl.format,
      interval: decl.interval,
      iniInterval: decl.iniInterval,
    };
  });
}

function stableGroupKeys(groups: Readonly<Record<string, string>>): readonly string[] {
  return Object.keys(groups).filter((key) => key.endsWith("-stable"));
}

function serviceSelector(
  record: ServiceDecl,
  groups: Record<string, string>,
): { candidates: readonly string[] | null; comments: readonly string[] } {
  const mode = record.subconverter.selector.mode;
  if (mode === "stables") {
    const stableKeys = stableGroupKeys(groups);
    if (stableKeys.length === 0) {
      throw new Error(`AI service ${record.id} stables selector requires catalog *-stable groups`);
    }
    const rejectGroup = groups.reject;
    if (rejectGroup === undefined) {
      throw new Error(`AI service ${record.id} stables selector requires the reject group`);
    }
    return {
      candidates: [...stableKeys.map((k) => groups[k]!), rejectGroup],
      comments: record.subconverter.selector.comments,
    };
  }
  if (mode !== "fixed") {
    return { candidates: null, comments: [] };
  }
  const unknown = record.subconverter.selector.groupKeys.filter((k) => !(k in groups));
  if (unknown.length > 0) {
    throw new Error(
      `AI service ${record.id} subconverter selector references unknown group keys: ${unknown.sort().join(", ")}`,
    );
  }
  return {
    candidates: record.subconverter.selector.groupKeys.map((k) => groups[k]!),
    comments: record.subconverter.selector.comments,
  };
}

function validateProviderUniqueness(
  services: readonly ServiceSpec[],
  companionRulesets: readonly RuleFileSpec[],
  processRulesets: readonly ProcessRuleSpec[],
  externalRoutes: readonly ExternalRouteSpec[],
): void {
  const serviceKeys = new Set(services.map((s) => s.providerKey));
  const upstreamKeys = new Set<string>();
  let upstreamCount = 0;
  for (const service of services) {
    for (const source of service.upstreamRules) {
      if (source.kind === "remote") {
        upstreamCount += 1;
        if (serviceKeys.has(source.providerKey)) {
          throw new Error("AI local/upstream provider keys must not collide");
        }
        upstreamKeys.add(source.providerKey);
      }
    }
  }
  if (upstreamKeys.size !== upstreamCount) {
    throw new Error("AI upstream provider keys must be globally unique");
  }
  for (const key of upstreamKeys) serviceKeys.add(key);

  const serviceFiles = new Set(services.map((s) => s.file));
  const companionKeys = new Set(companionRulesets.map((r) => r.providerKey));
  const companionFiles = new Set(companionRulesets.map((r) => r.file));
  const processKeys = new Set(processRulesets.map((r) => r.providerKey));
  const processFiles = new Set(processRulesets.map((r) => r.file));

  for (const key of [...companionKeys, ...processKeys]) {
    if (serviceKeys.has(key)) {
      throw new Error("AI service and companion provider keys must not collide");
    }
  }
  for (const file of [...companionFiles, ...processFiles]) {
    if (serviceFiles.has(file)) {
      throw new Error("AI service and companion rule files must not collide");
    }
  }
  for (const key of processKeys) {
    if (companionKeys.has(key)) {
      throw new Error("Companion static/process provider keys must not collide");
    }
  }
  for (const file of processFiles) {
    if (companionFiles.has(file)) {
      throw new Error("Companion static/process rule files must not collide");
    }
  }
  const allCatalogKeys = new Set([...serviceKeys, ...companionKeys, ...processKeys]);
  const allCatalogFiles = new Set([...serviceFiles, ...companionFiles, ...processFiles]);
  for (const route of externalRoutes) {
    if (route.providerBehavior !== null && allCatalogKeys.has(route.value)) {
      throw new Error("External routing provider keys must not collide with catalog providers");
    }
    if (route.providerFile !== null && allCatalogFiles.has(route.providerFile)) {
      throw new Error("External routing provider files must not collide with catalog rule files");
    }
  }
}

export function compileCatalog(documents: CatalogDocuments): Catalog {
  const { profile, regions: regionsDoc, services: servicesDoc, companionRules, externalRouting } =
    documents;
  const sourceManifest = loadUpstreamSourceManifest({ catalogDir: documents.catalogDir });

  const groups: Record<string, string> = { ...profile.coreGroups, other: profile.otherRegionGroup };
  const regionById = new Map<string, RegionSpec>();
  const regionTerms = new Map<string, string>();
  for (const rec of regionsDoc.regions) {
    regionById.set(rec.id, {
      id: rec.id,
      group: rec.group,
      filterPattern: `(?i)(?:${rec.terms})`,
      terms: rec.terms,
      name: rec.name,
      countryCodes: rec.countryCodes,
      aliases: rec.aliases,
      keywords: rec.keywords,
    });
    regionTerms.set(rec.id, rec.terms);
    if (rec.id in groups && groups[rec.id] !== rec.group) {
      throw new Error(`AI region group collides with existing group key: ${rec.id}`);
    }
    groups[rec.id] = rec.group;
  }
  const primaryRegions = regionsDoc.primaryOrder.map((id) => regionById.get(id)!);
  const baseDnsPolicies = resolveDnsPolicies(profile.dnsPolicies, profile.dnsResolverSets);

  // Register service groups before resolving cross-service policy refs.
  const reservedNames = new Set(Object.values(groups));
  const registeredNames = new Map<string, ServiceDecl>();
  for (const rec of servicesDoc.services) {
    const declaredRegions = new Set([
      ...rec.regions,
      ...rec.availability.workingRegions,
      ...rec.availability.blockedRegions,
    ]);
    const unknownRegions = [...declaredRegions].filter((r) => !regionById.has(r));
    if (unknownRegions.length > 0) {
      throw new Error(
        `AI service ${rec.id} references unknown regions: ${unknownRegions.sort().join(", ")}`,
      );
    }
    if (reservedNames.has(rec.group)) {
      throw new Error(
        `AI service group name collides with an existing core or region group: ${rec.id}`,
      );
    }
    const previous = registeredNames.get(rec.group);
    if (previous !== undefined) {
      if (rec.policyId === null || rec.policyId !== previous.policyId) {
        throw new Error(`AI service group name is shared without a common policy: ${rec.group}`);
      }
      if (
        JSON.stringify([rec.regions, rec.directRelaxed, rec.subconverter]) !==
        JSON.stringify([previous.regions, previous.directRelaxed, previous.subconverter])
      ) {
        throw new Error(
          `AI service shared policy has inconsistent routing eligibility: ${rec.policyId}`,
        );
      }
    } else {
      registeredNames.set(rec.group, rec);
    }
    if (rec.id in groups && groups[rec.id] !== rec.group) {
      throw new Error(`AI service group collides with existing group key: ${rec.id}`);
    }
    groups[rec.id] = rec.group;
  }

  const routableRegions = new Set(regionsDoc.primaryOrder);
  const services: ServiceSpec[] = [];
  const closedClusters = new Set<string>();
  let activeCluster: string | null = null;

  for (const rec of servicesDoc.services) {
    const nonRoutable = rec.regions.filter((r) => !routableRegions.has(r));
    if (nonRoutable.length > 0) {
      throw new Error(
        `AI service ${rec.id} lists regions without a routable node group (only primaryOrder regions are selectable): ${nonRoutable.sort().join(", ")}`,
      );
    }
    const ruleCluster = rec.subconverter.ruleCluster;
    if (ruleCluster !== activeCluster) {
      if (activeCluster !== null) closedClusters.add(activeCluster);
      if (ruleCluster !== null && closedClusters.has(ruleCluster)) {
        throw new Error(`AI service subconverter ruleCluster must be contiguous: ${ruleCluster}`);
      }
      activeCluster = ruleCluster;
    }
    const sel = serviceSelector(rec, groups);
    const upstreamRules = resolveUpstreamRules(rec.upstreamRules, sourceManifest);
    const geosites = upstreamRules
      .filter((r): r is { readonly kind: "geosite"; readonly value: string } => r.kind === "geosite")
      .map((r) => r.value);
    const effectiveRegions =
      rec.regions.length > 0
        ? rec.regions
        : rec.availability.workingRegions.filter((r) => routableRegions.has(r));

    services.push({
      id: rec.id,
      family: rec.family,
      providerKey: rec.providerKey,
      group: rec.group,
      file: rec.file,
      upstreamRules,
      geosites,
      payload: rec.payload,
      regions: effectiveRegions,
      directRelaxed: rec.directRelaxed,
      availability: {
        workingRegions: rec.availability.workingRegions,
        blockedRegions: rec.availability.blockedRegions,
      },
      dnsPolicies: resolveDnsPolicies(rec.dnsPolicies, profile.dnsResolverSets),
      subconverter: {
        selectorCandidates: sel.candidates,
        selectorComments: sel.comments,
        emitSelectorWhenLegacyReplaced: rec.subconverter.selector.emitWhenLegacyReplaced,
        ruleCluster,
      },
      projections: rec.projections,
    });
  }

  validateDnsPolicySpace([
    ...baseDnsPolicies,
    ...services.flatMap((s) => s.dnsPolicies),
  ]);

  const knownRegionTerms = regionsDoc.primaryOrder
    .map((id) => `(?:${regionTerms.get(id)!})`)
    .join("|");
  const providerNoiseExcludePattern = `(?i)(${profile.providerNoiseExcludeTerms})`;
  const providerPoolFilter = `(?i)^(?!.*(?:${profile.providerNoiseExcludeTerms})).*$`;
  const aiPoolFilter = `(?i)^(?!.*(?:${profile.aiHkExcludeTerms}|${profile.providerNoiseExcludeTerms})).*$`;
  const knownRegionExcludePattern = `(?i)(?:${knownRegionTerms})`;
  const otherRegionFilter = `(?i)^(?!.*(?:${profile.providerNoiseExcludeTerms}|${profile.aiHkExcludeTerms}|${knownRegionTerms})).*$`;

  const companionRulesets = companionRules.rulesets.map((item) => ruleFileFromDecl(item, groups));
  validateClusterContiguity(
    companionRulesets.map((r) => r.subconverterCluster),
    "Companion rule subconverterCluster",
  );
  const processRulesets = companionRules.processRulesets.map((item) =>
    processRuleFromDecl(item, groups),
  );
  const foundationRoutes = profile.foundationRoutes.map((item) =>
    profileRouteFromDecl(item, groups),
  );
  const subconverterFoundationGroups = profile.subconverterGroups.foundation.map((item) =>
    subconverterGroupFromDecl(item, groups),
  );
  const subconverterFinalGroup = subconverterGroupFromDecl(
    profile.subconverterGroups.final,
    groups,
  );
  const profilePolicyGroups = profile.policyGroups.map((item) =>
    profilePolicyGroupFromDecl(item, groups),
  );
  const externalRoutes = externalRouting.routes.map((item) => externalRouteFromDecl(item, groups));
  validateClusterContiguity(
    externalRoutes.map((r) => r.subconverterCluster),
    "External routing subconverterCluster",
  );
  validateProviderUniqueness(services, companionRulesets, processRulesets, externalRoutes);

  const adguardHome: AdGuardHomeSpec | null =
    profile.adguardHome === null
      ? null
      : {
          outputFile: profile.adguardHome.outputFile,
          upstreamSnapshotFile: profile.adguardHome.upstreamSnapshotFile,
          upstreamBaseUrl: profile.adguardHome.upstreamBaseUrl,
          upstreamLists: profile.adguardHome.upstreamLists,
        };

  const frozenGroups: Readonly<Record<string, string>> = Object.freeze({ ...groups });
  const managedAiRuleFiles = new Set<string>([
    ...services.map((s) => s.file),
    "AI_All_Classical.yaml",
  ]);

  const profileDocument = {
    coreGroups: profile.coreGroups,
    otherRegionGroup: profile.otherRegionGroup,
    providerNoiseExcludeTerms: profile.providerNoiseExcludeTerms,
    aiHkExcludeTerms: profile.aiHkExcludeTerms,
    aiGuardGeosites: profile.aiGuardGeosites,
    dnsResolverSets: profile.dnsResolverSets,
    policyGroups: profile.policyGroups,
  };

  return {
    catalogDir: documents.catalogDir,
    profileDocument,
    groups: frozenGroups,
    services,
    adguardHome,
    baseDnsPolicies,
    regions: [...regionById.values()],
    primaryRegions,
    allRegionGroups: [...primaryRegions.map((r) => r.group), profile.otherRegionGroup],
    aiGuardGeosites: profile.aiGuardGeosites,
    companionRulesets,
    processRulesets,
    processRulesWarning: companionRules.processWarningLines,
    externalRoutes,
    foundationRoutes,
    subconverterFoundationGroups,
    subconverterFinalGroup,
    profilePolicyGroups,
    managedAiRuleFiles,
    providerNoiseExcludeTerms: profile.providerNoiseExcludeTerms,
    aiHkExcludeTerms: profile.aiHkExcludeTerms,
    providerNoiseExcludePattern,
    providerPoolFilter,
    aiPoolFilter,
    knownRegionExcludePattern,
    otherRegionFilter,
    group(key: string): string {
      const val = frozenGroups[key];
      if (val === undefined) {
        throw new Error(`Unknown catalog group key: ${key}`);
      }
      return val;
    },
    stableGroupKeys(): readonly string[] {
      return stableGroupKeys(frozenGroups);
    },
    stableGroupNames(): readonly string[] {
      return stableGroupKeys(frozenGroups).map((k) => frozenGroups[k]!);
    },
  };
}

interface CatalogCacheEntry {
  readonly signature: string;
  readonly catalog: Catalog;
}

const catalogCache = new Map<string, CatalogCacheEntry>();

export function clearCatalogCache(): void {
  catalogCache.clear();
}

function catalogSignature(catalogDir: string): string | null {
  const paths = new CatalogPaths(catalogDir);
  const upstreamPath = join(
    resolve(catalogDir) === resolve(AI_CATALOG_DIR)
      ? AI_SOURCES_DIR
      : join(catalogDir, "sources"),
    "upstream-sources.json",
  );
  const tracked = [
    paths.resolve("profile"),
    paths.resolve("regions"),
    paths.resolve("services"),
    paths.resolve("companion-rules"),
    paths.resolve("external-routing"),
    upstreamPath,
  ];
  try {
    return tracked
      .map((file) => {
        const resolved = resolve(file);
        const st = statSync(resolved);
        return `${resolved}:${st.mtimeMs}:${st.size}`;
      })
      .join("|");
  } catch {
    return null;
  }
}

export function loadCatalog(catalogDir: string = AI_CATALOG_DIR): Catalog {
  const resolvedDir = resolve(catalogDir);
  const sig = catalogSignature(resolvedDir);
  if (sig !== null) {
    const cached = catalogCache.get(resolvedDir);
    if (cached !== undefined && cached.signature === sig) {
      return cached.catalog;
    }
  }
  const catalog = compileCatalog(loadCatalogDocuments(catalogDir));
  if (sig !== null) {
    catalogCache.set(resolvedDir, { signature: sig, catalog });
  }
  return catalog;
}

export function loadProfileDocForCatalog(catalog: Catalog): ProfileDocument {
  return loadCatalogDocuments(catalog.catalogDir).profile;
}
n loadCatalogDocuments(paths.catalogDir).profile;
}
