import { readFileSync } from "node:fs";
import { basename, extname } from "node:path";

import { CatalogPaths } from "./paths.js";
import type {
  MihomoWhen,
  PolicyGroupCandidateSpec,
  ProfilePolicyGroupDecl,
  ProjectionName,
  ProviderBehavior,
} from "./types.js";
import {
  hasExactKeys,
  isPlainObject,
  requireBool,
  requireExactInt,
  requireHttpsUrl,
  requireNonEmptyString,
  requireSafeBasename,
  requireStringList,
  requireUniqueStringList,
  requireVersionedMapping,
} from "./validation-primitives.js";

export const SCHEMA_VERSION = 1;
const REQUIRED_CORE_GROUPS = new Set(["manual", "auto", "direct", "reject", "fallback"]);

export interface DnsPolicyDecl {
  readonly order: number;
  readonly selector: string;
  readonly resolverSet: string;
}

export interface AdGuardHomeDecl {
  readonly outputFile: string;
  readonly upstreamSnapshotFile: string | null;
  readonly upstreamBaseUrl: string | null;
  readonly upstreamLists: readonly string[];
}

export interface GeositeRuleDecl {
  readonly kind: "geosite";
  readonly value: string;
}

export interface RemoteRuleDecl {
  readonly kind: "remote";
  readonly providerKey: string;
  readonly url: string | null;
  readonly source: string | null;
  readonly path: string | null;
  readonly behavior: ProviderBehavior;
  readonly format: "yaml";
  readonly interval: number;
  readonly iniInterval: number;
}

export type UpstreamRuleDecl = GeositeRuleDecl | RemoteRuleDecl;

export interface ProfileRouteDecl {
  readonly kind: "GEOSITE" | "GEOIP";
  readonly value: string;
  readonly targetGroupKey: string;
  readonly options: readonly string[];
  readonly subconverter: boolean;
}

export interface SubconverterCandidateDecl {
  readonly kind: "group-ref" | "node-filter";
  readonly value: string;
}

export interface SubconverterGroupDecl {
  readonly groupKey: string;
  readonly candidates: readonly SubconverterCandidateDecl[];
}

export interface SubconverterGroupsDecl {
  readonly foundation: readonly SubconverterGroupDecl[];
  readonly final: SubconverterGroupDecl;
}

export interface ProfileDocument {
  readonly coreGroups: Readonly<Record<string, string>>;
  readonly otherRegionGroup: string;
  readonly providerNoiseExcludeTerms: string;
  readonly aiHkExcludeTerms: string;
  readonly aiGuardGeosites: readonly string[];
  readonly adguardHome: AdGuardHomeDecl | null;
  readonly dnsResolverSets: Readonly<Record<string, readonly string[]>>;
  readonly dnsPolicies: readonly DnsPolicyDecl[];
  readonly foundationRoutes: readonly ProfileRouteDecl[];
  readonly subconverterGroups: SubconverterGroupsDecl;
  readonly policyGroups: readonly ProfilePolicyGroupDecl[];
}

export interface RegionDecl {
  readonly id: string;
  readonly group: string;
  readonly terms: string;
  readonly name: string;
  readonly countryCodes: readonly string[];
  readonly aliases: readonly string[];
  readonly keywords: readonly string[];
}

export interface ServiceAvailabilityDecl {
  readonly workingRegions: readonly string[];
  readonly blockedRegions: readonly string[];
}

export interface RegionsDocument {
  readonly primaryOrder: readonly string[];
  readonly regions: readonly RegionDecl[];
}

export interface SubconverterSelectorDecl {
  readonly mode: "standard" | "fixed" | "stables";
  readonly emitWhenLegacyReplaced: boolean;
  readonly groupKeys: readonly string[];
  readonly comments: readonly string[];
}

export interface SubconverterServiceDecl {
  readonly selector: SubconverterSelectorDecl;
  readonly ruleCluster: string | null;
}

export interface ServicePolicyDecl {
  readonly group: string;
  readonly regions: readonly string[];
  readonly directRelaxed: boolean;
  readonly subconverter: SubconverterServiceDecl;
}

export interface ServiceDecl {
  readonly id: string;
  readonly providerKey: string;
  readonly group: string;
  readonly file: string;
  readonly upstreamRules: readonly UpstreamRuleDecl[];
  readonly payload: readonly string[];
  readonly regions: readonly string[];
  readonly directRelaxed: boolean;
  readonly availability: ServiceAvailabilityDecl;
  readonly dnsPolicies: readonly DnsPolicyDecl[];
  readonly subconverter: SubconverterServiceDecl;
  readonly projections: ReadonlySet<ProjectionName>;
  readonly family: string | null;
  readonly policyId: string | null;
}

export interface ServicesDocument {
  readonly services: readonly ServiceDecl[];
  readonly policies: Readonly<Record<string, ServicePolicyDecl>>;
}

export interface CompanionRuleDecl {
  readonly id: string;
  readonly category: "ssh" | "gaming" | "finance" | "privacy" | "other";
  readonly providerKey: string;
  readonly groupKey: string;
  readonly file: string;
  readonly renderMode: "classical" | "comment";
  readonly payload: readonly string[];
  readonly comments: readonly string[];
  readonly commentLines: readonly string[];
  readonly mihomo: boolean;
  readonly subconverterCluster: string | null;
}

export interface ProcessRuleDecl {
  readonly key: string;
  readonly providerKey: string;
  readonly file: string;
  readonly groupKey: string;
}

export interface CompanionRulesDocument {
  readonly rulesets: readonly CompanionRuleDecl[];
  readonly processWarningLines: readonly string[];
  readonly processRulesets: readonly ProcessRuleDecl[];
}

export interface ExternalProviderDecl {
  readonly behavior: ProviderBehavior;
  readonly file: string;
}

