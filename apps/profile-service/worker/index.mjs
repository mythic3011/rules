import {
  ProfileSpecError,
  getCatalogIndex,
  normalizeProfileSpec,
  resolveNormalizedProfileSpec,
  solvePlanFromResolved,
  summarizeResolvedProfile,
  runtimeData,
} from "./solver.mjs";
import { renderIni, renderIniTemplate } from "./render.mjs";
import { getProfileOptions } from "./profile_options.mjs";
import {
  StoreUnavailableError,
  createProfile,
  getManagedProfile,
  getProfileByReadToken,
  rotateReadToken,
  updateManagedProfile,
} from "./store.mjs";

let converterModulePromise = null;

function loadConverter() {
  converterModulePromise ??= import("./converter.mjs");
  return converterModulePromise;
}

const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
  "x-frame-options": "DENY",
  "x-robots-tag": "noindex, nofollow, noarchive",
  "content-security-policy": "default-src 'none'; frame-ancestors 'none'; base-uri 'none'",
};
const SUBSCRIPTION_HEADERS = {
  "content-type": "text/plain; charset=utf-8",
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
  "x-frame-options": "DENY",
  "x-robots-tag": "noindex, nofollow, noarchive",
  "content-security-policy": "default-src 'none'; frame-ancestors 'none'; base-uri 'none'",
};
const TOKEN_RE = /^[A-Za-z0-9_-]{40,64}$/;
// RFC 9110 tokens and quoted strings allow parameters without accepting media-type prefixes.
const HTTP_TOKEN = String.raw`[!#$%&'*+.^_\x60|~0-9A-Za-z-]+`;
const HTTP_QUOTED_STRING = String.raw`"(?:[\t \x21\x23-\x5b\x5d-\x7e\x80-\xff]|\\[\t \x21-\x7e\x80-\xff])*"`;
const JSON_MEDIA_TYPE_RE = new RegExp(
  String.raw`^[ \t]*application/json(?:[ \t]*;[ \t]*${HTTP_TOKEN}[ \t]*=[ \t]*(?:${HTTP_TOKEN}|${HTTP_QUOTED_STRING}))*[ \t]*$`,
  "i",
);

function json(value, status = 200, headers = {}) {
  return new Response(JSON.stringify(value), {
    status,
    headers: { ...JSON_HEADERS, ...headers },
  });
}

function errorResponse(error) {
  if (error?.name === "ConverterError" && typeof error.code === "string" && typeof error.status === "number") {
    return json({ error: error.code, message: error.message }, error.status);
  }
  if (error instanceof ProfileSpecError) {
    return json({ error: error.code, message: error.message }, error.code === "body_too_large" ? 413 : 400);
  }
  if (error instanceof StoreUnavailableError) {
    return json({ error: "profile_store_unavailable", message: error.message }, 503);
  }
  console.error({ event: "profile_service_error" });
  return json({ error: "internal_error", message: "Unexpected profile service error" }, 500);
}

async function enforceWriteRateLimit(request, env, message = "Too many profile write requests") {
  if (!env?.PROFILE_WRITE_LIMITER) return null;
  const key = request.headers.get("cf-connecting-ip") || "local-development";
  const result = await env.PROFILE_WRITE_LIMITER.limit({ key });
  if (result.success) return null;
  return json(
    { error: "rate_limited", message },
    429,
    { "retry-after": "60" },
  );
}

async function readBodyText(request, maxBytes) {
  const declaredLength = request.headers.get("content-length");
  if (declaredLength !== null) {
    const bytes = Number(declaredLength);
    if (!/^\d+$/.test(declaredLength) || !Number.isSafeInteger(bytes) || bytes > maxBytes) {
      throw new ProfileSpecError("Request body is too large", "body_too_large");
    }
  }
  if (!request.body) return "";
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel();
        throw new ProfileSpecError("Request body is too large", "body_too_large");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new ProfileSpecError("Malformed JSON body", "invalid_json");
  }
}

