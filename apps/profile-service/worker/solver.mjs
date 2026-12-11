import runtimeData from "./generated/runtime-data.mjs";
import {
  ProfileSpecError,
  buildRegionAliasMap,
  combineFilter,
  dedupe,
  getCatalogIndex,
  iniRuleReference,
  negativeFilter,
  normalizeAlias,
  positiveFilter,
} from "./policy-primitives.mjs";

export const CUSTOM_RULE_PROVIDER_LIMITS = Object.freeze({
  maxProviders: 10,
  maxUrlLength: 2048,
});

const CUSTOM_RULE_PROVIDER_UNSAFE_URL_RE = /[,`\\\s\p{Cc}\u2028\u2029]/u;

export {
  ProfileSpecError,
  buildRegionAliasMap,
  combineFilter,
  getCatalogIndex,
  negativeFilter,
  positiveFilter,
};

export function canonicalizeRegion(value, data = runtimeData) {
  const key = normalizeAlias(value);
  if (!key) throw new ProfileSpecError("Region value cannot be empty", "empty_region");
  const region = getCatalogIndex(data).regionAliases.get(key);
  if (!region) throw new ProfileSpecError(`Unknown region: ${value}`, "unknown_region");
  return region;
}

function canonicalizeMany(values, data, field = "Region") {
  if (!Array.isArray(values)) {
    throw new ProfileSpecError(`${field} fields must be arrays`, "invalid_option_list");
  }
  return dedupe(values.map((value) => canonicalizeRegion(value, data)));
}

function canonicalizeServices(values, data, field, outputFormat) {
  if (!Array.isArray(values)) {
    throw new ProfileSpecError(`${field} must be an array`, "invalid_option_list");
  }
  const { serviceIds: known } = getCatalogIndex(data).servicesForFormat(outputFormat);
  return dedupe(values.map((value) => {
    if (typeof value !== "string" || !value.trim()) {
      throw new ProfileSpecError("Service IDs must be non-empty strings", "invalid_service");
    }
    const serviceId = value.trim();
    if (!known.has(serviceId)) {
      throw new ProfileSpecError(`Unknown service: ${value}`, "unknown_service");
    }
    return serviceId;
  }));
}

const BLOCKED_CUSTOM_RULE_HOSTS = new Set(["localhost", "localhost.localdomain", "ip6-localhost", "ip6-loopback"]);
const BLOCKED_CUSTOM_RULE_SUFFIXES = [".localhost", ".local", ".internal", ".arpa"];

function parseIpv4Quad(host) {
  const parts = host.split(".");
  if (parts.length !== 4) return null;
  const octets = [];
  for (const part of parts) {
    if (!/^\d{1,3}$/u.test(part)) return null;
    const value = Number(part);
    if (!Number.isInteger(value) || value < 0 || value > 255) return null;
    octets.push(value);
  }
  return octets;
}

function isBlockedIpv4(octets) {
  const [a, b, c] = octets;
  return (
    a === 0
    || a === 10
    || (a === 100 && b >= 64 && b <= 127)
    || a === 127
    || (a === 169 && b === 254)
    || (a === 172 && b >= 16 && b <= 31)
    || (a === 192 && b === 0 && (c === 0 || c === 2))
    || (a === 192 && b === 168)
    || (a === 198 && (b === 18 || b === 19))
    || (a === 198 && b === 51 && c === 100)
    || (a === 203 && b === 0 && c === 113)
    || a >= 224
  );
}

function parseIpv6Words(host) {
  const parts = host.split("::");
  if (parts.length > 2) return null;
  const parseSide = (text) => {
    if (!text) return [];
    const tokens = text.split(":");
    const words = [];
    for (let i = 0; i < tokens.length; i += 1) {
      const token = tokens[i];
      if (i === tokens.length - 1 && token.includes(".")) {
        const ipv4 = parseIpv4Quad(token);
        if (!ipv4) return null;
        words.push((ipv4[0] << 8) | ipv4[1], (ipv4[2] << 8) | ipv4[3]);
      } else if (/^[0-9a-f]{1,4}$/u.test(token)) {
        words.push(Number.parseInt(token, 16));
      } else {
        return null;
      }
    }
    return words;
  };
  const head = parseSide(parts[0]);
  if (!head) return null;
  if (parts.length === 1) return head.length === 8 ? head : null;
  const tail = parseSide(parts[1]);
  if (!tail) return null;
  const missing = 8 - head.length - tail.length;
  if (missing < 1) return null;
  return [...head, ...Array(missing).fill(0), ...tail];
}

function isBlockedIpv6(host) {
  const zoneIndex = host.indexOf("%");
  const clean = zoneIndex >= 0 ? host.slice(0, zoneIndex) : host;
  const words = parseIpv6Words(clean);
  if (!words) return true;
  if (words.slice(0, 7).every((w) => w === 0) && (words[7] === 0 || words[7] === 1)) return true;
  if ((words[0] & 0xfe00) === 0xfc00) return true; // fc00::/7 ULA
  if ((words[0] & 0xffc0) === 0xfe80) return true; // fe80::/10 link-local
  if ((words[0] & 0xffc0) === 0xfec0) return true; // fec0::/10 deprecated site-local
  if ((words[0] & 0xff00) === 0xff00) return true; // ff00::/8 multicast
  if (words[0] === 0x0100 && words.slice(1, 4).every((w) => w === 0)) return true; // 100::/64 discard
  if (words[0] === 0x2001 && words[1] === 0x0db8) return true; // 2001:db8::/32 documentation
  if (words[0] === 0x0064 && (words[1] === 0xff9b || words[1] === 0x00ff)) return true; // NAT64
  if (words.slice(0, 5).every((w) => w === 0) && words[5] === 0xffff) {
    return isBlockedIpv4([words[6] >> 8, words[6] & 0xff, words[7] >> 8, words[7] & 0xff]);
  }
  return false;
}

function isBlockedCustomRuleHost(hostname) {
  const host = hostname.toLowerCase().replace(/\.$/u, "").replace(/^\[|\]$/gu, "");
  if (!host || BLOCKED_CUSTOM_RULE_HOSTS.has(host)) return true;
  if (BLOCKED_CUSTOM_RULE_SUFFIXES.some((suffix) => host.endsWith(suffix))) return true;
  const ipv4 = parseIpv4Quad(host);
  if (ipv4) return isBlockedIpv4(ipv4);
  if (host.includes(":")) return isBlockedIpv6(host);
  return false;
}

function normalizeCustomRuleProviders(values) {
  if (!Array.isArray(values)) {
    throw new ProfileSpecError("customRuleProviders must be an array", "invalid_custom_rule_providers");
  }
  if (values.length > CUSTOM_RULE_PROVIDER_LIMITS.maxProviders) {
    throw new ProfileSpecError(
      `customRuleProviders exceeds the limit of ${CUSTOM_RULE_PROVIDER_LIMITS.maxProviders}`,
      "too_many_custom_rule_providers",
    );
  }
  return values.map((provider, index) => {
    const at = `customRuleProviders[${index}]`;
    if (!provider || typeof provider !== "object" || Array.isArray(provider)) {
      throw new ProfileSpecError(`${at} must be an object`, "invalid_custom_rule_provider");
    }
    for (const key of Object.keys(provider)) {
      if (!["url", "behavior", "target"].includes(key)) {
        throw new ProfileSpecError(`Unknown ${at} field: ${key}`, "unknown_custom_rule_provider_field");
      }
    }
    const { url, behavior, target } = provider;
    if (
      typeof url !== "string" || !url || url.length > CUSTOM_RULE_PROVIDER_LIMITS.maxUrlLength
      || url !== url.trim() || !isWellFormedUnicode(url)
      || CUSTOM_RULE_PROVIDER_UNSAFE_URL_RE.test(url) || url.includes("#")
    ) {
      throw new ProfileSpecError(`${at}.url is invalid or too long`, "invalid_custom_rule_provider_url");
    }
    let parsedUrl;
    try {
      parsedUrl = new URL(url);
    } catch {
      throw new ProfileSpecError(`${at}.url must be an absolute HTTPS URL`, "invalid_custom_rule_provider_url");
    }
    const authority = url.match(/^https:\/\/([^/?#]*)/iu)?.[1];
    if (
      parsedUrl.protocol !== "https:" || !parsedUrl.hostname || parsedUrl.username || parsedUrl.password
      || parsedUrl.hash || typeof authority !== "string" || authority.includes("@")
      || (parsedUrl.port && parsedUrl.port !== "443")
      || isBlockedCustomRuleHost(parsedUrl.hostname)
    ) {
      throw new ProfileSpecError(`${at}.url must use a public HTTPS host without credentials or a fragment`, "invalid_custom_rule_provider_url");
    }
    if (behavior !== "classical" && behavior !== "domain") {
      throw new ProfileSpecError(`${at}.behavior must be classical or domain`, "invalid_custom_rule_provider");
    }
    if (target !== "reject" && target !== "direct" && target !== "proxy") {
      throw new ProfileSpecError(`${at}.target must be reject, direct, or proxy`, "invalid_custom_rule_provider");
    }
    return { url, behavior, target };
  });
}

const SERVICE_GROUP_NAME_UNSAFE_RE = /[,`\[\]\\\p{Cc}\u2028\u2029]/u;
const SERVICE_GROUP_ROUTE_RE = /^[a-z][a-z0-9-]*$/;

