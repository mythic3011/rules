/**
 * Network Ops Core - Shared Utilities
 */

const NUMBER_FMT = new Intl.NumberFormat('en-US');

export function fmt(n) {
  return NUMBER_FMT.format(n || 0);
}

export function safeUrl(url) {
  if (typeof url !== 'string') return null;
  const trimmed = url.trim();
  if (!/^https?:\/\//i.test(trimmed)) return null;
  try {
    const parsed = new URL(trimmed);
    return parsed.protocol === 'http:' || parsed.protocol === 'https:' ? trimmed : null;
  } catch {
    return null;
  }
}

export function safeRelativeAssetPath(assetPath) {
  if (typeof assetPath !== 'string') return null;
  let normalized = assetPath.trim();
  if (!normalized || normalized.startsWith('/') || /\\|[\u0000-\u001f\u007f]/u.test(normalized)) {
    return null;
  }
  if (/^[a-z][a-z0-9+.-]*:/i.test(normalized)) return null;
  if (normalized.startsWith('./')) normalized = normalized.slice(2);
  const parts = normalized.split('/');
  if (!parts.length || parts.some((part) => !part || part === '.' || part === '..')) {
    return null;
  }
  return `./${parts.map((part) => encodeURIComponent(part)).join('/')}`;
}

export function isIPv4(input) {
  const parts = input.trim().split('.');
  return (
    parts.length === 4 &&
    parts.every((part) => /^\d{1,3}$/.test(part) && Number(part) >= 0 && Number(part) <= 255)
  );
}

export function ipv4ToInt(ip) {
  return ip.split('.').reduce((acc, part) => ((acc << 8) + Number(part)) >>> 0, 0) >>> 0;
}

export function parseCidrLine(line) {
  if (typeof line !== 'string') return null;
  const match = line.match(/(?:^|[\s,'"-])(\d{1,3}(?:\.\d{1,3}){3}\/\d{1,2})(?=$|[\s,'"#])/);
  if (!match) return null;
  const cidr = match[1];
  const [base, prefixStr] = cidr.split('/');
  const prefix = Number(prefixStr);
  if (!Number.isInteger(prefix) || prefix < 0 || prefix > 32 || !isIPv4(base)) {
    return null;
  }
  return cidr;
}

export function cidrContains(ipInt, cidr) {
  const [base, prefixStr] = cidr.split('/');
  const prefix = Number(prefixStr);
  if (!Number.isInteger(prefix) || prefix < 0 || prefix > 32 || !isIPv4(base)) {
    return false;
  }
  const baseInt = ipv4ToInt(base);
  const mask = prefix === 0 ? 0 : (0xffffffff << (32 - prefix)) >>> 0;
  return (ipInt & mask) === (baseInt & mask);
}

export function buildSkippedReason(asset) {
  if (asset.asset_class === 'mixed') return 'mixed_not_enabled';
  if (asset.asset_class === 'domain') return 'domain_only_asset';
  return 'unsupported_type';
}
