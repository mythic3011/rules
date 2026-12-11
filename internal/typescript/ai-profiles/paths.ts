import { join } from "node:path";

export type CatalogDocument =
  | "profile"
  | "dns"
  | "regions"
  | "regions-source"
  | "services"
  | "companion-rules"
  | "process-rules"
  | "distribution"
  | "upstream-sources"
  | "adguard-upstream"
  | "external-routing"
  | "profile-templates"
  | "profile-languages";

const DOCUMENT_PATHS: Readonly<Record<CatalogDocument, string>> = {
  profile: "profile.json",
  dns: "dns.json",
  regions: "catalogs/regions.json",
  "regions-source": "catalogs/regions.source.json",
  services: "catalogs/services.json",
  "companion-rules": "catalogs/companion-rules.json",
  "external-routing": "catalogs/external-routing.json",
  "process-rules": "catalogs/process-rules.yaml",
  distribution: "catalogs/distribution.json",
  "upstream-sources": "sources/upstream-sources.json",
  "adguard-upstream": "sources/adguard-upstream.json",
  "profile-templates": "catalogs/profile-templates.json",
  "profile-languages": "catalogs/profile-languages.json",
};

export class CatalogPaths {
  public readonly root: string;

  public constructor(root: string) {
    this.root = root;
  }

  public resolve(document: CatalogDocument): string {
    const relative = DOCUMENT_PATHS[document];
    if (relative === undefined) {
      throw new Error(`Unknown AI catalog document: ${String(document)}`);
    }
    return join(this.root, relative);
  }
}
