# Bun source recipe validation

The report below was imported with the older source-build patch. Its r1/r2
measurements describe that earlier Linux x64 build and have not been reproduced
for this branch. The adapted r3 recipe targets Linux x64, Linux ARM64, and
macOS ARM64 only. Historical references to Intel macOS and four-platform gates
below do not describe the current workflow.

Checked locally on **Linux x64, 2026-11-07**, before the native-macOS extension.
The validated Linux-only integration patch is identified by SHA-256
`bf3d6a55265c9493cfa64de0bc7b68147f64c613b565438f047b665352821a4b`.
The later native-macOS workflow/source-build extension has not been run on a Mac
in this environment; the results below must not be read as macOS validation.

This is a development-source
validation, not a successful hosted Actions run or a published release.

## Original r1 exact inputs

- Recipe repository baseline: `0afa5bb25e3f8181a65dff2a097c300578ea17be`.
- Bun development source: `7ca0042d3ba23ed60fd9cd8af1a1ce6ec3f8d074`.
- Bundled native source patch SHA-256:
  `316309b5ffa7bf7a001407d3015bc3bedcb370bc74d58e7a557939a4a45466d9`.
- Profile: release, trimmable, canary explicitly enabled; two linker/ThinLTO
  jobs. The initial unconstrained linker exceeded the local memory limit;
  the bounded-linker retry succeeded. Source builds remain resource-intensive.
- Allowed groups: `cli,spawn`. Removed groups: `aot,lint,fmt,bundler`.
- Host libc: glibc 2.41. Highest required symbol version measured from the
  final ELF: **GLIBC_2.38**. An older upstream glibc sysroot was not provisioned.

## Original r1 results checked

- Native source compilation and final link completed.
- Entire upstream `compile-trim-runtime-refused-options.test.ts`, including
  the added native-runtime regressions: **20 passed, 0 failed, 173 assertions**.
- Requested removal metadata matched the exact source feature model. The
  no-removal baseline removed no features. SQLite, package management,
  interpreter/transpiler, hot reload and process.execve remained present.
- Packaged binary smoke tests passed both before packing and after extracting
  the archive: JS/TypeScript, eval/new Function, SQLite create/insert/query,
  local dependency install and package scripts, symlink execution, empty-env
  subprocesses, bidirectional inherited/empty-env fork IPC, Worker messages,
  actual `--hot` file-edit reload, plain Bun.serve/local fetch and bun:test.
- Selected removed commands failed, and Bun.build reported its removed-feature
  error. Embedded metadata independently proved AOT removal even when the
  bundler was also absent.
- All **16 selectable removal profiles** passed embedded-feature metadata
  verification and the complete runtime smoke suite. Archive packing and
  re-extraction were checked for the default four-removal profile only.
- Additional positive retained-capability spot checks passed for no removals,
  AOT-only removal and bundler-only removal. Guard probes rejected marked
  no-CLI/AOT payloads; a marker prefix did not activate the native runtime.
- Offline recipe/source-integrity tests, shell syntax, ShellCheck 0.11.0,
  actionlint 1.7.12 and application of the generated integration patch to a
  fresh baseline passed.

## Original r1 measured executable sizes

| Comparison | Bytes |
| --- | ---: |
| Full source-built Bun | 140,672,216 |
| Same compile pipeline with no removals | 142,564,136 |
| Requested trimmed runtime | 98,549,864 |

The trimmed runtime saves **42,122,352 bytes (29.94%)** versus the full
source-built executable, or **44,014,272 bytes (30.87%)** versus the matching
no-removal pipeline. These are executable sizes, not compressed archive sizes.
The packaged provenance JSON records the exact measurements and feature list.
The checked default-profile archive SHA-256 is
`bc925c7ff54cd3a01134172cad45e1e74abe54fa47e8125c2f99ed5e955ebc6f`.

## Scope and limitations

- Only local Linux x64 native compilation is claimed here. All 16 profiles
  passed metadata/runtime checks; the default four-removal profile additionally
  passed the complete archive packing and re-extraction round trip.
- Linux ARM64 is configured but was not natively built here. Hosted Actions
  runner time, disk and memory suitability has not been demonstrated.
- The updated workflow implements native macOS Intel/ARM64 builds with LLVM
  `ld64.lld`, existing Xcode SDK discovery and a macOS 13.0 deployment floor.
  Those jobs have not been executed locally. Both must pass architecture,
  signature policy, revision, runtime and archive-round-trip gates before a
  four-platform release can publish. No stock binary is relabeled trimmed.
- Latest stable **1.4.4 lacks this trimming support**. Stable remains the
  default source and fails clearly; there is no automatic development fallback.
- The measured GLIBC symbol floor is necessary, not a guarantee of deployment
  compatibility on every distribution. Test the intended target environment.