export interface ExternalRouteDecl {
  readonly id: string;
  readonly kind: "RULE-SET" | "GEOIP" | "SRC-IP-CIDR" | "MATCH";
  readonly value: string;
  readonly targetGroupKey: string;
  readonly strictTargetGroupKey: string | null;
  readonly options: readonly string[];
  readonly mihomoWhen: MihomoWhen;
  readonly provider: ExternalProviderDecl | null;
  readonly subconverterCluster: string | null;
}

export interface ExternalRoutingDocument {
  readonly routes: readonly ExternalRouteDecl[];
}

export interface CatalogDocuments {
  readonly catalogDir: string;
  readonly profile: ProfileDocument;
  readonly regions: RegionsDocument;
  readonly services: ServicesDocument;
  readonly companionRules: CompanionRulesDocument;
  readonly externalRouting: ExternalRoutingDocument;
}

function loadJsonDoc(
  filePath: string,
  expectedKeys: ReadonlySet<string>,
  optionalKeys?: ReadonlySet<string>,
): Record<string, unknown> {
  let raw: unknown;
  try {
    raw = JSON.parse(readFileSync(filePath, "utf8")) as unknown;
  } catch (error) {
    throw new Error(`AI catalog file is unavailable or invalid: ${filePath}`, { cause: error });
  }
  return requireVersionedMapping(raw, {
    label: `AI catalog document (${filePath})`,
    schemaVersion: SCHEMA_VERSION,
    requiredKeys: expectedKeys,
    ...(optionalKeys !== undefined ? { optionalKeys } : {}),
  });
}

function str(value: unknown, field: string): string {
  return requireNonEmptyString(value, `AI catalog ${field}`);
}

function safeBase(value: unknown, field: string): string {
  return requireSafeBasename(value, `AI catalog ${field}`);
}

function strList(value: unknown, field: string): readonly string[] {
  return requireStringList(value, `AI catalog ${field}`);
}

function uniqStrList(value: unknown, field: string): readonly string[] {
  return requireUniqueStringList(value, `AI catalog ${field}`);
}

function lineList(value: unknown, field: string): readonly string[] {
  if (!Array.isArray(value) || value.some((item) => typeof item !== "string")) {
    throw new Error(`AI catalog field must be a line list: ${field}`);
  }
  return [...value] as string[];
}

function parseDnsPolicies(value: unknown, field: string): readonly DnsPolicyDecl[] {
  if (!Array.isArray(value)) {
    throw new Error(`AI catalog DNS policies must be a list: ${field}`);
  }
  const shape = new Set(["order", "selector", "resolverSet"]);
  return value.map((record, index) => {
    const itemField = `${field}[${index}]`;
    if (!isPlainObject(record) || !hasExactKeys(record, shape)) {
      throw new Error(`AI catalog DNS policy has invalid shape: ${itemField}`);
    }
    return {
      order: requireExactInt(record.order, `AI catalog DNS policy order (${itemField})`, 1),
      selector: str(record.selector, `${itemField}.selector`),
      resolverSet: str(record.resolverSet, `${itemField}.resolverSet`),
    };
  });
}

function parseProfileRoutes(value: unknown, field: string): readonly ProfileRouteDecl[] {
  if (!Array.isArray(value) || value.length === 0) {
    throw new Error(`AI profile foundation routes must be a non-empty list: ${field}`);
  }
  const shape = new Set(["kind", "value", "targetGroupKey", "options", "subconverter"]);
  return value.map((record, index) => {
    const itemField = `${field}[${index}]`;
    if (!isPlainObject(record) || !hasExactKeys(record, shape)) {
      throw new Error(`AI profile foundation route has invalid shape: ${itemField}`);
    }
    const kind = record.kind;
    if (kind !== "GEOSITE" && kind !== "GEOIP") {
      throw new Error(`Unknown AI profile foundation route kind: ${itemField}.kind`);
    }
    const subconverter = requireBool(
      record.subconverter,
      `AI profile foundation route subconverter: ${itemField}`,
    );
    return {
      kind,
      value: str(record.value, `${itemField}.value`),
      targetGroupKey: str(record.targetGroupKey, `${itemField}.targetGroupKey`),
      options: strList(record.options, `${itemField}.options`),
      subconverter,
    };
  });
}

function parseSubconverterGroup(value: unknown, field: string): SubconverterGroupDecl {
  if (!isPlainObject(value) || !hasExactKeys(value, new Set(["groupKey", "candidates"]))) {
    throw new Error(`AI profile subconverter group has invalid shape: ${field}`);
  }
  const rawCandidates = value.candidates;
  if (!Array.isArray(rawCandidates) || rawCandidates.length === 0) {
    throw new Error(`AI profile subconverter group requires candidates: ${field}`);
  }
  const candShape = new Set(["kind", "value"]);
  const candidates: SubconverterCandidateDecl[] = [];
  const seen = new Set<string>();
  for (let i = 0; i < rawCandidates.length; i += 1) {
    const record = rawCandidates[i];
    const itemField = `${field}.candidates[${i}]`;
    if (!isPlainObject(record) || !hasExactKeys(record, candShape)) {
      throw new Error(`AI profile subconverter candidate has invalid shape: ${itemField}`);
    }
    const kind = record.kind;
    if (kind !== "group-ref" && kind !== "node-filter") {
      throw new Error(`Unknown AI profile subconverter candidate kind: ${itemField}.kind`);
    }
    const candValue = str(record.value, `${itemField}.value`);
    const key = `${kind}\0${candValue}`;
    if (seen.has(key)) {
      throw new Error(`Duplicate AI profile subconverter candidate: ${itemField}`);
    }
    seen.add(key);
    candidates.push({ kind, value: candValue });
  }
  return {
    groupKey: str(value.groupKey, `${field}.groupKey`),
    candidates,
  };
}

