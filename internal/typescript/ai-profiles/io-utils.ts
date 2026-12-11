import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { randomBytes } from "node:crypto";
import YAML from "yaml";

export function atomicWriteBytes(
  filePath: string,
  data: Uint8Array,
  options?: { mode?: number; skipIfUnchanged?: boolean },
): boolean {
  const skipIfUnchanged = options?.skipIfUnchanged ?? true;
  if (skipIfUnchanged && existsSync(filePath)) {
    const current = readFileSync(filePath);
    if (Buffer.compare(current, data) === 0) {
      return false;
    }
  }
  const dir = dirname(filePath);
  mkdirSync(dir, { recursive: true });
  const tmpPath = join(dir, `.tmp-${process.pid}-${randomBytes(6).toString("hex")}`);
  try {
    writeFileSync(tmpPath, data);
    if (options?.mode !== undefined) {
      chmodSync(tmpPath, options.mode);
    }
    renameSync(tmpPath, filePath);
  } catch (error) {
    rmSync(tmpPath, { force: true });
    throw error;
  }
  return true;
}

export function atomicWriteText(
  filePath: string,
  text: string,
  options?: { mode?: number; skipIfUnchanged?: boolean },
): boolean {
  return atomicWriteBytes(filePath, Buffer.from(text, "utf8"), options);
}

export function loadYamlUnique(filePath: string): unknown {
  const text = readFileSync(filePath, "utf8");
  return YAML.parse(text, { uniqueKeys: true });
}

export async function fetchHttpsBytes(
  url: string,
  options?: {
    timeoutMs?: number;
    maxBytes?: number;
    headers?: Readonly<Record<string, string>>;
  },
): Promise<Buffer> {
  const parsed = new URL(url);
  if (parsed.protocol !== "https:") {
    throw new Error(`Refusing non-HTTPS fetch: ${url}`);
  }
  const timeoutMs = options?.timeoutMs ?? 30_000;
  const maxBytes = options?.maxBytes ?? 16 * 1024 * 1024;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(url, {
      method: "GET",
      ...(options?.headers !== undefined ? { headers: { ...options.headers } } : {}),
      redirect: "follow",
      signal: controller.signal,
    });
    if (!response.ok) {
      throw new Error(`HTTPS fetch failed (${response.status}): ${url}`);
    }
    if (response.url && !response.url.startsWith("https://")) {
      throw new Error(`Refusing redirect to non-HTTPS URL: ${response.url}`);
    }
    const buf = Buffer.from(await response.arrayBuffer());
    if (buf.byteLength > maxBytes) {
      throw new Error(`HTTPS response exceeded ${maxBytes} bytes: ${url}`);
    }
    return buf;
  } finally {
    clearTimeout(timer);
  }
}