function isWellFormedUnicode(value) {
  for (let index = 0; index < value.length; index += 1) {
    const unit = value.charCodeAt(index);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      const next = value.charCodeAt(index + 1);
      if (next < 0xdc00 || next > 0xdfff) return false;
      index += 1;
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      return false;
    }
  }
  return true;
}

function serviceGroupLimits(data) {
  const limits = data.serviceGroupLimits;
  if (
    !limits || !Number.isInteger(limits.maxGroups) || limits.maxGroups < 1
    || !Number.isInteger(limits.maxNameLength) || limits.maxNameLength < 1
    || !Number.isInteger(limits.maxIdLength) || limits.maxIdLength < 1
    || !Number.isInteger(limits.maxRoutesPerGroup) || limits.maxRoutesPerGroup < 1
  ) {
    throw new ProfileSpecError("Service group limits are unavailable", "invalid_profile_data");
  }
  return limits;
}

function metadataServiceGroups(data, outputFormat, baseProfile) {
  if (!Array.isArray(data.serviceGroups)) return [];
  return data.serviceGroups.filter((group) => (
    group?.outputFormat === outputFormat && group?.baseProfile === baseProfile
  ));
}

function serviceGroupCatalog(data, outputFormat, baseProfile, profile) {
  if (!Array.isArray(data.serviceGroups)) {
    throw new ProfileSpecError("Service group metadata is unavailable", "invalid_profile_data");
  }
  const index = getCatalogIndex(data);
  const catalog = index.serviceGroupsFor(outputFormat, baseProfile);
  if (!catalog.length) {
    throw new ProfileSpecError("Service group metadata is unavailable for this output format", "invalid_profile_data");
  }
  if (
    !Array.isArray(data.reservedGroupNames)
    || data.reservedGroupNames.some((name) => typeof name !== "string")
    || !data.serviceGroupRouteLabels
    || typeof data.serviceGroupRouteLabels !== "object"
    || Array.isArray(data.serviceGroupRouteLabels)
    || Object.values(data.serviceGroupRouteLabels).some((name) => typeof name !== "string" || !name)
  ) {
    throw new ProfileSpecError("Service group registry metadata is invalid", "invalid_profile_data");
  }

  const { services, serviceIds: knownServices } = index.servicesForFormat(outputFormat);
  const knownRegions = index.regionsById;
  const specialRoutes = new Set(Object.keys(data.serviceGroupRouteLabels ?? {}));
  const serviceSource = new Map();
  const protectedEntries = [];
  const sourceNames = new Set();
  const definedGroupNames = outputFormat === "ini"
    ? index.iniPlanGroupNames
    : new Set((profile?.["proxy-groups"] ?? []).map((group) => group.name));
  for (const entry of catalog) {
    if (
      typeof entry.id !== "string" || !/^[a-z0-9][a-z0-9-]*$/.test(entry.id)
      || typeof entry.name !== "string" || !entry.name.trim()
      || !Array.isArray(entry.serviceIds) || !entry.serviceIds.length
      || !Array.isArray(entry.defaultRoutes) || !Array.isArray(entry.allowedRoutes)
      || typeof entry.protected !== "boolean"
    ) {
      throw new ProfileSpecError("Service group metadata is invalid", "invalid_profile_data");
    }
    if (sourceNames.has(entry.name)) {
      throw new ProfileSpecError("Service group metadata contains duplicate names", "invalid_profile_data");
    }
    sourceNames.add(entry.name);
    if (entry.protected) protectedEntries.push(entry);
    const memberIds = new Set();
    for (const serviceId of entry.serviceIds) {
      if (typeof serviceId !== "string" || !knownServices.has(serviceId) || memberIds.has(serviceId) || serviceSource.has(serviceId)) {
        throw new ProfileSpecError("Service group metadata has invalid service membership", "invalid_profile_data");
      }
      memberIds.add(serviceId);
      serviceSource.set(serviceId, entry);
    }
    const allowed = new Set(entry.allowedRoutes);
    if (
      allowed.size !== entry.allowedRoutes.length
      || !allowed.has("reject")
      || entry.allowedRoutes.some((route) => typeof route !== "string" || (!specialRoutes.has(route) && !knownRegions.has(route)))
      || entry.defaultRoutes.some((route) => !allowed.has(route))
      || entry.allowedRoutes.some((route) => typeof serviceRouteGroupName(route, data) !== "string")
      || (allowed.has("default") && (
        typeof entry.defaultRouteGroup !== "string" || !entry.defaultRouteGroup
        || !definedGroupNames.has(entry.defaultRouteGroup)
      ))
    ) {
      throw new ProfileSpecError("Service group metadata has invalid route choices", "invalid_profile_data");
    }
  }
  if (protectedEntries.length !== 1 || serviceSource.size !== knownServices.size) {
    throw new ProfileSpecError("Service group metadata does not cover the output format", "invalid_profile_data");
  }
  const protection = data.accountProtection;
  const protectedEntry = protectedEntries[0];
  if (
    protectedEntry.id !== protection?.serviceId
    || protectedEntry.name !== protection?.protectedGroup
    || protectedEntry.serviceIds.length !== 1
    || protectedEntry.serviceIds[0] !== protection?.serviceId
  ) {
    throw new ProfileSpecError("Protected service group metadata does not match account protection", "invalid_profile_data");
  }
  return { catalog, services, serviceSource, protectedEntry, sourceNames };
}