- No Actions workflow was dispatched and no release was published as part of
  this validation.

## Native macOS extension status

The updated recipe runs Linux x64/ARM64 and macOS Intel/ARM64 on matching
native runners. macOS explicitly selects the bundled `--macos-lld=on` source
option and a macOS 13.0 deployment floor, using the runner's already-installed
Xcode SDK. No Linux-to-Mac cross-build, SDK downloader or SDK-license acceptance
step is included.

The integration's offline tests check native host/target rejection, the explicit
macOS LLD/deployment arguments and four-platform publication gates. Linux
metadata verification and the expanded runtime smoke (including the JIT hot
loop) were rechecked using the source executable built in this workspace.
This does not establish macOS execution or hosted-runner resource suitability.

Before each platform can publish, its fresh full source executable must pass
five upstream configuration/runtime/FFI test files, its trimmed binary must pass
native revision/architecture checks and the runtime suite, and its re-extracted
archive must pass again. macOS additionally checks Mach-O signature policy:
ARM64 requires a valid signature; Intel may be unsigned, but an existing
signature must verify. macOS-specific tests and those native checks remain
unexecuted locally and are mandatory CI gates, not assumed successes.

## Current r2 Linux validation

The current native-macOS integration was also revalidated locally on Linux x64
on 2026-11-07, using the same exact Bun source commit above. The new bundled
source patch SHA-256 is
`31dc809e115ad75944a888714fc71e7af36b00172a8a77d4e0c7528736e88a9c`.
It applied cleanly to the pristine pinned source, and its resulting source diff
matched the tested source tree byte for byte.

- Build-then-exec configuration/runtime suite: **61 passed, 5 Mac-only skipped,
  0 failed, 296 assertions** across four files.
- The actual updated recipe additionally includes the Mac FFI export test:
  **61 passed, 6 Mac-only skipped, 0 failed, 296 assertions** across five files.
- Upstream trim feature consistency tests: **8 passed, 0 failed, 19 assertions**.
- Synthetic Mach-O metadata tests: **4 passed, 0 failed, 7 assertions**. These
  test both CPU identities, the macOS 13.0 floor, the 18 MiB stack and malformed
  headers. They are format/configuration tests, not Mac execution.
- Build-system TypeScript checking, offline source/ref/profile/integrity tests,
  native-host rejection, four-platform release gating, shell syntax, ShellCheck
  and actionlint passed.
- Native Mac option tests include an explicitly mocked Linux subprocess path
  for both Mac architectures. The real Mac tests are not relabeled as passed.

The native Linux build command completed incrementally with the updated source
configuration. Linux executable sizes are unchanged: full source-built Bun
140,672,216 bytes, no-removal pipeline 142,564,136 bytes, selected trimmed runtime
98,549,864 bytes. Savings remain **42,122,352 bytes (29.94%)** against the full
source executable, or **44,014,272 bytes (30.87%)** against the matching pipeline.
Only the default four-removal profile was rerun for this r2 update; the all-16
profile result above belongs to r1. No Linux ARM64, native Mac or hosted Actions
execution is claimed. The configured native CI gates remain necessary.

The r2 default-profile Linux package passed full smoke checks before packing and
again after extraction, including the JIT hot loop, SQLite, package installation,
eval/print, symlinks, clean-environment subprocesses, fork IPC, Workers, hot
reload and local HTTP. The archive is 37,359,282 bytes; SHA-256:
`b7badb27dedf43dfac0b7b217f66b9f04f4e40c00bb59442ebf870509d94fc06`.

## Adapted r3 checks (2026-11-08)

The recipe now publishes only Linux x64, Linux ARM64, and macOS ARM64.
The obsolete stock ZIP repacker and Intel macOS bootstrap/signature branches
were removed. Release assembly requires exactly three matching native passes;
missing platforms, mixed source identities, unsigned ARM64 Mac binaries, and
extra archives are rejected. The recipe revision is r3 so these packages have
a separate identity from r2 artifacts.

Checks run on the macOS ARM64 workspace:

- The exact development commit above was fetched into a temporary directory.
  The bundled source patch applied cleanly through the real prepare phase.
- Offline configuration, source-integrity, channel/ref selection, native host
  rejection, and three-platform publication tests passed.
- Mach-O metadata unit tests: 4 passed, including Intel macOS rejection.
- Shared platform regressions passed; the Ubuntu-only dependency-label check
  is skipped locally and remains in Linux CI.
- Shell syntax, ShellCheck, actionlint, CPU baseline checks, and diff whitespace
  checks passed.

No full Bun compilation, trimmed-binary measurement, or publication was run
for r3. The earlier size/smoke results above remain historical evidence only.