function parseSubconverterGroups(value: unknown): SubconverterGroupsDecl {
  if (!isPlainObject(value) || !hasExactKeys(value, new Set(["foundation", "final"]))) {
    throw new Error("AI profile subconverterGroups has invalid shape");
  }
  const rawFoundation = value.foundation;
  if (!Array.isArray(rawFoundation) || rawFoundation.length === 0) {
    throw new Error("AI profile subconverter foundation groups must be non-empty");
  }
  return {
    foundation: rawFoundation.map((rec, i) =>
      parseSubconverterGroup(rec, `subconverterGroups.foundation[${i}]`),
    ),
    final: parseSubconverterGroup(value.final, "subconverterGroups.final"),
  };
}

function parseProfilePolicyGroups(value: unknown): readonly ProfilePolicyGroupDecl[] {
  if (!Array.isArray(value)) {
    throw new Error("AI profile policyGroups must be a list");
  }
  const shape = new Set([
    "id",
    "groupKey",
    "kind",
    "candidates",
    "defaultSelected",
    "includeProviderNodes",
    "mihomoWhen",
    "subconverter",
  ]);
  const candShape = new Set(["kind", "value"]);
  const groups: ProfilePolicyGroupDecl[] = [];
  const ids = new Set<string>();
  const groupKeys = new Set<string>();
  for (let i = 0; i < value.length; i += 1) {
    const record = value[i];
    const field = `policyGroups[${i}]`;
    if (!isPlainObject(record) || !hasExactKeys(record, shape)) {
      throw new Error(`AI profile policy group has invalid shape: ${field}`);
    }
    const groupId = str(record.id, `${field}.id`);
    if (ids.has(groupId)) throw new Error(`Duplicate AI profile policy group id: ${groupId}`);
    ids.add(groupId);
    const groupKey = str(record.groupKey, `${field}.groupKey`);
    if (groupKeys.has(groupKey)) {
      throw new Error(`Duplicate AI profile policy group key: ${groupKey}`);
    }
    groupKeys.add(groupKey);
    if (record.kind !== "select") {
      throw new Error(`Unknown AI profile policy group kind: ${field}.kind`);
    }
    const mihomoWhen = record.mihomoWhen;
    if (mihomoWhen !== "relaxed" && mihomoWhen !== "always") {
      throw new Error(`Unknown AI profile policy group mihomoWhen: ${field}.mihomoWhen`);
    }
    const includeProviderNodes = requireBool(
      record.includeProviderNodes,
      `AI profile policy group flags: ${field}`,
    );
    const subconverter = requireBool(record.subconverter, `AI profile policy group flags: ${field}`);
    const rawCandidates = record.candidates;
    if (!Array.isArray(rawCandidates) || rawCandidates.length === 0) {
      throw new Error(`AI profile policy group requires candidates: ${field}`);
    }
    const candidates: PolicyGroupCandidateSpec[] = [];
    const seen = new Set<string>();
    for (let j = 0; j < rawCandidates.length; j += 1) {
      const cand = rawCandidates[j];
      const candField = `${field}.candidates[${j}]`;
      if (!isPlainObject(cand) || !hasExactKeys(cand, candShape)) {
        throw new Error(`AI profile policy group candidate has invalid shape: ${candField}`);
      }
      const candKind = cand.kind;
      if (candKind !== "builtin" && candKind !== "group-ref") {
        throw new Error(`Unknown AI profile policy group candidate kind: ${candField}.kind`);
      }
      const candValue = str(cand.value, `${candField}.value`);
      const candKey = `${candKind}\0${candValue}`;
      if (seen.has(candKey)) {
        throw new Error(`Duplicate AI profile policy group candidate: ${candField}`);
      }
      seen.add(candKey);
      candidates.push({ kind: candKind, value: candValue });
    }
    let defaultSelected: PolicyGroupCandidateSpec | null = null;
    if (record.defaultSelected !== null) {
      const def = record.defaultSelected;
      const defField = `${field}.defaultSelected`;
      if (!isPlainObject(def) || !hasExactKeys(def, candShape)) {
        throw new Error(`AI profile policy group defaultSelected has invalid shape: ${defField}`);
      }
      const defKind = def.kind;
      if (defKind !== "builtin" && defKind !== "group-ref") {
        throw new Error(`Unknown AI profile policy group defaultSelected kind: ${defField}.kind`);
      }
      const defValue = str(def.value, `${defField}.value`);
      if (!seen.has(`${defKind}\0${defValue}`)) {
        throw new Error(
          `AI profile policy group defaultSelected must reference a candidate: ${defField}`,
        );
      }
      defaultSelected = { kind: defKind, value: defValue };
    }
    groups.push({
      id: groupId,
      groupKey,
      kind: "select",
      candidates,
      defaultSelected,
      includeProviderNodes,
      mihomoWhen,
      subconverter,
    });
  }
  return groups;
}