export function serviceRouteGroupName(route, data = runtimeData) {
  const registeredLabel = data.serviceGroupRouteLabels?.[route];
  if (typeof registeredLabel === "string" && registeredLabel) return registeredLabel;
  return getCatalogIndex(data).regionsById.get(route)?.group;
}

function reservedServiceGroupNames(data, profile, sourceNames) {
  const reserved = new Set([...(data.reservedGroupNames ?? [])].filter((name) => !sourceNames.has(name)));
  const add = (name) => {
    if (typeof name === "string" && name && !sourceNames.has(name)) reserved.add(name);
  };
  const serviceIds = new Set((data.services ?? []).map((service) => service.id));
  for (const [key, name] of Object.entries(data.groups ?? {})) {
    if (!serviceIds.has(key)) add(name);
  }
  for (const region of data.regions ?? []) add(region.group);
  for (const group of profile?.["proxy-groups"] ?? []) add(group.name);
  return reserved;
}

function normalizeServiceGroups(input, data, outputFormat, baseProfile, profile) {
  const { catalog, services, serviceSource, protectedEntry, sourceNames } = serviceGroupCatalog(data, outputFormat, baseProfile, profile);
  const limits = serviceGroupLimits(data);
  const reservedNames = reservedServiceGroupNames(data, profile, sourceNames);
  const protectedServiceId = data.accountProtection.serviceId;
  const serviceGroupIds = new Set();
  const groupNames = new Set();
  const assignedServices = new Set();
  const knownRegions = new Set((data.regions ?? []).map((region) => region.id));
  const globalDisabledRegions = new Set(input.disabledNodeRegions ?? []);
  const globalOnlyRegions = new Set(input.onlyNodeRegions ?? []);
  const routeUniverses = catalog.map((entry) => entry.allowedRoutes);
  const emptyGroupRoutes = [...new Set(routeUniverses.flat())];

  if (!Array.isArray(input.serviceGroups)) {
    throw new ProfileSpecError("serviceGroups must be an array", "invalid_service_groups");
  }
  if (input.serviceGroups.length > limits.maxGroups) {
    throw new ProfileSpecError(`serviceGroups exceeds the limit of ${limits.maxGroups}`, "too_many_service_groups");
  }
  const normalized = input.serviceGroups.map((raw, index) => {
    const at = `serviceGroups[${index}]`;
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
      throw new ProfileSpecError(`${at} must be an object`, "invalid_service_group");
    }
    for (const key of Object.keys(raw)) {
      if (!["id", "name", "serviceIds", "routes"].includes(key)) {
        throw new ProfileSpecError(`Unknown ${at} field: ${key}`, "unknown_service_group_field");
      }
    }
    const { id, name, serviceIds, routes } = raw;
    if (typeof id !== "string" || id !== id.trim() || id.length > limits.maxIdLength || !/^[a-z0-9][a-z0-9-]*$/.test(id)) {
      throw new ProfileSpecError(`${at}.id must be a lowercase slug`, "invalid_service_group_id");
    }
    if (serviceGroupIds.has(id)) {
      throw new ProfileSpecError(`Duplicate service group ID: ${id}`, "duplicate_service_group_id");
    }
    serviceGroupIds.add(id);
    if (
      typeof name !== "string" || !name.trim() || name !== name.trim() || name.length > limits.maxNameLength
      || !isWellFormedUnicode(name) || SERVICE_GROUP_NAME_UNSAFE_RE.test(name)
    ) {
      throw new ProfileSpecError(`${at}.name contains an unsafe or invalid group name`, "invalid_service_group_name");
    }
    if (reservedNames.has(name)) {
      throw new ProfileSpecError(`Service group name is reserved: ${name}`, "reserved_service_group_name");
    }
    if (groupNames.has(name)) {
      throw new ProfileSpecError(`Duplicate service group name: ${name}`, "duplicate_service_group_name");
    }
    groupNames.add(name);
    if (!Array.isArray(serviceIds)) {
      throw new ProfileSpecError(`${at}.serviceIds must be an array`, "invalid_service_group_members");
    }
    const members = new Set();
    for (const serviceId of serviceIds) {
      if (typeof serviceId !== "string" || !serviceSource.has(serviceId)) {
        throw new ProfileSpecError(`Unknown service group member: ${serviceId}`, "unknown_service");
      }
      if (members.has(serviceId) || assignedServices.has(serviceId)) {
        throw new ProfileSpecError(`Service is assigned more than once: ${serviceId}`, "duplicate_service_group_member");
      }
      members.add(serviceId);
      assignedServices.add(serviceId);
    }
    if (!Array.isArray(routes)) {
      throw new ProfileSpecError(`${at}.routes must be an array`, "invalid_service_group_routes");
    }
    if (routes.length > limits.maxRoutesPerGroup) {
      throw new ProfileSpecError(`${at}.routes exceeds the route limit`, "too_many_service_group_routes");
    }
    const routeSet = new Set();
    for (const route of routes) {
      if (typeof route !== "string" || !SERVICE_GROUP_ROUTE_RE.test(route)) {
        throw new ProfileSpecError(`${at}.routes contains an invalid route token`, "invalid_service_group_route");
      }
      if (routeSet.has(route)) {
        throw new ProfileSpecError(`Duplicate route in ${at}: ${route}`, "duplicate_service_group_route");
      }
      routeSet.add(route);
    }

    const protectedMembers = [...members].filter((serviceId) => serviceId === protectedServiceId);
    const protectedGroup = protectedMembers.length > 0;
    if (protectedGroup) {
      if (
        id !== protectedEntry.id || name !== protectedEntry.name
        || serviceIds.length !== 1 || serviceIds[0] !== protectedServiceId
      ) {
        throw new ProfileSpecError("The protected account service group cannot be renamed, moved, or merged", "protected_service_group");
      }
    } else if (id === protectedEntry.id || name === protectedEntry.name) {
      throw new ProfileSpecError("The protected account service group is reserved", "protected_service_group");
    }

    let allowedRoutes = emptyGroupRoutes;
    if (members.size) {
      const entries = [...members].map((serviceId) => serviceSource.get(serviceId));
      allowedRoutes = entries[0].allowedRoutes.filter((route) => entries.every((entry) => entry.allowedRoutes.includes(route)));
    }
    if (routes.some((route) => !allowedRoutes.includes(route))) {
      const invalid = routes.find((route) => !allowedRoutes.includes(route));
      throw new ProfileSpecError(`Route is not allowed for ${name}: ${invalid}`, "unsupported_service_group_route");
    }
    if (routes.includes("default") && members.size) {
      const defaultTargets = new Set([...members].map((serviceId) => serviceSource.get(serviceId).defaultRouteGroup));
      const [defaultTarget] = defaultTargets;
      if (defaultTargets.size !== 1 || typeof defaultTarget !== "string" || !defaultTarget) {
        throw new ProfileSpecError(
          `Services in ${name} do not share the same default route group`,
          "incompatible_service_group_route",
        );
      }
    }
    for (const route of routes) {
      if (route === "direct" && input.allowDirect === false) {
        throw new ProfileSpecError(`Direct routing is disabled: ${name}`, "conflicting_service_group_route");
      }
      if (route === "other" && globalOnlyRegions.size) {
        throw new ProfileSpecError(`Other-region routing conflicts with onlyNodeRegions: ${name}`, "conflicting_service_group_route");
      }
      if (knownRegions.has(route)) {
        if (globalDisabledRegions.has(route)) {
          throw new ProfileSpecError(`Service route uses a globally disabled region: ${route}`, "conflicting_service_group_route");
        }
        if (globalOnlyRegions.size && !globalOnlyRegions.has(route)) {
          throw new ProfileSpecError(`Service route is outside onlyNodeRegions: ${route}`, "conflicting_service_group_route");
        }
      }
    }
    return { id, name, serviceIds: [...serviceIds], routes: [...routes] };
  });

  if (!normalized.some((group) => group.id === protectedEntry.id)) {
    throw new ProfileSpecError("The protected account service group cannot be deleted", "protected_service_group");
  }
  const groupForService = new Map();
  for (const group of normalized) {
    for (const serviceId of group.serviceIds) groupForService.set(serviceId, group.id);
  }
  const refOwners = new Map();
  for (const service of services) {
    for (const ref of service.ruleRefs ?? []) {
      const kind = outputFormat === "ini" ? ref.iniKind : ref.yamlKind;
      const value = outputFormat === "ini" ? ref.iniValue : ref.yamlValue;
      if (typeof kind !== "string" || typeof value !== "string" || !value) continue;
      const key = JSON.stringify([kind, value]);
      const owners = refOwners.get(key) ?? new Set();
      owners.add(service.id);
      refOwners.set(key, owners);
    }
  }
  for (const owners of refOwners.values()) {
    const assignments = new Set([...owners].map((serviceId) => groupForService.get(serviceId) ?? null));
    if (assignments.size > 1) {
      throw new ProfileSpecError(
        "Services sharing an exact routing rule must remain in one service group or all be unassigned",
        "incompatible_service_rule_owners",
      );
    }
  }
  return normalized;
}