const PROFILE_SPEC_MAX_JSON_BYTES = 32_768;

async function parseJson(request, maxBytes = PROFILE_SPEC_MAX_JSON_BYTES) {
  const contentType = request.headers.get("content-type") ?? "";
  if (!JSON_MEDIA_TYPE_RE.test(contentType)) {
    throw new ProfileSpecError("Content-Type must be application/json", "invalid_content_type");
  }
  const text = await readBodyText(request, maxBytes);
  let body;
  try {
    body = JSON.parse(text);
  } catch {
    throw new ProfileSpecError("Malformed JSON body", "invalid_json");
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    throw new ProfileSpecError("Request body must be an object", "invalid_request");
  }
  return body;
}

function bearer(request) {
  const value = request.headers.get("authorization") ?? "";
  const match = value.match(/^Bearer +([A-Za-z0-9_-]+)$/i);
  return match && TOKEN_RE.test(match[1]) ? match[1] : null;
}

const INI_PAYLOAD_CACHE = new Map();
const INI_PAYLOAD_CACHE_MAX = 64;

function lruGet(key) {
  if (!INI_PAYLOAD_CACHE.has(key)) return undefined;
  const hit = INI_PAYLOAD_CACHE.get(key);
  INI_PAYLOAD_CACHE.delete(key);
  INI_PAYLOAD_CACHE.set(key, hit);
  return hit;
}

function lruSet(key, value) {
  if (INI_PAYLOAD_CACHE.has(key)) {
    INI_PAYLOAD_CACHE.delete(key);
  } else if (INI_PAYLOAD_CACHE.size >= INI_PAYLOAD_CACHE_MAX) {
    INI_PAYLOAD_CACHE.delete(INI_PAYLOAD_CACHE.keys().next().value);
  }
  INI_PAYLOAD_CACHE.set(key, value);
}

function resolveIniPayload(input, { render = true } = {}) {
  const spec = normalizeProfileSpec(input);
  const specKey = JSON.stringify(spec);
  const fullKey = `1:${specKey}`;
  const fullHit = lruGet(fullKey);
  if (fullHit !== undefined) {
    return render ? fullHit : { spec: fullHit.spec, summary: fullHit.summary, ini: undefined };
  }
  const metaKey = `0:${specKey}`;
  if (!render) {
    const metaHit = lruGet(metaKey);
    if (metaHit !== undefined) return metaHit;
  }
  const template = getCatalogIndex(runtimeData).templateFor("ini", spec.baseProfile);
  let payload;
  if (template?.supportsProfileOptions === false) {
    const source = runtimeData.iniTemplates?.[spec.baseProfile];
    if (typeof source !== "string" || !source.trim()) {
      throw new ProfileSpecError("Registered INI template is unavailable", "profile_template_unavailable");
    }
    payload = {
      spec,
      summary: { baseProfile: spec.baseProfile, template: template.name, supportsProfileOptions: false },
      ini: render ? renderIniTemplate(source, spec.language, runtimeData) : undefined,
    };
  } else {
    const resolved = resolveNormalizedProfileSpec(spec, runtimeData, "ini");
    const summary = summarizeResolvedProfile(resolved);
    if (!render) {
      payload = { spec, summary, ini: undefined };
    } else {
      const { plan } = solvePlanFromResolved(resolved, runtimeData);
      payload = { spec, summary, ini: renderIni(plan, runtimeData, { language: spec.language, spec }) };
    }
  }
  lruSet(render ? fullKey : metaKey, payload);
  return payload;
}

let cachedCatalogJson = null;
let cachedCatalogEtag = null;