function parseAdGuardHome(value: unknown): AdGuardHomeDecl | null {
  if (value === undefined || value === null) return null;
  if (!isPlainObject(value)) {
    throw new Error("AI profile adguardHome must be an object");
  }
  const allowed = new Set([
    "outputFile",
    "upstreamSnapshotFile",
    "upstreamBaseUrl",
    "upstreamLists",
  ]);
  const keys = Object.keys(value);
  if (keys.some((k) => !allowed.has(k)) || !("outputFile" in value)) {
    throw new Error("AI profile adguardHome has an invalid shape");
  }
  const outputFile = str(value.outputFile, "adguardHome.outputFile");
  if (basename(outputFile) !== outputFile || outputFile === "." || outputFile === "..") {
    throw new Error("AI profile adguardHome.outputFile must be a basename");
  }
  if (extname(outputFile).toLowerCase() !== ".txt") {
    throw new Error("AI profile adguardHome.outputFile must use .txt");
  }
  const upstreamFields = ["upstreamSnapshotFile", "upstreamBaseUrl", "upstreamLists"];
  const present = upstreamFields.filter((k) => k in value);
  if (present.length > 0 && present.length !== upstreamFields.length) {
    throw new Error("AI profile adguardHome upstream snapshot fields must be declared together");
  }
  if (present.length === 0) {
    return {
      outputFile,
      upstreamSnapshotFile: null,
      upstreamBaseUrl: null,
      upstreamLists: [],
    };
  }
  const snapshotFile = str(value.upstreamSnapshotFile, "adguardHome.upstreamSnapshotFile");
  if (
    basename(snapshotFile) !== snapshotFile ||
    snapshotFile === "." ||
    snapshotFile === ".." ||
    extname(snapshotFile).toLowerCase() !== ".json"
  ) {
    throw new Error("AI profile adguardHome.upstreamSnapshotFile must be a .json basename");
  }
  const baseUrl = str(value.upstreamBaseUrl, "adguardHome.upstreamBaseUrl");
  if (!baseUrl.startsWith("https://")) {
    throw new Error("AI profile adguardHome.upstreamBaseUrl must use HTTPS");
  }
  const upstreamLists = uniqStrList(value.upstreamLists, "adguardHome.upstreamLists");
  if (upstreamLists.length === 0) {
    throw new Error("AI profile adguardHome.upstreamLists must not be empty");
  }
  return {
    outputFile,
    upstreamSnapshotFile: snapshotFile,
    upstreamBaseUrl: baseUrl,
    upstreamLists,
  };
}

