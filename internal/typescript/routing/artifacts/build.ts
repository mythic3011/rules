import { mkdir, readFile, readdir, writeFile } from "node:fs/promises";
import { basename, dirname, join } from "node:path";
import { z } from "zod";

import { BuildSession } from "../build-session.js";
import { composeShadowProfile, expectedShadowArtifacts } from "../shadow-profile.js";
import { RoutingConfigSchema } from "../schema.js";
import { expectedRoutingArtifacts, routingArtifactName } from "../routing-artifacts.js";
import { type RoutingContext } from "../project/loader.js";
import { compileRegions, loadRegionsSource, renderJson } from "../regions/compile.js";
import { RegionsConfigSchema } from "../regions/schema.js";
import {
  SemanticParityError,
  buildSemanticParityReport,
  renderSemanticParityReport,
} from "../semantic-parity.js";

export interface BuiltRoutingArtifact {
  readonly path: string;
  readonly content: string;
}

function artifact(path: string, content: string): BuiltRoutingArtifact {
  return { path, content };
}

function compareCodepoints(left: string, right: string): number {
  return left < right ? -1 : left > right ? 1 : 0;
}

export async function buildRoutingInputArtifacts(
  context: RoutingContext,
  session: BuildSession = new BuildSession(),
): Promise<readonly BuiltRoutingArtifact[]> {
  const artifacts: BuiltRoutingArtifact[] = [];
  for (const [name, content] of expectedRoutingArtifacts(context.config, context.projection, context.project, session)) {
    artifacts.push(artifact(join(context.project.generatedArtifactDirectory, name), content));
  }

  const regionsSource = await loadRegionsSource(context.project.regionsSource);
  const { compiled, legacy } = compileRegions(regionsSource);
  artifacts.push(artifact(
    context.project.schemaOutput,
    `${JSON.stringify(z.toJSONSchema(RoutingConfigSchema), null, 2)}\n`,
  ));
  artifacts.push(artifact(
    context.project.regionsSchemaOutput,
    `${JSON.stringify(z.toJSONSchema(RegionsConfigSchema), null, 2)}\n`,
  ));
  artifacts.push(artifact(
    join(context.project.generatedArtifactDirectory, routingArtifactName(context.project, "regions-compiled")),
    renderJson(compiled),
  ));
  artifacts.push(artifact(context.project.regionsV1Output, renderJson(legacy)));

  return artifacts.sort((left, right) => compareCodepoints(left.path, right.path));
}

export async function buildShadowCandidateArtifact(
  context: RoutingContext,
  session: BuildSession = new BuildSession(),
): Promise<BuiltRoutingArtifact | undefined> {
  let baseText = session.getCachedText(context.project.legacyRelaxedBase);
  if (baseText === undefined) {
    baseText = await readFile(context.project.legacyRelaxedBase, "utf8");
    session.setCachedText(context.project.legacyRelaxedBase, baseText);
  }
  const shadow = await composeShadowProfile(
    context.config,
    context.projection,
    context.project.legacyRelaxedBase,
    context.parity,
    context.project.shadowTemplate,
    {
      preloadedBaseText: baseText,
      precompiledFragment: session.compileMihomo(context.config, context.projection, "hk"),
    },
  );
  const candidateName = routingArtifactName(context.project, "shadow-candidate");
  const candidateContent = expectedShadowArtifacts(shadow, context.project).get(candidateName);
  if (candidateContent === undefined) return undefined;
  return artifact(join(context.project.generatedArtifactDirectory, candidateName), candidateContent);
}

