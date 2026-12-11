import {
  SUPPORTED_TYPES,
  TUIC_CONGESTION_CONTROLLERS,
  TUIC_UDP_RELAY_MODES,
  VLESS_FLOWS,
  checkedPort,
  checkedServer,
  cleanText,
} from "./node-adapters.mjs";

const CONTROL_CHAR_RE = /[\u0000-\u001f\u007f-\u009f]/u;
const MAX_FIELD_STRING = 512;

export class ClashProxyValidationError extends Error {
  constructor(message, code = "invalid_clash_yaml") {
    super(message);
    this.name = "ClashProxyValidationError";
    this.code = code;
  }
}

function failSchema(message, code = "invalid_clash_yaml") {
  throw new ClashProxyValidationError(message, code);
}

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function requireSafeString(value, field, { maxLength = MAX_FIELD_STRING, allowSpaces = true, allowEmpty = false } = {}) {
  if (typeof value !== "string") failSchema(`Clash proxy ${field} must be a string`);
  if (!allowEmpty && !value) failSchema(`Clash proxy ${field} cannot be empty`);
  if (value.length > maxLength || CONTROL_CHAR_RE.test(value)) {
    failSchema(`Clash proxy ${field} is invalid or too long`);
  }
  if (!allowSpaces && /\s/u.test(value)) {
    failSchema(`Clash proxy ${field} cannot contain whitespace`);
  }
  return value;
}

function requireBoolean(value, field) {
  if (typeof value !== "boolean") failSchema(`Clash proxy ${field} must be a boolean`);
  return value;
}

function requireServerHost(value, field) {
  try {
    return checkedServer(value);
  } catch {
    failSchema(`Every Clash proxy entry needs a valid ${field}`);
  }
}

function sanitizeAlpn(value) {
  if (!Array.isArray(value) || value.length === 0 || value.length > 16) {
    failSchema("Clash proxy alpn must be a non-empty list");
  }
  return value.map((item) => requireSafeString(item, "alpn", { maxLength: 64, allowSpaces: false }));
}

function sanitizeWsOpts(value) {
  if (!isPlainObject(value)) failSchema("Clash proxy ws-opts must be an object");
  for (const key of Object.keys(value)) {
    if (key !== "path" && key !== "headers") {
      failSchema(`Unsupported ws-opts option: ${key}`, "unsupported_node_option");
    }
  }
  const out = Object.create(null);
  out.path = value.path === undefined
    ? "/"
    : requireSafeString(value.path, "ws-opts.path", { maxLength: 512, allowSpaces: false, allowEmpty: true }) || "/";
  if (value.headers !== undefined) {
    if (!isPlainObject(value.headers)) failSchema("Clash proxy ws-opts.headers must be an object");
    for (const key of Object.keys(value.headers)) {
      if (key !== "Host") {
        failSchema(`Unsupported ws-opts header: ${key}`, "unsupported_node_option");
      }
    }
    if (value.headers.Host !== undefined) {
      out.headers = { Host: requireServerHost(value.headers.Host, "ws-opts.headers.Host") };
    }
  }
  return out;
}

function sanitizeGrpcOpts(value) {
  if (!isPlainObject(value)) failSchema("Clash proxy grpc-opts must be an object");
  for (const key of Object.keys(value)) {
    if (key !== "grpc-service-name") {
      failSchema(`Unsupported grpc-opts option: ${key}`, "unsupported_node_option");
    }
  }
  const serviceName = value["grpc-service-name"] === undefined
    ? ""
    : requireSafeString(value["grpc-service-name"], "grpc-opts.grpc-service-name", { maxLength: 256, allowEmpty: true });
  return { "grpc-service-name": serviceName };
}

function sanitizeRealityOpts(value) {
  if (!isPlainObject(value)) failSchema("Clash proxy reality-opts must be an object");
  for (const key of Object.keys(value)) {
    if (key !== "public-key" && key !== "short-id") {
      failSchema(`Unsupported reality-opts option: ${key}`, "unsupported_node_option");
    }
  }
  return {
    "public-key": requireSafeString(value["public-key"], "reality-opts.public-key", { maxLength: 256, allowSpaces: false }),
    "short-id": value["short-id"] === undefined
      ? ""
      : requireSafeString(value["short-id"], "reality-opts.short-id", { maxLength: 64, allowSpaces: false, allowEmpty: true }),
  };
}

const COMMON_KEYS = new Set(["name", "type", "server", "port", "udp"]);

