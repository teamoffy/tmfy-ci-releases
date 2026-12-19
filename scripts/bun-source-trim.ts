// Run with the freshly source-built, trimmable Bun, never with bootstrap Bun.
import { statSync, writeFileSync, unlinkSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { inspectMacOS } from "./bun-source-mach-metadata";
const [entrypoint, outfile, requested, provenanceFile] = Bun.argv.slice(2);
const sourceCommit = process.env.BUN_SOURCE_COMMIT;
if (!sourceCommit || !/^[a-f0-9]{40}$/.test(sourceCommit) || Bun.revision !== sourceCommit) {
  throw new Error(`Source revision mismatch: expected ${sourceCommit}, built ${Bun.revision}`);
}
const remove = requested === "none" ? [] : requested.split(",");
const allowed = new Set(["aot", "lint", "fmt", "bundler"]);
if (remove.some(x => !allowed.has(x))) throw new Error("Unsupported removal");
// Probe an invalid feature first: older stable builds silently ignore trim.
let rejectsInvalid = false;
try {
  const probe = await Bun.build({entrypoints: [entrypoint], compile: {
    outfile: outfile + ".unsupported-probe",
    trim: {allow: ["cli", "spawn"], remove: ["__invalid_feature_must_fail__"]},
  }} as any);
  rejectsInvalid = !probe.success;
} catch { rejectsInvalid = true; }
if (!rejectsInvalid) throw new Error("This source build silently ignores trim. No fallback to development is allowed.");
// Read the same embedded metadata that upstream's trim regression tests use.
// Derive feature indices from this exact source, never hard-code their offsets.
const sourceDir = process.env.BUN_SOURCE_DIR;
if (!sourceDir) throw new Error("BUN_SOURCE_DIR is required for feature metadata verification");
const { loadFeatures } = await import(pathToFileURL(join(sourceDir, "scripts/build/trim/features.ts")).href);
const { readRemovedFeatures } = await import(pathToFileURL(join(sourceDir, "test/aot/trimmed-against-whole/removed-features.ts")).href);
const model = loadFeatures(sourceDir);
const targetExecutable = process.execPath;
const platform = process.env.BUN_PLATFORM || `${process.platform}-${process.arch === "arm64" ? "aarch64" : process.arch}`;
const darwin = platform.startsWith("darwin-");
const hostPlatform = `${process.platform}-${process.arch === "arm64" ? "aarch64" : process.arch}`;
if (platform !== hostPlatform) throw new Error(`Native trim host mismatch: ${hostPlatform} != ${platform}`);
async function compile(path: string, removals: string[]) {
  const result = await Bun.build({entrypoints: [entrypoint], compile: {
    outfile: path,
    execArgv: ["--bun-custom-reusable-runtime-v1"],
    autoloadPackageJson: true, autoloadTsconfig: true,
    autoloadBunfig: true, autoloadDotenv: true,
    trim: {allow: ["cli", "spawn"], remove: removals, log: true},
  }} as any);
  if (!result.success) throw new AggregateError(result.logs, "Trimming failed");
  return result;
}
const baselineFile = outfile + ".baseline";
await compile(baselineFile, []);
const baselineRemoved = readRemovedFeatures(baselineFile);
if (!baselineRemoved) throw new Error("Baseline has no embedded removed-feature metadata");
const result = await compile(outfile, remove);
const actualRemoved = readRemovedFeatures(outfile);
if (!actualRemoved) throw new Error("Runtime has no embedded removed-feature metadata");
const expectedRemoved = new Set<number>(baselineRemoved);
for (const group of remove) {
  const declared = model.trimFeatures.find((feature: any) => feature.name === group);
  if (!declared) throw new Error(`Source lacks requested feature group ${group}`);
  for (const name of declared.features) {
    const feature = model.features.find((feature: any) => feature.name === name);
    if (!feature) throw new Error(`Unknown source feature ${name}`);
    expectedRemoved.add(feature.index);
  }
}
if (remove.includes("aot")) {
  // Without the AOT compiler no compiled code runs, so its runtime-operation families leave too.
  for (const feature of model.features) {
    if (feature.enteredFrom === "compiled-code") expectedRemoved.add(feature.index);
  }
}
if (actualRemoved.length !== expectedRemoved.size || actualRemoved.some((index: number) => !expectedRemoved.has(index))) {
  throw new Error("Embedded removed features do not exactly match baseline plus requested groups");
}
for (const name of ["JIT", "Interpreter", "RuntimeTranspiler", "Install", "Sqlite", "SqliteExtensions", "HotReload", "ProcessExecve"]) {
  const feature = model.features.find((feature: any) => feature.name === name);
  if (!feature || actualRemoved.includes(feature.index)) throw new Error(`Required feature not retained: ${name}`);
}
const featureNames = (indices: number[]) => model.features.filter((feature: any) => indices.includes(feature.index)).map((feature: any) => feature.name);
const baselineBytes = statSync(baselineFile).size;
unlinkSync(baselineFile);
// A host build is not an official glibc-baseline build. Record actual ELF
// symbol requirements and host libc instead of promising older-system support.
let compatibility: Record<string, unknown>;
if (darwin) {
  compatibility = inspectMacOS(readFileSync(outfile), platform);
} else {
  const elf = Bun.spawnSync([process.env.BUN_ELF_READELF || "readelf", "--version-info", outfile]);
  if (elf.exitCode !== 0) throw new Error(`Cannot inspect ELF version requirements: ${elf.stderr}`);
  const versions = [...new Set([...elf.stdout.toString().matchAll(/GLIBC_([0-9]+(?:\.[0-9]+)+)/g)].map(match => match[1]))]
    .sort((a, b) => { const aa = a.split(".").map(Number), bb = b.split(".").map(Number); for (let i = 0; i < Math.max(aa.length, bb.length); i++) { const d = (aa[i] || 0) - (bb[i] || 0); if (d) return d; } return 0; });
  if (!versions.length) throw new Error("ELF has no readable GLIBC version requirements");
  compatibility = { targetFormat: "ELF", hostGlibc: process.env.BUN_HOST_GLIBC, highestRequiredGlibcSymbolVersion: versions.at(-1), glibcSymbolVersions: versions };
}
const provenance = {
  sourceReference: process.env.BUN_SOURCE_REF,
  sourceCommit: process.env.BUN_SOURCE_COMMIT,
  sourcePatchSHA256: process.env.BUN_PATCH_SHA256,
  platform: process.env.BUN_PLATFORM,
  ...compatibility,
  linkJobs: process.env.BUN_CUSTOM_LINK_JOBS,
  sourceRegressionPassed: process.env.BUN_SOURCE_REGRESSION_PASSED === "1",
  baselineBytes,
  baselineAutomaticallyRemovedFeatures: featureNames(baselineRemoved),
  verifiedRemovedFeatures: featureNames(actualRemoved),
  removalMetadataVerified: true,
  runtimeMarker: "--bun-custom-reusable-runtime-v1",
  recipe: "r3", allow: ["cli", "spawn"], remove, retain: ["cli", "sqlite", "package-manager", "interpreter", "transpiler"],
  buildVersion: Bun.version, buildRevision: Bun.revision,
  sourceBinaryBytes: statSync(targetExecutable).size,
  trimDriverBytes: statSync(process.execPath).size,
  runtimeBytes: statSync(outfile).size,
  trimLogs: result.logs.map(String),
};
writeFileSync(provenanceFile, JSON.stringify(provenance, null, 2) + "\n");
console.log(JSON.stringify(provenance, null, 2));
