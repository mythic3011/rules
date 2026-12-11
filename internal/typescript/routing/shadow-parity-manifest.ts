import { readFile } from "node:fs/promises";
import YAML from "yaml";
import { z } from "zod";

import { formatIssues, type RoutingIssue } from "./issues.js";

const Name = z.string().min(1);
const Unique = z
  .array(Name)
  .min(1)
  .superRefine((items, ctx) => {
    const seen = new Set<string>();
    for (const [index, item] of items.entries()) {
      if (seen.has(item)) {
        ctx.addIssue({
          code: "custom",
          path: [index],
          message: `duplicate entry: ${item}`,
        });
      } else {
        seen.add(item);
      }
    }
  });
const Meta = z
  .object({
    surface: z.enum(["proxy-groups", "rule-providers", "rules", "dns"]),
    reason: Name,
    policyReference: Name,
  })
  .strict();
const GroupDelta = Meta.extend({
  surface: z.literal("proxy-groups"),
  operation: z.literal("replace-set"),
  remove: Unique.min(1),
  add: Unique,
}).strict();
const ProviderDelta = Meta.extend({
  surface: z.literal("rule-providers"),
  operation: z.literal("replace-key-set"),
  remove: Unique.min(1),
  add: Unique,
}).strict();
const RulesDelta = Meta.extend({
  surface: z.literal("rules"),
  operation: z.literal("replace-contiguous-interval"),
  before: Unique.length(2),
  remove: Unique.min(1),
  after: Name,
  add: Unique,
}).strict();
const DnsDelta = Meta.extend({
  surface: z.literal("dns"),
  operation: z.literal("add-map-entry"),
  map: z.literal("nameserver-policy"),
  key: Name,
  value: Unique,
}).strict();

export const ShadowParityManifestSchema = z
  .object({
    schemaVersion: z.literal(1),
    deltas: z
      .object({
        "proxy-groups": GroupDelta,
        "rule-providers": ProviderDelta,
        rules: RulesDelta,
        dns: DnsDelta,
      })
      .strict(),
  })
  .strict();
export type ShadowParityManifest = z.infer<typeof ShadowParityManifestSchema>;
export type ShadowRulesDelta = z.infer<typeof RulesDelta>;

export class ShadowProfileError extends Error {
  public constructor(public readonly issues: readonly RoutingIssue[]) {
    super(formatIssues(issues));
    this.name = "ShadowProfileError";
  }
}

export function shadowIssue(
  code: RoutingIssue["code"],
  path: readonly (string | number)[],
  message: string,
): RoutingIssue {
  return { code, path, message };
}

export async function loadShadowParityManifest(
  path: string,
): Promise<ShadowParityManifest> {
  const document = YAML.parseDocument(await readFile(path, "utf8"), {
    uniqueKeys: true,
  });
  if (document.errors.length > 0)
    throw new ShadowProfileError(
      document.errors.map((entry) =>
        shadowIssue("invalid-yaml", [path], entry.message),
      ),
    );
  const parsed = ShadowParityManifestSchema.safeParse(document.toJS());
  if (!parsed.success)
    throw new ShadowProfileError(
      parsed.error.issues.map((entry) =>
        shadowIssue("schema", entry.path.map(String), entry.message),
      ),
    );
  return parsed.data;
}
