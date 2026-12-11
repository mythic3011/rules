export type ProviderBehavior = "classical" | "domain";
export type ProjectionName = "mihomo" | "subconverter";
export type MihomoWhen = "always" | "relaxed";
export type OutputFormat = "ini" | "yaml";
export type SnapshotKind = "exact" | "suffix" | "regex";

export const DOMAIN_PATTERN =
  /^(?=.{1,253}$)(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;

export const INI_RULESET_INTERVAL = 28800;
export const DEFAULT_REMOTE_RULE_INTERVAL = 86400;

export const ZH_HK_TERMS: Readonly<Record<string, string>> = {
  "手动选择": "手動選擇",
  "自动选择": "自動選擇",
  "全球直连": "全球直連",
  "美国节点": "美國節點",
  "日本节点": "日本節點",
  "新加坡节点": "新加坡節點",
  "台湾节点": "台灣節點",
  "韩国节点": "韓國節點",
  "漏网之鱼": "漏網之魚",
  "拒绝": "拒絕",
  "专用": "專用",
  "严格版": "嚴格版",
  "节点": "節點",
  "订阅": "訂閱",
  "转换": "轉換",
  "设置": "設定",
  "项目地址": "項目地址",
  "作者": "作者",
  "分组": "分組",
};

export function zhHk(text: string): string {
  let out = text;
  for (const [cn, hk] of Object.entries(ZH_HK_TERMS)) {
    out = out.replaceAll(cn, hk);
  }
  return out;
}

export function yamlString(value: string): string {
  return JSON.stringify(value);
}

export function indentText(text: string, spaces: number): string {
  const prefix = " ".repeat(spaces);
  return text
    .split("\n")
    .map((line) => (line ? `${prefix}${line}` : ""))
    .join("\n");
}

export function serviceAutoGroupName(serviceGroup: string): string {
  return `${serviceGroup} · 自動`;
}

export interface DnsPolicySpec {
  readonly order: number;
  readonly selector: string;
  readonly nameservers: readonly string[];
}

export interface AdGuardHomeSpec {
  readonly outputFile: string;
  readonly upstreamSnapshotFile: string | null;
  readonly upstreamBaseUrl: string | null;
  readonly upstreamLists: readonly string[];
}

export interface AdGuardDomainRule {
  readonly kind: SnapshotKind;
  readonly domain: string;
  readonly serviceId: string;
  readonly serviceGroup: string;
  readonly sourceRule: string;
}

export interface AdGuardHomePlan {
  readonly outputFile: string;
  readonly rules: readonly AdGuardDomainRule[];
  readonly snapshotRefreshedAt: string | null;
}

export interface RegionSpec {
  readonly id: string;
  readonly group: string;
  readonly filterPattern: string;
  readonly terms: string;
  readonly name: string;
  readonly countryCodes: readonly string[];
  readonly aliases: readonly string[];
  readonly keywords: readonly string[];
}

export interface ServiceAvailabilitySpec {
  readonly workingRegions: readonly string[];
  readonly blockedRegions: readonly string[];
}

export interface GeositeRuleSource {
  readonly kind: "geosite";
  readonly value: string;
}

export interface RemoteRuleSource {
  readonly kind: "remote";
  readonly providerKey: string;
  readonly url: string;
  readonly behavior: ProviderBehavior;
  readonly format: "yaml";
  readonly interval: number;
  readonly iniInterval: number;
}

export type UpstreamRuleSource = GeositeRuleSource | RemoteRuleSource;

export interface SubconverterServicePolicy {
  readonly selectorCandidates: readonly string[] | null;
  readonly selectorComments: readonly string[];
  readonly emitSelectorWhenLegacyReplaced: boolean;
  readonly ruleCluster: string | null;
}

export interface ServiceSpec {
  readonly id: string;
  readonly family: string | null;
  readonly providerKey: string;
  readonly group: string;
  readonly file: string;
  readonly upstreamRules: readonly UpstreamRuleSource[];
  readonly geosites: readonly string[];
  readonly payload: readonly string[];
  readonly regions: readonly string[];
  readonly directRelaxed: boolean;
  readonly availability: ServiceAvailabilitySpec;
  readonly dnsPolicies: readonly DnsPolicySpec[];
  readonly subconverter: SubconverterServicePolicy;
  readonly projections: ReadonlySet<ProjectionName>;
}

export interface RuleFileSpec {
  readonly id: string;
  readonly category: "privacy" | "ssh" | "gaming" | "finance" | "other";
  readonly providerKey: string;
  readonly group: string;
  readonly file: string;
  readonly renderMode: "classical" | "comment";
  readonly payload: readonly string[];
  readonly comments: readonly string[];
  readonly commentLines: readonly string[];
  readonly mihomo: boolean;
  readonly subconverterCluster: string | null;
}

export interface ProcessRuleSpec {
  readonly key: string;
  readonly providerKey: string;
  readonly file: string;
  readonly group: string;
}

export interface ExternalRouteSpec {
  readonly id: string;
  readonly kind: "RULE-SET" | "GEOSITE" | "GEOIP" | "SRC-IP-CIDR" | "MATCH";
  readonly value: string;
  readonly targetGroupKey: string;
  readonly target: string;
  readonly strictTargetGroupKey: string | null;
  readonly strictTarget: string | null;
  readonly options: readonly string[];
  readonly mihomoWhen: MihomoWhen;
  readonly providerBehavior: ProviderBehavior | null;
  readonly providerFile: string | null;
  readonly subconverterCluster: string | null;
}

export interface ProfileRouteSpec {
  readonly kind: "GEOSITE" | "GEOIP";
  readonly value: string;
  readonly target: string;
  readonly options: readonly string[];
  readonly subconverter: boolean;
}

export interface SubconverterCandidateSpec {
  readonly kind: "group-ref" | "node-filter";
  readonly value: string;
}

export interface SubconverterGroupSpec {
  readonly name: string;
  readonly candidates: readonly SubconverterCandidateSpec[];
}

export interface PolicyGroupCandidateSpec {
  readonly kind: "group-ref" | "builtin";
  readonly value: string;
}

export interface ProfilePolicyGroupSpec {
  readonly id: string;
  readonly name: string;
  readonly kind: "select";
  readonly candidates: readonly PolicyGroupCandidateSpec[];
  readonly defaultSelected: string | null;
  readonly includeProviderNodes: boolean;
  readonly mihomoWhen: MihomoWhen;
  readonly subconverter: boolean;
}

export interface ProfilePolicyGroupDecl {
  readonly id: string;
  readonly groupKey: string;
  readonly kind: "select";
  readonly candidates: readonly PolicyGroupCandidateSpec[];
  readonly defaultSelected: PolicyGroupCandidateSpec | null;
  readonly includeProviderNodes: boolean;
  readonly mihomoWhen: MihomoWhen;
  readonly subconverter: boolean;
}

export interface ProfileDocumentData {
  readonly coreGroups: Readonly<Record<string, string>>;
  readonly otherRegionGroup: string;
  readonly providerNoiseExcludeTerms: string;
  readonly aiHkExcludeTerms: string;
  readonly aiGuardGeosites: readonly string[];
  readonly dnsResolverSets: Readonly<Record<string, readonly string[]>>;
  readonly policyGroups: readonly ProfilePolicyGroupDecl[];
}

export interface Catalog {
  readonly catalogDir: string;
  readonly profileDocument: ProfileDocumentData;
  readonly groups: Readonly<Record<string, string>>;
  readonly services: readonly ServiceSpec[];
  readonly adguardHome: AdGuardHomeSpec | null;
  readonly baseDnsPolicies: readonly DnsPolicySpec[];
  readonly regions: readonly RegionSpec[];
  readonly primaryRegions: readonly RegionSpec[];
  readonly allRegionGroups: readonly string[];
  readonly aiGuardGeosites: readonly string[];
  readonly companionRulesets: readonly RuleFileSpec[];
  readonly processRulesets: readonly ProcessRuleSpec[];
  readonly processRulesWarning: readonly string[];
  readonly externalRoutes: readonly ExternalRouteSpec[];
  readonly foundationRoutes: readonly ProfileRouteSpec[];
  readonly subconverterFoundationGroups: readonly SubconverterGroupSpec[];
  readonly subconverterFinalGroup: SubconverterGroupSpec;
  readonly profilePolicyGroups: readonly ProfilePolicyGroupSpec[];
  readonly managedAiRuleFiles: ReadonlySet<string>;
  readonly providerNoiseExcludeTerms: string;
  readonly aiHkExcludeTerms: string;
  readonly providerNoiseExcludePattern: string;
  readonly providerPoolFilter: string;
  readonly aiPoolFilter: string;
  readonly knownRegionExcludePattern: string;
  readonly otherRegionFilter: string;
  group(key: string): string;
  stableGroupKeys(): readonly string[];
  stableGroupNames(): readonly string[];
}

export interface RoutingComment {
  readonly entryType: "comment";
  readonly text: string;
}

export interface RoutingRule {
  readonly entryType: "rule";
  readonly kind: string;
  readonly value: string;
  readonly target: string | null;
  readonly options: readonly string[];
  readonly providerFile: string | null;
  readonly providerBehavior: ProviderBehavior | null;
  readonly providerUrl: string | null;
  readonly providerInterval: number;
  readonly providerIniInterval: number;
}

export type RoutingEntry = RoutingComment | RoutingRule;

export interface RuleProviderPlan {
  readonly name: string;
  readonly behavior: ProviderBehavior;
  readonly url: string;
  readonly interval: number;
  readonly format: "yaml";
}

export interface ServiceRoutingPlan {
  readonly service: ServiceSpec;
  readonly regionGroups: readonly string[];
  readonly autoGroup: string;
  readonly uiProxies: readonly string[];
  readonly autoProxies: readonly string[];
}

export interface MihomoProfilePlan {
  readonly strict: boolean;
  readonly services: readonly ServiceRoutingPlan[];
  readonly manualGroupProxies: readonly string[];
  readonly fallbackGroupProxies: readonly string[];
  readonly primaryRegions: readonly RegionSpec[];
  readonly otherRegionGroup: string;
  readonly policyGroups: readonly ProfilePolicyGroupSpec[];
  readonly routingEntries: readonly RoutingEntry[];
  readonly aiRoutingEntries: readonly RoutingRule[];
  readonly ruleProviders: readonly RuleProviderPlan[];
  readonly dnsPolicies: readonly DnsPolicySpec[];
}

export type IniRuleKind = "remote-classical" | "remote-domain" | "geosite" | "geoip" | "final";

export interface IniRule {
  readonly kind: IniRuleKind;
  readonly target: string;
  readonly url: string | null;
  readonly interval: number | null;
  readonly value: string | null;
  readonly options: readonly string[];
}

export type IniRuleClusterSource = "service" | "companion" | "external";

export interface IniRuleCluster {
  readonly rules: readonly IniRule[];
  readonly source: IniRuleClusterSource | null;
}

export interface IniCandidate {
  readonly kind: "group-ref" | "node-filter";
  readonly value: string;
}

export interface IniSelectGroup {
  readonly type: "select-group";
  readonly name: string;
  readonly candidates: readonly IniCandidate[];
}

export interface IniProxyGroup {
  readonly type: "proxy-group";
  readonly name: string;
  readonly kind: "select" | "url-test" | "fallback";
  readonly candidates: readonly IniCandidate[];
  readonly filterPattern: string | null;
  readonly healthCheckUrl: string | null;
  readonly interval: number | null;
  readonly tolerance: number | null;
}

export interface IniServiceSelector {
  readonly comments: readonly string[];
  readonly group: IniSelectGroup;
}

export interface IniRulesSection {
  readonly type: "rules";
  readonly role: string;
  readonly rules: readonly IniRule[];
  readonly comments: readonly string[];
  readonly leadingBlank: boolean;
  readonly emitIfEmpty: boolean;
}

export interface IniClustersSection {
  readonly type: "clusters";
  readonly role: string;
  readonly clusters: readonly IniRuleCluster[];
  readonly leadingBlank: boolean;
  readonly blankBeforeFirst: boolean;
  readonly blankBetween: boolean;
}

export interface IniGroupsSection {
  readonly type: "groups";
  readonly role: string;
  readonly groups: readonly (IniSelectGroup | IniProxyGroup)[];
  readonly title: string;
  readonly subtitle: string | null;
  readonly blankBetweenGroups: boolean;
}

export interface IniSelectorsSection {
  readonly type: "selectors";
  readonly role: string;
  readonly selectors: readonly IniServiceSelector[];
  readonly title: string;
  readonly subtitle: string | null;
  readonly blankBetweenSelectors: boolean;
}

export type IniSection =
  | IniRulesSection
  | IniClustersSection
  | IniGroupsSection
  | IniSelectorsSection;

export interface SubconverterPlan {
  readonly sections: readonly IniSection[];
}

export interface DistributionChannel {
  readonly id: string;
  readonly type: string;
  readonly baseUrl: string;
  readonly priority: number;
  readonly enabled: boolean;
  readonly healthCheck: string | null;
  readonly immutableRevisionSupport: boolean;
  readonly versionSource: "ref" | "sha";
}

export interface DistributionArtifact {
  readonly role: string;
  readonly path: string;
}

export interface DistributionCatalog {
  readonly repository: string;
  readonly defaultRef: string;
  readonly bootstrapAlias: string;
  readonly manifestPath: string;
  readonly artifacts: readonly DistributionArtifact[];
  readonly channels: readonly DistributionChannel[];
  channel(channelId: string): DistributionChannel;
  urlFor(channelId: string, path: string, options?: { ref?: string; sha?: string }): string;
  baseUrl(channelId: string, options?: { ref?: string; sha?: string }): string;
}

export interface UpstreamSource {
  readonly id: string;
  readonly label: string;
  readonly repository: string;
  readonly trackingRef: string;
  readonly revision: string;
  readonly rawBaseUrl: string;
}

export interface UpstreamSourceManifest {
  readonly path: string;
  readonly sources: readonly UpstreamSource[];
  byId(): ReadonlyMap<string, UpstreamSource>;
  byRepository(): ReadonlyMap<string, UpstreamSource>;
}

export interface SnapshotEntry {
  readonly kind: SnapshotKind;
  readonly domain: string;
  readonly sourceList: string;
}

export interface UpstreamHostSnapshot {
  readonly refreshedAt: string;
  readonly baseUrl: string;
  readonly rootLists: readonly string[];
  readonly entries: readonly SnapshotEntry[];
}