function serviceIniRuleOwners(data) {
  const owners = new Map();
  for (const service of data.services ?? []) {
    if (!Array.isArray(service.outputFormats) || !service.outputFormats.includes("ini")) continue;
    for (const ruleRef of service.ruleRefs ?? []) {
      const reference = iniRuleReference(ruleRef);
      if (!reference) continue;
      const serviceOwners = owners.get(reference) ?? new Set();
      serviceOwners.add(service.id);
      owners.set(reference, serviceOwners);
    }
  }
  return owners;
}

function validateServiceRuleOwnership(disabledServices, data) {
  const disabled = new Set(disabledServices);
  for (const owners of getCatalogIndex(data).iniRuleOwners.values()) {
    const disabledOwners = [...owners].filter((serviceId) => disabled.has(serviceId));
    const enabledOwners = [...owners].filter((serviceId) => !disabled.has(serviceId));
    if (disabledOwners.length && enabledOwners.length) {
      const serviceId = disabledOwners.sort()[0];
      throw new ProfileSpecError(
        `Cannot disable service ${serviceId}: its routing rule is shared with enabled services`,
        "shared_service_rule",
      );
    }
  }
}

function templateFor(data, outputFormat, baseProfile) {
  const template = getCatalogIndex(data).templateFor(outputFormat, baseProfile);
  if (template) return template;
  if (outputFormat === "ini" && !data.templates && data.baseProfiles?.some((item) => item.id === baseProfile)) {
    return { id: baseProfile, outputFormat: "ini", supportsProfileOptions: true };
  }
  return null;
}

const ALLOWED_OUTPUT_FORMATS = new Set(["ini", "yaml"]);
const ALLOWED_SPEC_FIELDS = new Set([
  "schemaVersion",
  "baseProfile",
  "disabledNodeRegions",
  "onlyNodeRegions",
  "preferredNodeRegions",
  "disabledServices",
  "preferredServices",
  "allowDirect",
  "failClosed",
  "language",
  "serviceGroups",
  "adblock",
  "customRuleProviders",
]);