const TYPE_ALLOWED_KEYS = {
  http: new Set([...COMMON_KEYS, "username", "password", "tls", "skip-cert-verify"]),
  socks5: new Set([...COMMON_KEYS, "username", "password", "tls", "skip-cert-verify"]),
  ss: new Set([...COMMON_KEYS, "cipher", "password"]),
  vmess: new Set([
    ...COMMON_KEYS, "uuid", "alterId", "cipher", "network", "ws-opts", "grpc-opts",
    "tls", "servername", "alpn", "client-fingerprint", "skip-cert-verify",
  ]),
  trojan: new Set([
    ...COMMON_KEYS, "password", "sni", "alpn", "skip-cert-verify", "network", "ws-opts", "grpc-opts",
  ]),
  vless: new Set([
    ...COMMON_KEYS, "uuid", "network", "ws-opts", "grpc-opts", "flow", "tls",
    "reality-opts", "servername", "client-fingerprint", "alpn", "skip-cert-verify",
  ]),
  hysteria2: new Set([
    ...COMMON_KEYS, "password", "sni", "obfs", "obfs-password", "skip-cert-verify", "alpn",
  ]),
  tuic: new Set([
    ...COMMON_KEYS, "uuid", "password", "congestion-controller", "udp-relay-mode",
    "alpn", "sni", "skip-cert-verify", "reduce-rtt", "fast-open", "heartbeat-interval",
  ]),
};

function sanitizeTransport(node, out, { allowedNetworks, requireTlsForOptions }) {
  if (node.network !== undefined) {
    if (typeof node.network !== "string" || !allowedNetworks.has(node.network)) {
      failSchema("Clash proxy network type is unsupported", "unsupported_node_option");
    }
    if (node.network !== "tcp") out.network = node.network;
  }
  const activeNetwork = node.network ?? "tcp";
  if (node["ws-opts"] !== undefined) {
    if (activeNetwork !== "ws") failSchema("ws-opts requires network=ws", "unsupported_node_option");
    out["ws-opts"] = sanitizeWsOpts(node["ws-opts"]);
  }
  if (node["grpc-opts"] !== undefined) {
    if (activeNetwork !== "grpc") failSchema("grpc-opts requires network=grpc", "unsupported_node_option");
    out["grpc-opts"] = sanitizeGrpcOpts(node["grpc-opts"]);
  }
  const hasTls = node.tls !== undefined ? requireBoolean(node.tls, "tls") : false;
  if (node.tls !== undefined) out.tls = hasTls;
  if (node.servername !== undefined) {
    if (requireTlsForOptions && !hasTls) failSchema("TLS options require tls=true", "unsupported_node_option");
    out.servername = requireServerHost(node.servername, "servername");
  }
  if (node["client-fingerprint"] !== undefined) {
    if (requireTlsForOptions && !hasTls) failSchema("TLS options require tls=true", "unsupported_node_option");
    out["client-fingerprint"] = requireSafeString(node["client-fingerprint"], "client-fingerprint", {
      maxLength: 128,
      allowSpaces: false,
    });
  }
  if (node.alpn !== undefined) {
    if (requireTlsForOptions && !hasTls) failSchema("TLS options require tls=true", "unsupported_node_option");
    out.alpn = sanitizeAlpn(node.alpn);
  }
  if (node["skip-cert-verify"] !== undefined) {
    if (requireTlsForOptions && !hasTls) failSchema("TLS options require tls=true", "unsupported_node_option");
    out["skip-cert-verify"] = requireBoolean(node["skip-cert-verify"], "skip-cert-verify");
  }
}