function parseUpstreamRuleList(value: unknown, field: string): readonly UpstreamRuleDecl[] {
  if (!Array.isArray(value)) {
    throw new Error(`AI catalog upstreamRules must be a list: ${field}`);
  }
  const rules: UpstreamRuleDecl[] = [];
  const providerKeys = new Set<string>();
  const geositeShape = new Set(["kind", "value"]);
  const common = ["kind", "providerKey", "behavior", "format", "interval", "iniInterval"];
  const urlShape = new Set([...common, "url"]);
  const manifestShape = new Set([...common, "source", "path"]);

  for (let i = 0; i < value.length; i += 1) {
    const record = value[i];
    const itemField = `${field}[${i}]`;
    if (!isPlainObject(record)) {
      throw new Error(`AI catalog upstream rule must be an object: ${itemField}`);
    }
    if (record.kind === "geosite") {
      if (!hasExactKeys(record, geositeShape)) {
        throw new Error(`AI catalog geosite source has invalid shape: ${itemField}`);
      }
      rules.push({ kind: "geosite", value: str(record.value, `${itemField}.value`) });
      continue;
    }
    if (record.kind !== "remote") {
      throw new Error(`AI catalog upstream rule kind is unsupported: ${itemField}`);
    }
    const isUrl = hasExactKeys(record, urlShape);
    const isManifest = hasExactKeys(record, manifestShape);
    if (!isUrl && !isManifest) {
      throw new Error(`AI catalog remote source has invalid shape: ${itemField}`);
    }
    const providerKey = str(record.providerKey, `${itemField}.providerKey`);
    if (providerKeys.has(providerKey)) {
      throw new Error(`Duplicate upstream provider key within service: ${providerKey}`);
    }
    providerKeys.add(providerKey);
    const behavior = record.behavior;
    if (behavior !== "classical" && behavior !== "domain") {
      throw new Error(`AI catalog upstream rule behavior is invalid: ${itemField}.behavior`);
    }
    const formatValue = str(record.format, `${itemField}.format`);
    if (formatValue !== "yaml") {
      throw new Error(
        `AI catalog upstream rule format must be yaml for YAML/INI parity: ${itemField}.format`,
      );
    }
    const interval = requireExactInt(record.interval, `${itemField}.interval`, 1);
    const iniInterval = requireExactInt(record.iniInterval, `${itemField}.iniInterval`, 1);
    const url = isUrl ? requireHttpsUrl(record.url, `${itemField}.url`) : null;
    const source = isManifest ? str(record.source, `${itemField}.source`) : null;
    const path = isManifest ? str(record.path, `${itemField}.path`) : null;
    if (path !== null) {
      const segments = path.split("/");
      if (
        path.startsWith("/") ||
        /[\\?#%]/.test(path) ||
        segments.some((s) => s === "" || s === "." || s === ".." || s.startsWith("."))
      ) {
        throw new Error(
          `AI catalog upstream rule path must be normalized and relative: ${itemField}.path`,
        );
      }
    }
    rules.push({
      kind: "remote",
      providerKey,
      url,
      source,
      path,
      behavior,
      format: "yaml",
      interval,
      iniInterval,
    });
  }
  return rules;
}

function parseProjections(value: unknown, field: string): ReadonlySet<ProjectionName> {
  if (value === undefined || value === null) {
    return new Set<ProjectionName>(["mihomo", "subconverter"]);
  }
  const list = uniqStrList(value, field);
  if (list.length === 0 || list.some((p) => p !== "mihomo" && p !== "subconverter")) {
    throw new Error(`AI catalog projections are invalid: ${field}`);
  }
  return new Set(list as ProjectionName[]);
}

export function loadProfileDocument(filePath: string): ProfileDocument {
  const value = loadJsonDoc(
    filePath,
    new Set([
      "schemaVersion",
      "coreGroups",
      "otherRegionGroup",
      "providerNoiseExcludeTerms",
      "aiHkExcludeTerms",
      "aiGuardGeosites",
      "dnsResolverSets",
      "dnsPolicies",
      "foundationRoutes",
      "subconverterGroups",
      "policyGroups",
    ]),
    new Set(["adguardHome"]),
  );
  const rawCore = value.coreGroups;
  if (!isPlainObject(rawCore)) throw new Error("AI profile coreGroups must be an object");
  const coreGroups: Record<string, string> = {};
  for (const [k, v] of Object.entries(rawCore)) {
    coreGroups[str(k, "coreGroups key")] = str(v, `coreGroups.${k}`);
  }
  for (const req of REQUIRED_CORE_GROUPS) {
    if (!(req in coreGroups)) throw new Error("AI profile is missing required core groups");
  }
  const rawResolvers = value.dnsResolverSets;
  if (!isPlainObject(rawResolvers) || Object.keys(rawResolvers).length === 0) {
    throw new Error("AI profile dnsResolverSets must be a non-empty object");
  }
  const dnsResolverSets: Record<string, readonly string[]> = {};
  for (const [k, v] of Object.entries(rawResolvers)) {
    const key = str(k, "dnsResolverSets key");
    const ns = uniqStrList(v, `dnsResolverSets.${key}`);
    if (ns.length === 0) throw new Error(`DNS resolver set must not be empty: ${key}`);
    dnsResolverSets[key] = ns;
  }
  return {
    coreGroups,
    otherRegionGroup: str(value.otherRegionGroup, "otherRegionGroup"),
    providerNoiseExcludeTerms: str(value.providerNoiseExcludeTerms, "providerNoiseExcludeTerms"),
    aiHkExcludeTerms: str(value.aiHkExcludeTerms, "aiHkExcludeTerms"),
    aiGuardGeosites: strList(value.aiGuardGeosites, "aiGuardGeosites"),
    adguardHome: parseAdGuardHome(value.adguardHome),
    dnsResolverSets,
    dnsPolicies: parseDnsPolicies(value.dnsPolicies, "dnsPolicies"),
    foundationRoutes: parseProfileRoutes(value.foundationRoutes, "foundationRoutes"),
    subconverterGroups: parseSubconverterGroups(value.subconverterGroups),
    policyGroups: parseProfilePolicyGroups(value.policyGroups),
  };
}

export function loadRegionsDocument(filePath: string): RegionsDocument {
  const value = loadJsonDoc(filePath, new Set(["schemaVersion", "primaryOrder", "regions"]));
  const primaryOrder = uniqStrList(value.primaryOrder, "primaryOrder");
  const rawRegions = value.regions;
  if (!Array.isArray(rawRegions)) throw new Error("AI regions must be a list");
  const allowedKeys = new Set(["id", "group", "terms", "name", "countryCodes", "aliases", "keywords"]);
  const regions: RegionDecl[] = [];
  const ids = new Set<string>();
  for (let i = 0; i < rawRegions.length; i += 1) {
    const record = rawRegions[i];
    const field = `regions[${i}]`;
    if (
      !isPlainObject(record) ||
      !("id" in record) ||
      !("group" in record) ||
      !("terms" in record) ||
      Object.keys(record).some((k) => !allowedKeys.has(k))
    ) {
      throw new Error(`AI region record has invalid shape: ${field}`);
    }
    const id = str(record.id, `${field}.id`);
    if (ids.has(id)) throw new Error(`Duplicate AI region id: ${id}`);
    ids.add(id);
    regions.push({
      id,
      group: str(record.group, `${field}.group`),
      terms: str(record.terms, `${field}.terms`),
      name: str(record.name ?? id.toUpperCase(), `${field}.name`),
      countryCodes: uniqStrList(record.countryCodes ?? [], `${field}.countryCodes`),
      aliases: uniqStrList(record.aliases ?? [], `${field}.aliases`),
      keywords: uniqStrList(record.keywords ?? [], `${field}.keywords`),
    });
  }
  const unknown = primaryOrder.filter((id) => !ids.has(id));
  if (unknown.length > 0) {
    throw new Error(`AI primaryOrder references unknown regions: ${unknown.sort().join(", ")}`);
  }
  return { primaryOrder, regions };
}

function parseSubconverterService(value: unknown, field: string): SubconverterServiceDecl {
  if (
    !isPlainObject(value) ||
    Object.keys(value).some((k) => k !== "selector" && k !== "ruleCluster")
  ) {
    throw new Error(`AI service subconverter policy has invalid shape: ${field}`);
  }
  let selector: SubconverterSelectorDecl = {
    mode: "standard",
    emitWhenLegacyReplaced: false,
    groupKeys: [],
    comments: [],
  };
  if (value.selector !== undefined && value.selector !== null) {
    const sel = value.selector;
    if (!isPlainObject(sel)) {
      throw new Error(`AI service subconverter selector must be an object: ${field}.selector`);
    }
    const mode = sel.mode;
    const emitWhenLegacyReplaced = requireBool(
      sel.emitWhenLegacyReplaced,
      `AI service emitWhenLegacyReplaced: ${field}.selector`,
    );
    if (mode === "standard") {
      if (!hasExactKeys(sel, new Set(["mode", "emitWhenLegacyReplaced"]))) {
        throw new Error(`Standard subconverter selector has invalid shape: ${field}.selector`);
      }
      selector = { mode: "standard", emitWhenLegacyReplaced, groupKeys: [], comments: [] };
    } else if (mode === "fixed") {
      if (!hasExactKeys(sel, new Set(["mode", "emitWhenLegacyReplaced", "groupKeys", "comments"]))) {
        throw new Error(`Fixed subconverter selector has invalid shape: ${field}.selector`);
      }
      const groupKeys = uniqStrList(sel.groupKeys, `${field}.selector.groupKeys`);
      if (groupKeys.length === 0) {
        throw new Error(`Fixed subconverter selector must declare candidates: ${field}.selector`);
      }
      selector = {
        mode: "fixed",
        emitWhenLegacyReplaced,
        groupKeys,
        comments: strList(sel.comments, `${field}.selector.comments`),
      };
    } else if (mode === "stables") {
      const allowed = new Set(["mode", "emitWhenLegacyReplaced", "comments"]);
      if (Object.keys(sel).some((k) => !allowed.has(k))) {
        throw new Error(`Stables subconverter selector has invalid shape: ${field}.selector`);
      }
      selector = {
        mode: "stables",
        emitWhenLegacyReplaced,
        groupKeys: [],
        comments: "comments" in sel ? strList(sel.comments, `${field}.selector.comments`) : [],
      };
    } else {
      throw new Error(`Unknown subconverter selector mode: ${field}.selector`);
    }
  }
  const ruleCluster = value.ruleCluster ?? null;
  if (ruleCluster !== null && (typeof ruleCluster !== "string" || ruleCluster.length === 0)) {
    throw new Error(
      `AI service ruleCluster must be null or a non-empty string: ${field}.ruleCluster`,
    );
  }
  return { selector, ruleCluster };
}

function parseAvailability(value: unknown, field: string): ServiceAvailabilityDecl {
  if (value === undefined || value === null) {
    return { workingRegions: [], blockedRegions: [] };
  }
  if (!isPlainObject(value) || !hasExactKeys(value, new Set(["workingRegions", "blockedRegions"]))) {
    throw new Error(`AI service availability has invalid shape: ${field}`);
  }
  const workingRegions = uniqStrList(value.workingRegions, `${field}.workingRegions`);
  const blockedRegions = uniqStrList(value.blockedRegions, `${field}.blockedRegions`);
  const blockedSet = new Set(blockedRegions);
  const overlap = workingRegions.filter((r) => blockedSet.has(r));
  if (overlap.length > 0) {
    throw new Error(
      `AI service availability cannot mark regions both working and blocked: ${overlap.sort().join(", ")}`,
    );
  }
  return { workingRegions, blockedRegions };
}

function parseServicePolicy(value: unknown, field: string): ServicePolicyDecl {
  if (
    !isPlainObject(value) ||
    !hasExactKeys(value, new Set(["group", "regions", "directRelaxed", "subconverter"]))
  ) {
    throw new Error(`AI service policy has invalid shape: ${field}`);
  }
  const directRelaxed = requireBool(value.directRelaxed, `AI service policy directRelaxed: ${field}`);
  const regions = uniqStrList(value.regions, `${field}.regions`);
  if (regions.length === 0) {
    throw new Error(`AI service policy must declare at least one routing region: ${field}`);
  }
  return {
    group: str(value.group, `${field}.group`),
    regions,
    directRelaxed,
    subconverter: parseSubconverterService(value.subconverter, `${field}.subconverter`),
  };
}

export function loadServicesDocument(filePath: string): ServicesDocument {
  const value = loadJsonDoc(
    filePath,
    new Set(["schemaVersion", "services"]),
    new Set(["policies"]),
  );
  const rawPolicies = value.policies ?? {};
  if (!isPlainObject(rawPolicies)) throw new Error("AI service policies must be an object");
  const policies: Record<string, ServicePolicyDecl> = {};
  for (const [id, pol] of Object.entries(rawPolicies)) {
    policies[str(id, "policies key")] = parseServicePolicy(pol, `policies.${id}`);
  }
  const rawServices = value.services;
  if (!Array.isArray(rawServices)) throw new Error("AI services must be a list");

  const baseRequired = ["id", "providerKey", "file", "payload", "dnsPolicies"];
  const routingKeys = ["group", "regions", "directRelaxed", "subconverter"];
  const allowedKeys = new Set([
    ...baseRequired,
    "geosites",
    "upstreamRules",
    "projections",
    "availability",
    "family",
    "policy",
    ...routingKeys,
  ]);
  const services: ServiceDecl[] = [];
  const ids = new Set<string>();
  const providerKeys = new Set<string>();
  const files = new Set<string>();

  for (let i = 0; i < rawServices.length; i += 1) {
    const record = rawServices[i];
    const field = `services[${i}]`;
    if (!isPlainObject(record)) throw new Error(`AI service record has invalid shape: ${field}`);
    const keys = Object.keys(record);
    if (
      baseRequired.some((k) => !(k in record)) ||
      keys.some((k) => !allowedKeys.has(k))
    ) {
      throw new Error(`AI service record has invalid shape: ${field}`);
    }
    let policyId: string | null = null;
    let group: string;
    let regions: readonly string[];
    let directRelaxed: boolean;
    let subconverter: SubconverterServiceDecl;
    if ("policy" in record) {
      if (routingKeys.some((k) => k in record)) {
        throw new Error(
          `AI service cannot combine policy reference with inline routing fields: ${field}`,
        );
      }
      policyId = str(record.policy, `${field}.policy`);
      const pol = policies[policyId];
      if (pol === undefined) {
        throw new Error(`AI service references unknown policy: ${field}.policy (${policyId})`);
      }
      group = pol.group;
      regions = pol.regions;
      directRelaxed = pol.directRelaxed;
      subconverter = pol.subconverter;
    } else {
      if (!("group" in record) || !("directRelaxed" in record) || !("subconverter" in record)) {
        throw new Error(`AI service record has invalid shape: ${field}`);
      }
      group = str(record.group, `${field}.group`);
      regions = uniqStrList(record.regions ?? [], `${field}.regions`);
      directRelaxed = requireBool(record.directRelaxed, `AI service directRelaxed: ${field}`);
      subconverter = parseSubconverterService(record.subconverter, `${field}.subconverter`);
    }
    if (("geosites" in record) === ("upstreamRules" in record)) {
      throw new Error(
        `AI service record must declare exactly one of geosites/upstreamRules: ${field}`,
      );
    }
    const id = str(record.id, `${field}.id`);
    const providerKey = str(record.providerKey, `${field}.providerKey`);
    const file = safeBase(record.file, `${field}.file`);
    if (ids.has(id) || providerKeys.has(providerKey) || files.has(file)) {
      throw new Error(`Duplicate AI service id/provider/file: ${id}`);
    }
    const upstreamRules: readonly UpstreamRuleDecl[] =
      "upstreamRules" in record
        ? parseUpstreamRuleList(record.upstreamRules, `${field}.upstreamRules`)
        : strList(record.geosites, `${field}.geosites`).map((v) => ({
            kind: "geosite" as const,
            value: v,
          }));
    ids.add(id);
    providerKeys.add(providerKey);
    files.add(file);
    services.push({
      id,
      family: "family" in record ? str(record.family, `${field}.family`) : null,
      providerKey,
      group,
      file,
      upstreamRules,
      payload: strList(record.payload, `${field}.payload`),
      regions,
      directRelaxed,
      availability: parseAvailability(record.availability, `${field}.availability`),
      dnsPolicies: parseDnsPolicies(record.dnsPolicies, `${field}.dnsPolicies`),
      subconverter,
      projections: parseProjections(record.projections, `${field}.projections`),
      policyId,
    });
  }
  return { services, policies };
}

function parseCompanionRender(value: unknown, field: string): {
  renderMode: "classical" | "comment";
  payload: readonly string[];
  comments: readonly string[];
  commentLines: readonly string[];
} {
  if (!isPlainObject(value)) throw new Error(`Companion rule render must be an object: ${field}`);
  if (value.mode === "classical") {
    if (!hasExactKeys(value, new Set(["mode", "payload", "comments"]))) {
      throw new Error(`Classical companion rule render has invalid shape: ${field}`);
    }
    return {
      renderMode: "classical",
      payload: strList(value.payload, `${field}.payload`),
      comments: strList(value.comments, `${field}.comments`),
      commentLines: [],
    };
  }
  if (value.mode === "comment") {
    if (!hasExactKeys(value, new Set(["mode", "bodyLines"]))) {
      throw new Error(`Comment companion rule render has invalid shape: ${field}`);
    }
    return {
      renderMode: "comment",
      payload: [],
      comments: [],
      commentLines: lineList(value.bodyLines, `${field}.bodyLines`),
    };
  }
  throw new Error(`Unknown companion rule render mode: ${field}`);
}

export function loadCompanionRulesDocument(filePath: string): CompanionRulesDocument {
  const value = loadJsonDoc(filePath, new Set(["schemaVersion", "rulesets", "process"]));
  const rawRulesets = value.rulesets;
  if (!Array.isArray(rawRulesets)) throw new Error("Companion rulesets must be a list");
  const expectedRuleKeys = new Set([
    "id",
    "category",
    "providerKey",
    "groupKey",
    "file",
    "render",
    "mihomo",
    "subconverterCluster",
  ]);
  const rulesets: CompanionRuleDecl[] = [];
  const ids = new Set<string>();
  const providerKeys = new Set<string>();
  const files = new Set<string>();

  for (let i = 0; i < rawRulesets.length; i += 1) {
    const record = rawRulesets[i];
    const field = `rulesets[${i}]`;
    if (!isPlainObject(record) || !hasExactKeys(record, expectedRuleKeys)) {
      throw new Error(`Companion rule record has invalid shape: ${field}`);
    }
    const id = str(record.id, `${field}.id`);
    const providerKey = str(record.providerKey, `${field}.providerKey`);
    const file = safeBase(record.file, `${field}.file`);
    if (ids.has(id) || providerKeys.has(providerKey) || files.has(file)) {
      throw new Error(`Duplicate companion rule id/provider/file: ${id}`);
    }
    ids.add(id);
    providerKeys.add(providerKey);
    files.add(file);
    const category = record.category;
    if (
      category !== "ssh" &&
      category !== "gaming" &&
      category !== "finance" &&
      category !== "privacy" &&
      category !== "other"
    ) {
      throw new Error(`Unknown companion rule category: ${field}.category`);
    }
    const mihomo = requireBool(record.mihomo, `Companion rule mihomo: ${field}.mihomo`);
    const cluster = record.subconverterCluster;
    if (cluster !== null && (typeof cluster !== "string" || cluster.length === 0)) {
      throw new Error(`Companion rule subconverterCluster must be null or non-empty: ${field}`);
    }
    const render = parseCompanionRender(record.render, `${field}.render`);
    rulesets.push({
      id,
      category,
      providerKey,
      groupKey: str(record.groupKey, `${field}.groupKey`),
      file,
      ...render,
      mihomo,
      subconverterCluster: cluster,
    });
  }

  const processDoc = value.process;
  if (!isPlainObject(processDoc) || !hasExactKeys(processDoc, new Set(["warningLines", "rulesets"]))) {
    throw new Error("Companion process rules have invalid shape");
  }
  const processWarningLines = strList(processDoc.warningLines, "process.warningLines");
  const rawProcess = processDoc.rulesets;
  if (!Array.isArray(rawProcess)) throw new Error("Companion process rulesets must be a list");
  const processShape = new Set(["key", "providerKey", "file", "groupKey"]);
  const processRulesets: ProcessRuleDecl[] = [];
  const pKeys = new Set<string>();
  const pProviders = new Set<string>();
  const pFiles = new Set<string>();
  for (let i = 0; i < rawProcess.length; i += 1) {
    const record = rawProcess[i];
    const field = `process.rulesets[${i}]`;
    if (!isPlainObject(record) || !hasExactKeys(record, processShape)) {
      throw new Error(`Companion process rule record has invalid shape: ${field}`);
    }
    const key = str(record.key, `${field}.key`);
    const providerKey = str(record.providerKey, `${field}.providerKey`);
    const file = safeBase(record.file, `${field}.file`);
    if (pKeys.has(key) || pProviders.has(providerKey) || pFiles.has(file)) {
      throw new Error(`Duplicate companion process key/provider/file: ${key}`);
    }
    pKeys.add(key);
    pProviders.add(providerKey);
    pFiles.add(file);
    processRulesets.push({
      key,
      providerKey,
      file,
      groupKey: str(record.groupKey, `${field}.groupKey`),
    });
  }
  return { rulesets, processWarningLines, processRulesets };
}

export function loadExternalRoutingDocument(filePath: string): ExternalRoutingDocument {
  const value = loadJsonDoc(filePath, new Set(["schemaVersion", "routes"]));
  const rawRoutes = value.routes;
  if (!Array.isArray(rawRoutes) || rawRoutes.length === 0) {
    throw new Error("External routing routes must be a non-empty list");
  }
  const shape = new Set([
    "id",
    "kind",
    "value",
    "targetGroupKey",
    "strictTargetGroupKey",
    "options",
    "mihomoWhen",
    "provider",
    "subconverterCluster",
  ]);
  const providerShape = new Set(["behavior", "file"]);
  const routes: ExternalRouteDecl[] = [];
  const ids = new Set<string>();
  const providerValues = new Set<string>();

  for (let i = 0; i < rawRoutes.length; i += 1) {
    const record = rawRoutes[i];
    const field = `routes[${i}]`;
    if (!isPlainObject(record) || !hasExactKeys(record, shape)) {
      throw new Error(`External routing record has invalid shape: ${field}`);
    }
    const id = str(record.id, `${field}.id`);
    if (ids.has(id)) throw new Error(`Duplicate external routing id: ${id}`);
    ids.add(id);
    const kind = record.kind;
    if (kind !== "RULE-SET" && kind !== "GEOIP" && kind !== "SRC-IP-CIDR" && kind !== "MATCH") {
      throw new Error(`Unknown external routing kind: ${field}.kind`);
    }
    const valueRaw = record.value;
    if (typeof valueRaw !== "string" || (kind !== "MATCH" && valueRaw.length === 0)) {
      throw new Error(`External routing value is invalid: ${field}.value`);
    }
    const strictTarget = record.strictTargetGroupKey;
    if (strictTarget !== null && (typeof strictTarget !== "string" || strictTarget.length === 0)) {
      throw new Error(`External routing strictTargetGroupKey must be null or non-empty: ${field}`);
    }
    const mihomoWhen = record.mihomoWhen;
    if (mihomoWhen !== "relaxed" && mihomoWhen !== "always") {
      throw new Error(`Unknown external routing mihomoWhen: ${field}.mihomoWhen`);
    }
    if (mihomoWhen === "relaxed" && strictTarget !== null) {
      throw new Error(`Relaxed-only external route cannot declare strict target: ${field}`);
    }
    let provider: ExternalProviderDecl | null = null;
    if (record.provider !== null) {
      const p = record.provider;
      if (!isPlainObject(p) || !hasExactKeys(p, providerShape)) {
        throw new Error(`External routing provider has invalid shape: ${field}.provider`);
      }
      const behavior = p.behavior;
      if (behavior !== "domain" && behavior !== "classical") {
        throw new Error(`Unknown external provider behavior: ${field}.provider`);
      }
      const file = safeBase(p.file, `${field}.provider.file`);
      if (kind !== "RULE-SET") {
        throw new Error(`Only RULE-SET external routes may declare providers: ${field}`);
      }
      if (providerValues.has(valueRaw)) {
        throw new Error(`Duplicate external provider key: ${valueRaw}`);
      }
      providerValues.add(valueRaw);
      provider = { behavior, file };
    }
    if (kind === "RULE-SET" && provider === null) {
      throw new Error(`External RULE-SET route requires a provider: ${field}`);
    }
    if (kind !== "RULE-SET" && provider !== null) {
      throw new Error(`Non-RULE-SET route cannot declare provider: ${field}`);
    }
    const cluster = record.subconverterCluster;
    if (cluster !== null && (typeof cluster !== "string" || cluster.length === 0)) {
      throw new Error(`External routing subconverterCluster must be null or non-empty: ${field}`);
    }
    const options = strList(record.options, `${field}.options`);
    if (kind === "SRC-IP-CIDR") {
      if (cluster !== null) {
        throw new Error(
          `SRC-IP-CIDR external routes are Mihomo-only and cannot declare a subconverter cluster: ${field}`,
        );
      }
      if (options.length > 0) {
        throw new Error(`SRC-IP-CIDR external routes do not accept target-IP options: ${field}`);
      }
    }
    routes.push({
      id,
      kind,
      value: valueRaw,
      targetGroupKey: str(record.targetGroupKey, `${field}.targetGroupKey`),
      strictTargetGroupKey: strictTarget,
      options,
      mihomoWhen,
      provider,
      subconverterCluster: cluster,
    });
  }
  return { routes };
}

export function loadCatalogDocuments(catalogDir: string): CatalogDocuments {
  const paths = new CatalogPaths(catalogDir);
  return {
    catalogDir,
    profile: loadProfileDocument(paths.resolve("profile")),
    regions: loadRegionsDocument(paths.resolve("regions")),
    services: loadServicesDocument(paths.resolve("services")),
    companionRules: loadCompanionRulesDocument(paths.resolve("companion-rules")),
    externalRouting: loadExternalRoutingDocument(paths.resolve("external-routing")),
  };
}