export function normalizeProfileSpec(input, data = runtimeData, outputFormat = "ini") {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    throw new ProfileSpecError("Profile spec must be an object");
  }

  for (const key of Object.keys(input)) {
    if (!ALLOWED_SPEC_FIELDS.has(key)) {
      throw new ProfileSpecError(`Unknown profile field: ${key}`, "unknown_profile_field");
    }
  }

  if (input.schemaVersion !== undefined && input.schemaVersion !== 1) {
    throw new ProfileSpecError("Unsupported profile schemaVersion");
  }

  const baseProfile = input.baseProfile ?? "ai-balanced";
  if (!ALLOWED_OUTPUT_FORMATS.has(outputFormat)) {
    throw new ProfileSpecError(`Unsupported output format: ${outputFormat}`, "unknown_output_format");
  }
  const template = templateFor(data, outputFormat, baseProfile);
  if (!template) {
    throw new ProfileSpecError(`Unsupported base profile: ${baseProfile}`, "unknown_base_profile");
  }

  const spec = {
    schemaVersion: 1,
    baseProfile,
    disabledNodeRegions: canonicalizeMany(input.disabledNodeRegions ?? [], data),
    onlyNodeRegions: canonicalizeMany(input.onlyNodeRegions ?? [], data),
    preferredNodeRegions: canonicalizeMany(input.preferredNodeRegions ?? [], data),
  };
  const disabledServices = canonicalizeServices(input.disabledServices ?? [], data, "disabledServices", outputFormat);
  const preferredServices = canonicalizeServices(input.preferredServices ?? [], data, "preferredServices", outputFormat);
  const customRuleProviders = input.customRuleProviders === undefined
    ? undefined
    : normalizeCustomRuleProviders(input.customRuleProviders);
  const conflictingServices = disabledServices.filter((service) => preferredServices.includes(service));
  if (conflictingServices.length) {
    throw new ProfileSpecError(
      `A disabled service cannot also be preferred: ${conflictingServices.join(", ")}`,
      "conflicting_service_options",
    );
  }
  if (outputFormat === "ini") validateServiceRuleOwnership(disabledServices, data);
  if (input.allowDirect !== undefined && typeof input.allowDirect !== "boolean") {
    throw new ProfileSpecError("allowDirect must be a boolean", "invalid_boolean_option");
  }
  if (input.failClosed !== undefined && typeof input.failClosed !== "boolean") {
    throw new ProfileSpecError("failClosed must be a boolean", "invalid_boolean_option");
  }
  if (input.adblock !== undefined && typeof input.adblock !== "boolean") {
    throw new ProfileSpecError("adblock must be a boolean", "invalid_boolean_option");
  }
  if (input.allowDirect === false && customRuleProviders?.some((provider) => provider.target === "direct")) {
    throw new ProfileSpecError(
      "Custom direct rules conflict with allowDirect=false",
      "conflicting_custom_rule_target",
    );
  }
  if (input.language !== undefined && !Object.hasOwn(data.render?.localized ?? {}, input.language)) {
    throw new ProfileSpecError("language must be en, zh-Hant, or zh-Hans", "invalid_language");
  }

  const hasServiceGroups = Object.hasOwn(input, "serviceGroups");
  const hasUnsupportedOptions = spec.disabledNodeRegions.length
    || spec.onlyNodeRegions.length
    || spec.preferredNodeRegions.length
    || disabledServices.length
    || preferredServices.length
    || input.allowDirect !== undefined
    || input.failClosed !== undefined
    || hasServiceGroups
    || (outputFormat === "ini" && (input.adblock === true || Boolean(customRuleProviders?.length)));
  if (!template.supportsProfileOptions && hasUnsupportedOptions) {
    throw new ProfileSpecError(
      `Profile options are not supported by the ${baseProfile} ${outputFormat.toUpperCase()} template`,
      "unsupported_profile_options",
    );
  }
  const serviceGroups = hasServiceGroups
    ? normalizeServiceGroups(
      {
        ...input,
        disabledNodeRegions: spec.disabledNodeRegions,
        onlyNodeRegions: spec.onlyNodeRegions,
      },
      data,
      outputFormat,
      baseProfile,
      data.outputProfiles?.[outputFormat]?.[baseProfile],
    )
    : undefined;
  if (Object.hasOwn(input, "disabledServices")) spec.disabledServices = disabledServices;
  if (Object.hasOwn(input, "preferredServices")) spec.preferredServices = preferredServices;
  if (Object.hasOwn(input, "allowDirect")) spec.allowDirect = input.allowDirect;
  if (Object.hasOwn(input, "failClosed")) spec.failClosed = input.failClosed;
  if (Object.hasOwn(input, "language")) spec.language = input.language;
  if (hasServiceGroups) spec.serviceGroups = serviceGroups;
  if (input.adblock !== undefined) spec.adblock = input.adblock;
  if (customRuleProviders !== undefined) spec.customRuleProviders = customRuleProviders;
  return spec;
}

export function resolveNormalizedProfileSpec(spec, data = runtimeData, _outputFormat = "ini") {
  const routable = [...(data.routableRegionOrder ?? [])];
  const routableSet = getCatalogIndex(data).routableSet;

  const invalidOnly = spec.onlyNodeRegions.filter((region) => !routableSet.has(region));
  if (invalidOnly.length) {
    throw new ProfileSpecError(
      `onlyNodeRegions can contain routable regions only: ${invalidOnly.join(", ")}`,
      "non_routable_only_region",
    );
  }

  const disabledSet = new Set(spec.disabledNodeRegions);
  const onlySet = new Set(spec.onlyNodeRegions);
  const conflict = spec.onlyNodeRegions.filter((region) => disabledSet.has(region));
  if (conflict.length) {
    throw new ProfileSpecError(
      `Region cannot be both disabled and required: ${conflict.join(", ")}`,
      "conflicting_region_constraints",
    );
  }

  const active = spec.onlyNodeRegions.length
    ? routable.filter((region) => onlySet.has(region))
    : routable.filter((region) => !disabledSet.has(region));

  if (!active.length) {
    throw new ProfileSpecError("Profile must keep at least one routable region", "no_active_region");
  }

  const activeSet = new Set(active);
  const invalidPreferred = spec.preferredNodeRegions.filter((region) => !activeSet.has(region));
  if (invalidPreferred.length) {
    throw new ProfileSpecError(
      `Preferred regions must remain active: ${invalidPreferred.join(", ")}`,
      "inactive_preferred_region",
    );
  }

  const preferred = spec.preferredNodeRegions;
  const orderedActive = [
    ...preferred,
    ...active.filter((region) => !preferred.includes(region)),
  ];

  const disabledServices = spec.disabledServices ?? [];
  const preferredServices = spec.preferredServices ?? [];
  const invalidPreferredServices = preferredServices.filter((service) => disabledServices.includes(service));
  if (invalidPreferredServices.length) {
    throw new ProfileSpecError(
      `Preferred services must remain enabled: ${invalidPreferredServices.join(", ")}`,
      "inactive_preferred_service",
    );
  }

  return {
    spec,
    disabledRegionIds: spec.disabledNodeRegions,
    activeRegionIds: orderedActive,
    preferredRegionIds: preferred,
    disabledServiceIds: disabledServices,
    preferredServiceIds: preferredServices,
    allowDirect: spec.allowDirect,
    failClosed: spec.failClosed,
    adblock: spec.adblock === true,
    customRuleProviders: spec.customRuleProviders ?? [],
    language: spec.language,
    includeOtherRegion: spec.onlyNodeRegions.length === 0,
  };
}

export function resolveProfileSpec(input, data = runtimeData, outputFormat = "ini") {
  return resolveNormalizedProfileSpec(normalizeProfileSpec(input, data, outputFormat), data, outputFormat);
}

function reorderCandidates(candidates, groupToRegion, activeOrder, removedGroups) {
  const filtered = candidates.filter(
    (candidate) => !(candidate.kind === "group-ref" && removedGroups.has(candidate.value)),
  );
  const rank = new Map(activeOrder.map((region, index) => [region, index]));
  const regionCandidates = filtered
    .filter((candidate) => candidate.kind === "group-ref" && groupToRegion[candidate.value])
    .sort((a, b) => {
      const ar = rank.get(groupToRegion[a.value]) ?? 10000;
      const br = rank.get(groupToRegion[b.value]) ?? 10000;
      return ar - br;
    });
  let index = 0;
  return filtered.map((candidate) => {
    if (candidate.kind === "group-ref" && groupToRegion[candidate.value]) {
      return regionCandidates[index++];
    }
    return candidate;
  });
}

function serviceRuleReference(rule) {
  const value = rule.url ?? rule.value;
  if (typeof rule.kind !== "string" || typeof value !== "string" || !value) return null;
  return JSON.stringify([rule.kind, value]);
}

function customRuleTarget(target, data) {
  const key = target === "reject" ? "reject" : target === "direct" ? "direct" : "manual";
  const group = data.groups?.[key];
  if (typeof group !== "string" || !group) {
    throw new ProfileSpecError(`Custom rule target metadata is unavailable: ${target}`, "invalid_profile_data");
  }
  return group;
}

