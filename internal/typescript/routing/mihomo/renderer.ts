import YAML from "yaml";

import type { MihomoFragmentIR } from "./types.js";

export function projectMihomoFragmentObject(ir: MihomoFragmentIR): Record<string, unknown> {
  return {
    "proxy-groups": ir.groups.map((group) => (
      group.type === "select"
        ? {
          name: group.name,
          type: group.type,
          "empty-fallback": group.emptyFallback,
          proxies: group.proxies,
          ...(group.use === undefined ? {} : { use: group.use }),
          ...(group.filter === undefined ? {} : { filter: group.filter }),
        }
        : {
          name: group.name,
          type: group.type,
          "empty-fallback": group.emptyFallback,
          use: group.use,
          filter: group.filter,
          url: group.url,
          interval: group.interval,
          tolerance: group.tolerance,
        }
    )),
    "rule-providers": ir.ruleProviders,
    dns: {
      "respect-rules": ir.dns.respectRules,
      "default-nameserver": ir.dns.defaultNameserver,
      "proxy-server-nameserver": ir.dns.proxyServerNameserver,
      nameserver: ir.dns.nameserver,
      "nameserver-policy": ir.dns.nameserverPolicy,
    },
    rules: ir.rules,
  };
}

export function renderMihomoFragment(ir: MihomoFragmentIR): string {
  const document = new YAML.Document(projectMihomoFragmentObject(ir));
  document.commentBefore = `NON-STANDALONE AI ROUTING FRAGMENT\nPROVENANCE: ${ir.metadata.provenance}\nEXTERNAL PROXY PROVIDERS: ${ir.metadata.externalProxyProviders.join(", ")}\nGlobal MATCH remains owned by the Python generator.`;
  return document.toString();
}