async function handleCatalog(request) {
  if (!cachedCatalogJson) {
    const iniOptions = getProfileOptions({ outputFormat: "ini" });
    const yamlOptions = getProfileOptions({ outputFormat: "yaml" });
    cachedCatalogJson = JSON.stringify({
      schemaVersion: runtimeData.schemaVersion,
      baseProfiles: runtimeData.baseProfiles,
      regions: iniOptions.regions,
      templates: [...iniOptions.templates, ...yamlOptions.templates],
      services: [...new Map([...iniOptions.services, ...yamlOptions.services].map((service) => [service.id, service])).values()],
      serviceGroups: [...iniOptions.serviceGroups, ...yamlOptions.serviceGroups],
      reservedGroupNames: iniOptions.reservedGroupNames,
      serviceGroupLimits: iniOptions.serviceGroupLimits,
      profileSpecLimits: { maxJsonBytes: PROFILE_SPEC_MAX_JSON_BYTES },
      customRuleProviderLimits: iniOptions.customRuleProviderLimits,
      serviceGroupRouteLabels: iniOptions.serviceGroupRouteLabels,
      optionDefaults: iniOptions.optionDefaults,
      languages: iniOptions.languages,
    });
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(cachedCatalogJson));
    const tag = Array.from(new Uint8Array(digest).subarray(0, 8), (b) => b.toString(16).padStart(2, "0")).join("");
    cachedCatalogEtag = `W/"catalog-${tag}"`;
  }
  if (request.headers.get("if-none-match") === cachedCatalogEtag) {
    return new Response(null, { status: 304, headers: { ...JSON_HEADERS, etag: cachedCatalogEtag } });
  }
  return new Response(cachedCatalogJson, {
    status: 200,
    headers: { ...JSON_HEADERS, etag: cachedCatalogEtag },
  });
}

async function handleResolve(request, env) {
  const limited = await enforceWriteRateLimit(request, env, "Too many resolve requests");
  if (limited) return limited;
  const body = await parseJson(request);
  return json(resolveIniPayload(body.spec ?? body));
}

async function handleConvert(request, env) {
  const limited = await enforceWriteRateLimit(request, env, "Too many conversion requests");
  if (limited) return limited;
  const body = await parseJson(request, 300_000);
  const { ConverterError, convertInput } = await loadConverter();
  for (const key of Object.keys(body)) {
    if (key !== "input" && key !== "format" && key !== "spec") {
      throw new ConverterError(`Unknown converter field: ${key}`, "unknown_converter_field");
    }
  }
  const result = await convertInput({
    input: body.input,
    format: body.format ?? "auto",
    spec: body.spec,
    env,
  });
  return json(result);
}

async function handleCreate(request, env) {
  const limited = await enforceWriteRateLimit(request, env);
  if (limited) return limited;
  const body = await parseJson(request);
  // Resolve and validate before persistence so every saved selection is usable.
  let specInput = body.spec;
  if (specInput === undefined) {
    const { expectedRevision: _ignored, ...rest } = body;
    specInput = rest;
  }
  const { spec } = resolveIniPayload(specInput, { render: false });
  const saved = await createProfile(env, spec);
  return json(saved, 201);
}

async function handleSubscription(request, env, token) {
  if (!TOKEN_RE.test(token)) {
    return new Response("Not found\n", { status: 404, headers: SUBSCRIPTION_HEADERS });
  }
  const row = await getProfileByReadToken(env, token);
  if (!row) {
    return new Response("Not found\n", { status: 404, headers: SUBSCRIPTION_HEADERS });
  }
  const etag = `W/"${row.id}-${row.revision}"`;
  const headers = {
    ...SUBSCRIPTION_HEADERS,
    "content-disposition": `inline; filename=ai-profile-${row.id}.ini`,
    "cache-control": "private, max-age=300",
    etag,
    "x-profile-revision": String(row.revision),
  };
  if (request.headers.get("if-none-match") === etag) {
    return new Response(null, { status: 304, headers });
  }
  const { ini } = resolveIniPayload(JSON.parse(row.spec_json));
  return new Response(ini, { headers });
}