function customIniRules(resolved, data) {
  const rules = [];
  const hasProviderRules = resolved.adblock || resolved.customRuleProviders.length > 0;
  const interval = data.ruleProviderIntervals?.ini;
  if (hasProviderRules && (!Number.isInteger(interval) || interval < 1)) {
    throw new ProfileSpecError("Canonical INI rule provider interval is unavailable", "invalid_profile_data");
  }
  if (resolved.adblock) {
    const provider = data.adblockRuleProvider;
    if (
      !provider || provider.behavior !== "domain" || typeof provider.url !== "string" || !provider.url
    ) {
      throw new ProfileSpecError("Canonical adblock provider metadata is unavailable", "invalid_profile_data");
    }
    rules.push({
      kind: "remote-domain",
      target: customRuleTarget("reject", data),
      url: provider.url,
      interval,
    });
  }
  for (const provider of resolved.customRuleProviders) {
    rules.push({
      kind: provider.behavior === "domain" ? "remote-domain" : "remote-classical",
      target: customRuleTarget(provider.target, data),
      url: provider.url,
      interval,
    });
  }
  return rules;
}

function planRuleLocations(plan) {
  const locations = [];
  for (const section of plan.sections) {
    if (section.type === "rules") {
      section.rules.forEach((rule, index) => locations.push({ section, rules: section.rules, index, rule }));
    } else if (section.type === "clusters") {
      for (const cluster of section.clusters) {
        cluster.rules.forEach((rule, index) => locations.push({ section, rules: cluster.rules, index, rule }));
      }
    }
  }
  return locations;
}

export function protectedRuleTargets(data) {
  return getCatalogIndex(data).protectedTargets;
}

function insertIniCustomRules(plan, rules, data) {
  if (!rules.length) return;
  const locations = planRuleLocations(plan);
  const finals = locations.filter(({ rule }) => rule.kind === "final");
  if (finals.length !== 1 || finals[0] !== locations.at(-1)) {
    throw new ProfileSpecError("INI profile must contain one terminal FINAL rule", "invalid_profile_data");
  }
  const tail = plan.sections.find((section) => section.type === "clusters" && section.role === "routing-tail-clusters");
  if (!tail) {
    throw new ProfileSpecError("INI profile has no routing-tail insertion point", "invalid_profile_data");
  }
  const insertion = locations.find(({ section, rule }) => section === tail && (rule.kind === "geoip" || rule.kind === "final"));
  if (!insertion) {
    throw new ProfileSpecError("INI profile has no routing-tail fallback rule", "invalid_profile_data");
  }
  const insertionLocationIndex = locations.indexOf(insertion);
  const protectedTargets = protectedRuleTargets(data);
  if (locations.slice(insertionLocationIndex).some(({ rule }) => protectedTargets.has(rule.target))) {
    throw new ProfileSpecError("Protected account rules occur after the custom-rule insertion point", "invalid_profile_data");
  }
  insertion.rules.splice(insertion.index, 0, ...rules);
}

function serviceGroupCandidates(layout, data, failClosed, sourceByService, protectedGroup = false) {
  const reject = data.accountProtection?.rejectGroup ?? data.groups.reject;
  const routed = layout.routes.length
    ? layout.routes.map((route) => {
      if (route === "default" && layout.serviceIds.length) {
        return sourceByService.get(layout.serviceIds[0])?.defaultRouteGroup;
      }
      return serviceRouteGroupName(route, data);
    })
    : [reject];
  if (routed.some((name) => typeof name !== "string" || !name)) {
    throw new ProfileSpecError("Service group route metadata has no renderer target", "invalid_profile_data");
  }
  const unique = [...new Set(routed)];
  const ordered = protectedGroup || failClosed === true
    ? [reject, ...unique.filter((name) => name !== reject)]
    : unique;
  return ordered.map((value) => ({ kind: "group-ref", value }));
}

function addScopedIniRegionGroups(plan, regionIds, data, blockedTerms) {
  const knownGroupNames = new Set();
  for (const section of plan.sections) {
    if (section.type === "groups") for (const group of section.groups) knownGroupNames.add(group.name);
    if (section.type === "selectors") for (const selector of section.selectors) knownGroupNames.add(selector.group.name);
  }
  const regionalSection = plan.sections.find((section) => section.role === "automatic-region-groups" && section.type === "groups");
  const { regionsById, regionIndexById } = getCatalogIndex(data);
  const orderedRegionIds = [...new Set(regionIds)].sort((left, right) => (
    (regionIndexById.get(left) ?? -1) - (regionIndexById.get(right) ?? -1)
  ));
  const additions = [];
  for (const regionId of orderedRegionIds) {
    const region = regionsById.get(regionId);
    if (!region || typeof region.group !== "string" || typeof region.filterPattern !== "string") {
      throw new ProfileSpecError(`Service-scoped region metadata is unavailable: ${regionId}`, "invalid_profile_data");
    }
    if (knownGroupNames.has(region.group)) continue;
    if (!regionalSection) {
      throw new ProfileSpecError("Regional group section is unavailable", "invalid_profile_data");
    }
    additions.push({
      name: region.group,
      kind: "select",
      candidates: [{ kind: "group-ref", value: data.groups.reject }],
      filterPattern: negativeFilter(region.filterPattern, blockedTerms),
    });
    knownGroupNames.add(region.group);
  }
  if (additions.length) {
    const otherIndex = regionalSection.groups.findIndex((group) => group.name === data.otherRegionGroup);
    regionalSection.groups.splice(otherIndex < 0 ? regionalSection.groups.length : otherIndex, 0, ...additions);
  }
}

