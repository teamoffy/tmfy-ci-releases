// Execute with the staged/extracted native binary, not bootstrap Bun.
import { readFileSync, writeFileSync } from "node:fs";
import { release } from "node:os";
const [file, sourceRef, remove, platform, mode] = Bun.argv.slice(2);
const p = JSON.parse(readFileSync(file, "utf8"));
const wanted = remove === "none" ? [] : remove.split(",");
const host = `${process.platform}-${process.arch === "arm64" ? "aarch64" : process.arch}`;
if (p.recipe !== "r3") throw new Error("Unexpected native recipe revision");
if (host !== platform || p.platform !== platform) throw new Error("Native platform mismatch");
if (p.sourceReference !== sourceRef || p.sourceCommit !== Bun.revision) throw new Error("Native binary/provenance revision mismatch");
if (JSON.stringify(p.remove) !== JSON.stringify(wanted) || p.removalMetadataVerified !== true) throw new Error("Removal metadata mismatch");
if (p.sourcePatchSHA256 !== process.env.BUN_PATCH_SHA256) throw new Error("Native source patch identity mismatch");
if (p.targetFormat !== (process.platform === "darwin" ? "Mach-O" : "ELF")) throw new Error("Unexpected native executable format");
if (platform === "darwin-aarch64" && process.env.BUN_NATIVE_SIGNATURE !== "verified") throw new Error("ARM64 macOS requires a verified signature");
if (mode === "stamp") {
  p.nativeValidation = "passed";
  p.nativeValidationPlatform = platform;
  p.nativeValidationKernel = release();
  p.nativeValidationRevision = Bun.revision;
  p.nativeSignature = process.env.BUN_NATIVE_SIGNATURE;
  p.nativeValidationChecks = ["architecture", "signature-policy", "revision", "runtime-smoke"];
  writeFileSync(file, JSON.stringify(p, null, 2) + "\n");
} else if (mode !== "check") throw new Error("Unknown validation mode");