async function handleManagedRead(request, env, id) {
  const token = bearer(request);
  if (!token) return json({ error: "unauthorized" }, 401);
  const row = await getManagedProfile(env, id, token);
  if (!row) return json({ error: "not_found" }, 404);
  const { spec, summary } = resolveIniPayload(JSON.parse(row.spec_json), { render: false });
  return json({
    id: row.id,
    revision: row.revision,
    spec,
    summary,
    updatedAt: row.updated_at,
  });
}

async function handleManagedUpdate(request, env, id) {
  const limited = await enforceWriteRateLimit(request, env);
  if (limited) return limited;
  const token = bearer(request);
  if (!token) return json({ error: "unauthorized" }, 401);
  const body = await parseJson(request);
  let expectedRevision;
  if (Object.hasOwn(body, "expectedRevision") && body.expectedRevision !== undefined) {
    if (!Number.isSafeInteger(body.expectedRevision) || body.expectedRevision < 1) {
      throw new ProfileSpecError("expectedRevision must be a positive integer", "invalid_expected_revision");
    }
    expectedRevision = body.expectedRevision;
  }
  let specInput = body.spec;
  if (specInput === undefined) {
    const { expectedRevision: _ignored, ...rest } = body;
    specInput = rest;
  }
  const { spec } = resolveIniPayload(specInput, { render: false });
  const row = await updateManagedProfile(env, id, token, spec, { expectedRevision });
  if (!row) {
    if (expectedRevision !== undefined) {
      const existing = await getManagedProfile(env, id, token);
      if (existing) {
        return json(
          {
            error: "revision_conflict",
            message: "Profile was modified concurrently",
            currentRevision: existing.revision,
          },
          409,
        );
      }
    }
    return json({ error: "not_found" }, 404);
  }
  return json({ id, revision: row.revision, spec });
}

async function handleRotate(request, env, id) {
  const limited = await enforceWriteRateLimit(request, env);
  if (limited) return limited;
  const token = bearer(request);
  if (!token) return json({ error: "unauthorized" }, 401);
  const result = await rotateReadToken(env, id, token);
  if (!result) return json({ error: "not_found" }, 404);
  return json(result);
}

export async function handleRequest(request, env) {
  const url = new URL(request.url);
  const path = url.pathname;

  if (request.method === "GET" && path === "/api/v1/catalog") {
    return handleCatalog(request);
  }
  if (request.method === "POST" && path === "/api/v1/resolve") {
    return handleResolve(request, env);
  }
  if (request.method === "POST" && path === "/api/v1/convert") {
    return handleConvert(request, env);
  }
  if (request.method === "POST" && path === "/api/v1/profiles") {
    return handleCreate(request, env);
  }

  const shortSubscription = path.match(/^\/p\/([A-Za-z0-9_-]{40,64})$/);
  if (request.method === "GET" && shortSubscription) {
    return new Response(null, {
      status: 302,
      headers: { ...SUBSCRIPTION_HEADERS, location: `/p/${shortSubscription[1]}.ini` },
    });
  }

  const subscription = path.match(/^\/p\/([A-Za-z0-9_-]{40,64})\.ini$/);
  if (request.method === "GET" && subscription) {
    return handleSubscription(request, env, subscription[1]);
  }

  const managed = path.match(/^\/api\/v1\/profiles\/([0-9a-f-]{36})$/i);
  if (managed) {
    if (request.method === "GET") return handleManagedRead(request, env, managed[1]);
    if (request.method === "PUT") return handleManagedUpdate(request, env, managed[1]);
  }

  const rotate = path.match(/^\/api\/v1\/profiles\/([0-9a-f-]{36})\/rotate-read-token$/i);
  if (request.method === "POST" && rotate) {
    return handleRotate(request, env, rotate[1]);
  }

  if (path.startsWith("/api/") || path.startsWith("/p/")) {
    return json({ error: "not_found" }, 404);
  }
  return env.ASSETS.fetch(request);
}

export default {
  async fetch(request, env) {
    try {
      return await handleRequest(request, env);
    } catch (error) {
      return errorResponse(error);
    }
  },
};