function applyIniServiceGroups(plan, resolved, data, blockedTerms) {
  if (!Object.hasOwn(resolved.spec, "serviceGroups")) return null;
  const { services, protectedEntry, sourceNames, serviceSource } = serviceGroupCatalog(data, "ini", resolved.spec.baseProfile);
  const layouts = resolved.spec.serviceGroups;
  const groupForService = new Map();
  const layoutById = new Map(layouts.map((group) => [group.id, group]));
  const membersByName = new Map();
  for (const group of layouts) {
    membersByName.set(group.name, new Set(group.serviceIds));
    for (const serviceId of group.serviceIds) {
      groupForService.set(serviceId, group.name);
    }
  }
  const reject = data.accountProtection?.rejectGroup ?? data.groups.reject;
  const targetByRef = new Map();
  const unassignedRefs = new Set();
  for (const service of services) {
    const target = groupForService.get(service.id) ?? reject;
    for (const ref of service.ruleRefs ?? []) {
      if (typeof ref.iniKind !== "string" || typeof ref.iniValue !== "string" || !ref.iniValue) continue;
      const key = JSON.stringify([ref.iniKind, ref.iniValue]);
      const existing = targetByRef.get(key);
      if (existing !== undefined && existing !== target) {
        throw new ProfileSpecError("Services sharing an exact routing rule have incompatible groups", "incompatible_service_rule_owners");
      }
      targetByRef.set(key, target);
      if (!groupForService.has(service.id)) unassignedRefs.add(key);
    }
  }

  if (unassignedRefs.size) {
    const denies = new Map();
    for (const section of plan.sections) {
      if (section.type === "rules") {
        const retained = [];
        for (const rule of section.rules) {
          const reference = serviceRuleReference(rule);
          if (reference && unassignedRefs.has(reference)) denies.set(reference, { ...rule, target: reject });
          else retained.push(rule);
        }
        section.rules = retained;
      } else if (section.type === "clusters") {
        for (const cluster of section.clusters) {
          const retained = [];
          for (const rule of cluster.rules) {
            const reference = serviceRuleReference(rule);
            if (reference && unassignedRefs.has(reference)) denies.set(reference, { ...rule, target: reject });
            else retained.push(rule);
          }
          cluster.rules = retained;
        }
      }
    }
    if (denies.size) {
      const before = plan.sections.find((section) => section.type === "rules" && section.role === "legacy-before");
      if (!before) throw new ProfileSpecError("Service deny rules have no safe insertion point", "invalid_profile_data");
      before.rules.unshift(...denies.values());
    }
  }

  const { regionsById } = getCatalogIndex(data);
  const neededRegions = layouts.flatMap((group) => group.routes.filter((route) => regionsById.has(route)));
  addScopedIniRegionGroups(plan, [...new Set(neededRegions)], data, blockedTerms);

  for (const section of plan.sections) {
    if (section.type === "rules") {
      section.rules = section.rules.map((rule) => {
        const ref = serviceRuleReference(rule);
        if (!ref || !targetByRef.has(ref)) return rule;
        return { ...rule, target: targetByRef.get(ref) };
      });
    } else if (section.type === "clusters") {
      for (const cluster of section.clusters) {
        cluster.rules = cluster.rules.map((rule) => {
          const ref = serviceRuleReference(rule);
          if (!ref || !targetByRef.has(ref)) return rule;
          return { ...rule, target: targetByRef.get(ref) };
        });
      }
    } else if (section.type === "selectors" && section.role === "service-selectors") {
      section.selectors = layouts
        .filter((layout) => !layout.serviceIds.includes(protectedEntry.id))
        .map((layout) => ({
          comments: [],
          group: {
            type: "select-group",
            name: layout.name,
            candidates: serviceGroupCandidates(layout, data, resolved.failClosed, serviceSource),
          },
        }));
    } else if (section.type === "groups") {
      if (section.role !== "account-group") {
        section.groups = section.groups.filter((group) => !sourceNames.has(group.name));
      }
      for (const group of section.groups) {
        if (group.name === protectedEntry.name) {
          const protectedLayout = layoutById.get(protectedEntry.id);
          if (!protectedLayout) {
            throw new ProfileSpecError("The protected account service group cannot be deleted", "protected_service_group");
          }
          group.candidates = serviceGroupCandidates(protectedLayout, data, true, serviceSource, true);
        }
      }
    }
  }
  return {
    groupForService,
    membersByName,
    customNames: new Set(layouts.filter((group) => !group.serviceIds.includes(protectedEntry.id)).map((group) => group.name)),
    unassignedRefs,
    targetByRef,
    sourceNames,
    protectedGroupName: protectedEntry.name,
  };
}