export async function buildRoutingArtifacts(
  context: RoutingContext,
  session: BuildSession = new BuildSession(),
): Promise<readonly BuiltRoutingArtifact[]> {
  let baseText = session.getCachedText(context.project.legacyRelaxedBase);
  if (baseText === undefined) {
    baseText = await readFile(context.project.legacyRelaxedBase, "utf8");
    session.setCachedText(context.project.legacyRelaxedBase, baseText);
  }
  const inputArtifactsPromise = buildRoutingInputArtifacts(context, session);
  const shadowPromise = composeShadowProfile(
    context.config,
    context.projection,
    context.project.legacyRelaxedBase,
    context.parity,
    context.project.shadowTemplate,
    {
      preloadedBaseText: baseText,
      precompiledFragment: session.compileMihomo(context.config, context.projection, "hk"),
    },
  );
  const parityPromise = buildSemanticParityReport(context.config, context.project, baseText);
  const [inputArtifacts, shadow, semanticParity] = await Promise.all([
    inputArtifactsPromise,
    shadowPromise,
    parityPromise,
  ]);
  const artifacts = [...inputArtifacts];
  for (const [name, content] of expectedShadowArtifacts(shadow, context.project)) {
    artifacts.push(artifact(join(context.project.generatedArtifactDirectory, name), content));
  }
  artifacts.push(artifact(
    join(
      context.project.generatedArtifactDirectory,
      routingArtifactName(context.project, "semantic-parity-report"),
    ),
    renderSemanticParityReport(semanticParity),
  ));
  return artifacts.sort((left, right) => compareCodepoints(left.path, right.path));
}

export async function writeRoutingArtifacts(
  artifacts: readonly BuiltRoutingArtifact[],
): Promise<void> {
  for (const artifact of artifacts) {
    await mkdir(dirname(artifact.path), { recursive: true });
    await writeFile(artifact.path, artifact.content, "utf8");
  }
}

export async function checkRoutingBuild(
  artifacts: readonly BuiltRoutingArtifact[],
): Promise<void> {
  const readResults = await Promise.all(artifacts.map(async (entry) => {
    try {
      return { entry, actual: await readFile(entry.path, "utf8"), missing: false as const };
    } catch (error: unknown) {
      if (error instanceof Error && "code" in error && error.code === "ENOENT") {
        return { entry, actual: "", missing: true as const };
      }
      throw error;
    }
  }));
  const issues: { readonly path: readonly string[]; readonly message: string }[] = [];
  for (const { entry, actual, missing } of readResults) {
    if (missing) {
      issues.push({ path: [entry.path], message: "expected routing artifact is missing" });
    } else if (actual !== entry.content) {
      issues.push({ path: [entry.path], message: "routing artifact content differs from deterministic build" });
    }
  }
  const generatedDirectories = new Map<string, Set<string>>();
  for (const entry of artifacts) {
    const directory = dirname(entry.path);
    const names = generatedDirectories.get(directory) ?? new Set<string>();
    names.add(basename(entry.path));
    generatedDirectories.set(directory, names);
  }
  for (const [directory, expected] of generatedDirectories) {
    if (![...expected].some((name) => name.endsWith(".plan.json"))) continue;
    let entries;
    try {
      entries = await readdir(directory, { withFileTypes: true, encoding: "utf8" });
    } catch (error: unknown) {
      if (error instanceof Error && "code" in error && error.code === "ENOENT") continue;
      throw error;
    }
    for (const entry of entries) {
      if (!entry.isFile() || expected.has(entry.name)) continue;
      if (/(?:-plan|\.plan|\.mihomo-fragment|\.full-profile-candidate|\.parity-report|semantic-parity-report|regions\.compiled)\.(?:json|yaml)$/.test(entry.name)) {
        issues.push({ path: [directory, entry.name], message: "unexpected stale artifact is present" });
      }
    }
  }
  for (const artifact of artifacts) {
    if (!artifact.path.endsWith("semantic-parity-report.json")) continue;
    try {
      const report = JSON.parse(artifact.content) as { status?: string };
      if (report.status === "fail") {
        throw new SemanticParityError([
          { code: "policy-invariant", path: ["semantic-parity"], message: "semantic parity report status is fail" },
        ]);
      }
    } catch (error: unknown) {
      if (error instanceof SemanticParityError) throw error;
      issues.push({ path: [artifact.path], message: "semantic parity report is not valid JSON" });
    }
  }
  if (issues.length > 0) {
    const error = new Error(issues.map((issue) => `${issue.path.join(".")}: ${issue.message}`).join("\n"));
    error.name = "RoutingBuildCheckError";
    throw error;
  }
}
