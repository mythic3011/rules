import { compileRoutingProfile, type CompiledRoutingPlan } from "./compiler.js";
import type { RoutingIssue } from "./issues.js";
import { compileMihomoFragment, type MihomoFragmentIR, type MihomoProjectionConfig } from "./mihomo-projection.js";
import type { RoutingConfig } from "./schema.js";
import { validateRoutingSemantics } from "./semantic-validator.js";

/**
 * Per-build cache eliminating duplicate semantic validation, profile
 * compilation, Mihomo projection compilation, and shared base-file I/O
 * across buildRoutingArtifacts and materialize-private.
 */
export class BuildSession {
  private readonly semanticsIssues = new WeakMap<RoutingConfig, readonly RoutingIssue[]>();
  private readonly compiledProfiles = new Map<string, CompiledRoutingPlan>();
  private readonly mihomoFragments = new Map<string, MihomoFragmentIR>();
  private readonly textFiles = new Map<string, string>();

  public getSemanticIssues(config: RoutingConfig): readonly RoutingIssue[] {
    let cached = this.semanticsIssues.get(config);
    if (cached === undefined) {
      cached = validateRoutingSemantics(config);
      this.semanticsIssues.set(config, cached);
    }
    return cached;
  }

  public compileProfile(
    config: RoutingConfig,
    profileId: string,
    dnsProfileId?: string,
  ): CompiledRoutingPlan {
    const key = `${profileId}\0${dnsProfileId ?? ""}`;
    let cached = this.compiledProfiles.get(key);
    if (cached === undefined) {
      cached = compileRoutingProfile(config, profileId, dnsProfileId, {
        validatedSemanticsIssues: this.getSemanticIssues(config),
      });
      this.compiledProfiles.set(key, cached);
    }
    return cached;
  }

  public compileMihomo(
    config: RoutingConfig,
    projection: MihomoProjectionConfig,
    profileId: string,
  ): MihomoFragmentIR {
    let cached = this.mihomoFragments.get(profileId);
    if (cached === undefined) {
      cached = compileMihomoFragment(config, projection, profileId, {
        validatedSemanticsIssues: this.getSemanticIssues(config),
        compiledPlan: this.compileProfile(config, profileId),
      });
      this.mihomoFragments.set(profileId, cached);
    }
    return cached;
  }

  public getCachedText(path: string): string | undefined {
    return this.textFiles.get(path);
  }

  public setCachedText(path: string, content: string): void {
    this.textFiles.set(path, content);
  }
}