export function solvePlanFromResolved(resolved, data = runtimeData) {
  if (resolved.spec.baseProfile !== "ai-balanced") {
    throw new ProfileSpecError(
      `The INI policy solver only renders the ai-balanced profile: ${resolved.spec.baseProfile}`,
      "static_template_not_supported_by_solver",
    );
  }
  const catalogIndex = getCatalogIndex(data);
  const plan = structuredClone(data.plan);
  const activeSet = new Set(resolved.activeRegionIds);

  const removedGroups = new Set();
  for (const [group, region] of Object.entries(data.regionGroups)) {
    if (!activeSet.has(region)) removedGroups.add(group);
  }
  if (!resolved.includeOtherRegion) removedGroups.add(data.otherRegionGroup);
  for (const [group, region] of Object.entries(data.stableRegionGroups)) {
    if (!activeSet.has(region)) removedGroups.add(group);
  }

  const effectiveDisabled = new Set(resolved.disabledRegionIds);
  for (const region of data.routableRegionOrder) {
    if (!activeSet.has(region)) effectiveDisabled.add(region);
  }
  const regionById = catalogIndex.regionsById;
  const blockedTerms = [...effectiveDisabled]
    .sort()
    .map((region) => regionById.get(region)?.terms)
    .filter(Boolean);
  const allowedTerms = resolved.activeRegionIds
    .map((region) => regionById.get(region)?.terms)
    .filter(Boolean);

  const customServiceLayout = applyIniServiceGroups(plan, resolved, data, blockedTerms);

  const orderingGroups = { ...data.regionGroups, ...data.stableRegionGroups };
  const { services: iniServices } = catalogIndex.servicesForFormat("ini");
  const serviceGroups = new Map(iniServices.map((service) => [
    service.id,
    customServiceLayout ? customServiceLayout.groupForService.get(service.id) : service.group,
  ]));
  const serviceGroupMembers = new Map();
  if (customServiceLayout) {
    for (const [groupName, members] of customServiceLayout.membersByName) {
      serviceGroupMembers.set(groupName, members);
    }
  } else {
    for (const service of iniServices) {
      if (typeof service.group !== "string" || !service.group) continue;
      const members = serviceGroupMembers.get(service.group) ?? new Set();
      members.add(service.id);
      serviceGroupMembers.set(service.group, members);
    }
  }
  const disabledServices = new Set(resolved.disabledServiceIds);
  const disabledServiceGroups = new Set(
    [...serviceGroupMembers]
      .filter(([, members]) => members.size > 0 && [...members].every((serviceId) => disabledServices.has(serviceId)))
      .map(([group]) => group),
  );
  const accountProtection = data.accountProtection ?? {};
  if (
    disabledServices.has(accountProtection.serviceId) &&
    typeof accountProtection.protectedGroup === "string" &&
    accountProtection.protectedGroup
  ) {
    disabledServiceGroups.add(accountProtection.protectedGroup);
  }
  const reject = accountProtection.rejectGroup ?? data.groups.reject;
  const disabledRuleRefs = new Set(
    [...catalogIndex.iniRuleOwners]
      .filter(([, owners]) => [...owners].some((serviceId) => disabledServices.has(serviceId)))
      .map(([reference]) => reference),
  );
  for (const reference of customServiceLayout?.unassignedRefs ?? []) disabledRuleRefs.add(reference);
  const directTargets = new Set(["DIRECT", data.groups.direct]);
  const rejectFirst = (candidates) => {
    if (resolved.failClosed !== true) return candidates;
    const rejectCandidate = { kind: "group-ref", value: reject };
    return [rejectCandidate, ...candidates.filter((candidate) => candidate.value !== reject)];
  };
  const rewriteRules = (rules) => rules.map((rule) => {
    const reference = serviceRuleReference(rule);
    if (customServiceLayout && reference && customServiceLayout.targetByRef.has(reference)) {
      const target = customServiceLayout.targetByRef.get(reference);
      if (customServiceLayout.unassignedRefs.has(reference) || disabledRuleRefs.has(reference)) {
        return { ...rule, target: reject };
      }
      if (target !== rule.target) return { ...rule, target };
    }
    if (disabledServiceGroups.has(rule.target)) return { ...rule, target: reject };
    if (resolved.allowDirect === false && directTargets.has(rule.target)) return { ...rule, target: reject };
    return rule;
  });

  const serviceRuleSection = plan.sections.find(
    (section) => section.type === "clusters" && section.role === "service-rule-clusters",
  );
  for (const section of plan.sections) {
    if (section.type === "rules") {
      section.rules = rewriteRules(section.rules);
      continue;
    }
    if (section.type === "clusters") {
      const needsDenyRules = resolved.disabledServiceIds.length || customServiceLayout?.unassignedRefs.size;
      if (section !== serviceRuleSection || !needsDenyRules) {
        for (const cluster of section.clusters) cluster.rules = rewriteRules(cluster.rules);
      } else {
        const denyRules = [];
        const retainedClusters = [];
        for (const cluster of section.clusters) {
          const activeRules = [];
          for (const rule of cluster.rules) {
            if (disabledRuleRefs.has(serviceRuleReference(rule))) {
              denyRules.push({ ...rule, target: reject });
            } else {
              activeRules.push(rule);
            }
          }
          if (activeRules.length) {
            retainedClusters.push({
              ...cluster,
              rules: rewriteRules(activeRules),
            });
          }
        }
        const uniqueDenyRules = [...new Map(denyRules.map((rule) => [JSON.stringify(rule), rule])).values()];
        if (uniqueDenyRules.length) {
          retainedClusters.unshift({ source: "service", rules: uniqueDenyRules });
        }
        section.clusters = retainedClusters;
      }
      continue;
    }
    if (section.type === "selectors") {
      for (const selector of section.selectors) {
        if (disabledServiceGroups.has(selector.group.name)) {
          selector.group.candidates = [{ kind: "group-ref", value: reject }];
        } else {
          let candidates = customServiceLayout?.customNames.has(selector.group.name)
            ? selector.group.candidates
            : reorderCandidates(
              selector.group.candidates,
              orderingGroups,
              resolved.activeRegionIds,
              removedGroups,
            );
          if (resolved.allowDirect === false) {
            if (selector.group.name === data.groups.direct) {
              candidates = [{ kind: "group-ref", value: reject }];
            } else {
              candidates = candidates.map((candidate) => (
                candidate.kind === "group-ref" && directTargets.has(candidate.value)
                  ? { kind: "group-ref", value: reject }
                  : candidate
              ));
            }
          }
          selector.group.candidates = rejectFirst(candidates);
        }
      }
      const selectorNames = new Set(section.selectors.map((selector) => selector.group.name));
      const preferredGroups = customServiceLayout ? [] : resolved.preferredServiceIds
        .map((id) => serviceGroups.get(id))
        .filter((group) => group && selectorNames.has(group));
      if (preferredGroups.length) {
        const byName = new Map(section.selectors.map((selector) => [selector.group.name, selector]));
        const orderedNames = [...new Set(preferredGroups)];
        const orderedSet = new Set(orderedNames);
        for (const name of byName.keys()) {
          if (!orderedSet.has(name)) orderedNames.push(name);
        }
        section.selectors = orderedNames.map((name) => byName.get(name));
      }
      continue;
    }
    if (section.type !== "groups") continue;

    section.groups = section.groups
      .filter((group) => !removedGroups.has(group.name))
      .map((group) => {
        if (disabledServiceGroups.has(group.name)) {
          group.candidates = [{ kind: "group-ref", value: reject }];
        } else if (customServiceLayout && group.name === customServiceLayout.protectedGroupName) {
          // Preserve approved exit ordering; the protected selector already has REJECT first.
        } else {
          group.candidates = reorderCandidates(
          group.candidates ?? [],
          orderingGroups,
          resolved.activeRegionIds,
          removedGroups,
          );
        }
        if (resolved.allowDirect === false) {
          if (group.name === data.groups.direct) {
            group.candidates = [{ kind: "group-ref", value: reject }];
          } else {
            group.candidates = group.candidates.map((candidate) => (
              candidate.kind === "group-ref" && directTargets.has(candidate.value)
                ? { kind: "group-ref", value: reject }
                : candidate
            ));
          }
        }
        if (group.name === data.groups.fallback && resolved.failClosed !== undefined) {
          const target = resolved.failClosed ? reject : data.groups.auto;
          group.candidates = [{ kind: "group-ref", value: target }];
        }
        if (!group.candidates.length) group.candidates = [{ kind: "group-ref", value: reject }];
        group.candidates = rejectFirst(group.candidates);
        const hasNodeFilter = group.type === "proxy-group" && group.filterPattern != null;
        if (hasNodeFilter && !Object.hasOwn(data.regionGroups, group.name) && group.kind === "select") {
          group.filterPattern = resolved.includeOtherRegion
            ? negativeFilter(group.filterPattern, blockedTerms)
            : positiveFilter(group.filterPattern, allowedTerms);
        } else if (hasNodeFilter && group.name === data.otherRegionGroup) {
          group.filterPattern = negativeFilter(group.filterPattern, blockedTerms);
        }
        return group;
      });
  }

  const defined = new Set();
  for (const section of plan.sections) {
    if (section.type === "groups") {
      for (const group of section.groups) defined.add(group.name);
    } else if (section.type === "selectors") {
      for (const selector of section.selectors) defined.add(selector.group.name);
    }
  }
  for (const section of plan.sections) {
    if (section.type === "selectors" && section.selectors.length === 0) continue;
    const groups = section.type === "groups"
      ? section.groups
      : section.type === "selectors"
        ? section.selectors.map((selector) => selector.group)
        : [];
    for (const group of groups) {
      for (const candidate of group.candidates ?? []) {
        if (candidate.kind === "group-ref" && !defined.has(candidate.value)) {
          throw new ProfileSpecError(
            `Profile solver produced dangling group reference: ${candidate.value}`,
            "dangling_group_reference",
          );
        }
      }
    }
  }

  insertIniCustomRules(plan, customIniRules(resolved, data), data);

  return { resolved, plan };
}

export function solveSubconverterPlan(input, data = runtimeData) {
  return solvePlanFromResolved(resolveProfileSpec(input, data), data);
}

export function summarizeResolvedProfile(resolved, data = runtimeData) {
  const byId = getCatalogIndex(data).regionsById;
  return {
    baseProfile: resolved.spec.baseProfile,
    activeRegions: resolved.activeRegionIds.map((id) => ({ id, name: byId.get(id)?.name ?? id })),
    disabledRegions: resolved.disabledRegionIds.map((id) => ({ id, name: byId.get(id)?.name ?? id })),
    preferredRegions: resolved.preferredRegionIds.map((id) => ({ id, name: byId.get(id)?.name ?? id })),
    disabledServices: resolved.disabledServiceIds,
    preferredServices: resolved.preferredServiceIds,
    allowDirect: resolved.allowDirect,
    failClosed: resolved.failClosed,
    language: resolved.language,
    includeOtherRegion: resolved.includeOtherRegion,
  };
}

export { runtimeData };