export function sanitizeClashProxy(node) {
  if (!isPlainObject(node)) failSchema("Every Clash proxy entry must be an object");
  if (typeof node.type !== "string" || !SUPPORTED_TYPES.has(node.type)) {
    failSchema("Clash YAML contains an unsupported proxy type", "unsupported_node_type");
  }
  const allowedKeys = TYPE_ALLOWED_KEYS[node.type];
  for (const key of Object.keys(node)) {
    if (!allowedKeys.has(key)) {
      failSchema(`Unsupported proxy option in Clash YAML: ${key}`, "unsupported_node_option");
    }
  }

  let name;
  try {
    name = cleanText(typeof node.name === "string" ? node.name : "", "");
  } catch {
    failSchema("Every Clash proxy entry needs a valid name");
  }
  if (!name) failSchema("Every Clash proxy entry needs a valid name");

  const server = requireServerHost(typeof node.server === "string" ? node.server : "", "server");

  let port;
  if (typeof node.port !== "number" || !Number.isInteger(node.port)) {
    failSchema("Every Clash proxy entry needs a valid port");
  }
  try {
    port = checkedPort(node.port);
  } catch {
    failSchema("Every Clash proxy entry needs a valid port");
  }

  const out = Object.create(null);
  out.name = name;
  out.type = node.type;
  out.server = server;
  out.port = port;
  if (node.udp !== undefined) out.udp = requireBoolean(node.udp, "udp");

  switch (node.type) {
    case "http":
    case "socks5": {
      if (node.username !== undefined) {
        out.username = requireSafeString(node.username, "username", { allowEmpty: true });
      }
      if (node.password !== undefined) {
        out.password = requireSafeString(node.password, "password", { allowEmpty: true });
      }
      if (node.tls !== undefined) out.tls = requireBoolean(node.tls, "tls");
      if (node["skip-cert-verify"] !== undefined) {
        out["skip-cert-verify"] = requireBoolean(node["skip-cert-verify"], "skip-cert-verify");
      }
      return out;
    }
    case "ss": {
      out.cipher = requireSafeString(node.cipher, "cipher", { maxLength: 128, allowSpaces: false });
      out.password = requireSafeString(node.password, "password");
      return out;
    }
    case "vmess": {
      out.uuid = requireSafeString(node.uuid, "uuid", { maxLength: 128, allowSpaces: false });
      if (node.alterId !== undefined) {
        if (!Number.isInteger(node.alterId) || node.alterId < 0 || node.alterId > 65535) {
          failSchema("Clash proxy alterId is invalid");
        }
        out.alterId = node.alterId;
      }
      if (node.cipher !== undefined) {
        out.cipher = requireSafeString(node.cipher, "cipher", { maxLength: 128, allowSpaces: false });
      }
      sanitizeTransport(node, out, { allowedNetworks: new Set(["tcp", "ws", "grpc"]), requireTlsForOptions: true });
      return out;
    }
    case "trojan": {
      out.password = requireSafeString(node.password, "password");
      if (node.sni !== undefined) out.sni = requireServerHost(node.sni, "sni");
      sanitizeTransport(node, out, { allowedNetworks: new Set(["ws", "grpc"]), requireTlsForOptions: false });
      return out;
    }
    case "vless": {
      out.uuid = requireSafeString(node.uuid, "uuid", { maxLength: 128, allowSpaces: false });
      if (node.flow !== undefined) {
        if (typeof node.flow !== "string" || !VLESS_FLOWS.has(node.flow)) {
          failSchema("Clash proxy VLESS flow is unsupported", "unsupported_node_option");
        }
        out.flow = node.flow;
      }
      sanitizeTransport(node, out, { allowedNetworks: new Set(["tcp", "ws", "grpc"]), requireTlsForOptions: true });
      if (node["reality-opts"] !== undefined) {
        if (!out.tls) failSchema("VLESS reality-opts requires tls=true", "unsupported_node_option");
        out["reality-opts"] = sanitizeRealityOpts(node["reality-opts"]);
      }
      return out;
    }
    case "hysteria2": {
      out.password = requireSafeString(node.password, "password");
      if (node.sni !== undefined) out.sni = requireServerHost(node.sni, "sni");
      if (node.obfs !== undefined) {
        if (node.obfs !== "salamander") {
          failSchema("Clash proxy hysteria2 obfs is unsupported", "unsupported_node_option");
        }
        if (node["obfs-password"] === undefined) {
          failSchema("Hysteria2 obfuscation needs both type and password");
        }
        out.obfs = node.obfs;
      }
      if (node["obfs-password"] !== undefined) {
        if (node.obfs !== "salamander") {
          failSchema("Hysteria2 obfuscation needs both type and password");
        }
        out["obfs-password"] = requireSafeString(node["obfs-password"], "obfs-password");
      }
      if (node.alpn !== undefined) out.alpn = sanitizeAlpn(node.alpn);
      if (node["skip-cert-verify"] !== undefined) {
        out["skip-cert-verify"] = requireBoolean(node["skip-cert-verify"], "skip-cert-verify");
      }
      return out;
    }
    case "tuic": {
      out.uuid = requireSafeString(node.uuid, "uuid", { maxLength: 128, allowSpaces: false });
      out.password = requireSafeString(node.password, "password");
      if (node["congestion-controller"] !== undefined) {
        if (typeof node["congestion-controller"] !== "string" || !TUIC_CONGESTION_CONTROLLERS.has(node["congestion-controller"])) {
          failSchema("Clash proxy TUIC congestion-controller is unsupported", "unsupported_node_option");
        }
        out["congestion-controller"] = node["congestion-controller"];
      }
      if (node["udp-relay-mode"] !== undefined) {
        if (typeof node["udp-relay-mode"] !== "string" || !TUIC_UDP_RELAY_MODES.has(node["udp-relay-mode"])) {
          failSchema("Clash proxy TUIC udp-relay-mode is unsupported", "unsupported_node_option");
        }
        out["udp-relay-mode"] = node["udp-relay-mode"];
      }
      if (node.sni !== undefined) out.sni = requireServerHost(node.sni, "sni");
      if (node.alpn !== undefined) out.alpn = sanitizeAlpn(node.alpn);
      if (node["skip-cert-verify"] !== undefined) {
        out["skip-cert-verify"] = requireBoolean(node["skip-cert-verify"], "skip-cert-verify");
      }
      if (node["reduce-rtt"] !== undefined) out["reduce-rtt"] = requireBoolean(node["reduce-rtt"], "reduce-rtt");
      if (node["fast-open"] !== undefined) out["fast-open"] = requireBoolean(node["fast-open"], "fast-open");
      if (node["heartbeat-interval"] !== undefined) {
        if (
          typeof node["heartbeat-interval"] !== "number"
          || !Number.isFinite(node["heartbeat-interval"])
          || node["heartbeat-interval"] <= 0
          || node["heartbeat-interval"] > 3_600_000
        ) {
          failSchema("Clash proxy TUIC heartbeat-interval is invalid");
        }
        out["heartbeat-interval"] = node["heartbeat-interval"];
      }
      return out;
    }
    default:
      failSchema("Clash YAML contains an unsupported proxy type", "unsupported_node_type");
  }
}
