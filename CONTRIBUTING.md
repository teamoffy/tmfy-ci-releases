# Contributing

## Pipeline

The [release workflow](.github/workflows/release.yml) runs every
2nd day (06:17 UTC). Publishing is main-only: the `check` job is gated on
`refs/heads/main`, so a dispatch on any other ref runs no jobs.

1. **check** — resolves every product's target version from upstream (GitHub
   releases where they exist, git tags or index listings where they don't, the
   Flatcar channel's `version.txt`, and the Adoptium v3 API for OpenJDK) and
   decides whether that version is already released here. For the `oci-*`
   image mirrors it also probes each
   resolved tag on its registry, and for `oci-*`, `k3s`, `k3s-system`,
   `chrome-for-testing`, the `ci-tools.txt` tools, `pulumi-plugins.txt`, and
   the stacks it emits a dynamic build matrix of what's missing.
   It also resolves [`stacks.txt`](scripts/stacks.txt): each cloud declares a
   target Kubernetes minor and the check computes the deployed set (newest
   k3s patch of that minor plus every `oci-images.txt` component through its
   source and k8s rule), dropping the cloud one minor until every coupled
   component resolves. The resolved sets are published as a content-addressed
   `stacks/v<hash>` release. Scheduled runs only mirror upstream releases at
   least 12h old: resolution falls back to the previous release where the
   source has history (Flatcar's channel does not, so it defers instead), and
   `workflow_dispatch` runs bypass the window — forcing a version is the
   escape route.
2. **build-\<product\>** — one parallel job per product with its own platform
   matrix. `fail-fast: false` lets the other targets finish if one target fails.
   Native libraries run consumer tests. Cross-compiled Darwin libraries pass
   link and package checks before publication. Services boot a live server,
   mirrors check upstream hashes where available and OCI repacks check layers.
3. **release-\<product\>** — assembles `SHA256SUMS.txt` and publishes the
   release with notes (upstream URLs/checksums, build recipe, license).
   CI tools, OCI images, and Pulumi providers publish independently after the
   build matrix completes, including when another entry fails. A provider
   still requires all three target archives. New releases remain drafts until
   uploads finish; discovery ignores drafts, so interrupted uploads are retried.
   Stack publication waits for the k3s, k3s-system, and OCI release jobs, then
   checks that every referenced release (including implicit k3s dependencies)
   is published with payloads and checksums. A failed unrelated image does not
   block a stack whose dependencies are already available.
4. **cleanup** — prunes each product's releases beyond the newest
   `KEEP_RELEASES` (45) so fallback versions survive if automation stalls;
   set to `1` for strictly latest-only.

## Force-rebuilding a version

Dispatch `release.yml` from `main` with `product` set — that product always
rebuilds and replaces its release assets and notes in place. By default only
that product builds (`force_only=true`); set `force_only=false` when the forced
release depends on another product also being rebuilt in the same run, such as
`stacks` with new k3s or OCI releases. Dispatches from other branches run no
jobs and publish nothing.
`version` is optional (upstream latest if empty); multi-component products
take slash-joined versions: postgres `18.7/2.32.3/1.0.0/1.5.0`, valkey
`9.1.2/1.0.1`, libgit2 `1.9.7/1.11.1`, flatcar-zfs-sysext `4593.2.5/2.4.4`.
openjdk resolves the newest GA feature release when `version` is empty;
a supplied version is a JDK semver Adoptium publishes for all three
platforms — `27.0.1`, or a bare major like `27` for `.0.0` (the check fails
otherwise).
`oci-mirror` takes `<name>:<tag>` from
[`oci-images.txt`](scripts/oci-images.txt) (e.g. `cilium:v1.20.1`), or force a
single image directly with `product=oci-<name>` + `version=<tag>`; an empty
version rebuilds every image at its newest servable tag. `ci-tools` works the same
way over [`ci-tools.txt`](scripts/ci-tools.txt) — `product=ci-tools` +
`version=<name>:<tag>` or `product=<tool name>` + `version=<tag>`.
`chrome-for-testing` is pin-driven rather than latest-driven:
`product=chrome-for-testing` with an empty `version` rebuilds every CfT
version in [`chrome-for-testing.txt`](scripts/chrome-for-testing.txt), and
`version=<cft-version>` adds or rebuilds one.
`pulumi-plugins` rebuilds every provider in
[`pulumi-plugins.txt`](scripts/pulumi-plugins.txt) at its latest release;
`product=pulumi-plugin-<name>` rebuilds one, and a `version` input picks that
exact upstream release. `stacks` republishes the resolved stacks release
(takes no version). From the Actions tab, or:

```sh
gh workflow run release.yml -f product=zstd -f version=1.5.7
gh workflow run release.yml -f product=sqlite -f version=3.54.1
gh workflow run release.yml -f product=oci-mirror -f version=cilium:v1.20.1
gh workflow run release.yml -f product=oci-cilium -f version=v1.20.1
gh workflow run release.yml -f product=flatcar-zfs-sysext -f version=4593.2.5/2.4.4
gh workflow run release.yml -f product=kubectl -f version=v1.36.4
```

PostgreSQL automatic resolution is addon-first: timescaledb's
`.github/ci_settings.py` per-major `EARLIEST`/`LATEST` bounds, pgvector's
declared minimum Postgres major, and VectorChord's published PG-major Linux
zip assets define the compatible range, and `check.sh` picks the newest
PostgreSQL release inside it (still respecting the 12h bake-in window). An
addon's maximum major or minor therefore caps PostgreSQL instead of always
tracking latest; when the addon starts supporting a newer PostgreSQL major or
minor, the next run advances the combo. A forced `product=postgres` with an
explicit `version=pg/ts/vec/vchord` bypasses that resolution so an existing
combo can still be rebuilt. The Teamoffy CI action currently pins
`18.7-timescale2.32.3-pgvector1.0.0-vchord1.5.0`; rebuild that exact combo
with `product=postgres` and `version=18.7/2.32.3/1.0.0/1.5.0` when upstream
has moved.

## Scripts

- `check.sh` — version resolution for all products. Reads `FORCE_ONLY` /
  `FORCE_PRODUCT` / `FORCE_VERSION` and writes versions and build decisions to
  `GITHUB_OUTPUT`. With `FORCE_ONLY=true`, only the forced product's build flag
  stays true.
  Products that fan out into build matrices (`oci-*`, `k3s`, `k3s-system`,
  `chrome-for-testing`, ci-tools, and `pulumi-plugins.txt`) use JSON matrices;
  `k3s-system` additionally emits a `(version, image)` cell matrix for its
  per-image build fan-out.
- `oci-images.txt` — tracked image mirrors: `<name> <registry/repo>
  <source> <sed> <k8s> <scope>`, one per line. `<source>` is a GitHub repo
  (newest release tag, transformed by `<sed>`, is the image tag), a literal
  `pin:<tag>`, a version-sorted `registry:<regex>` tag filter, or a
  `chart:<component>` reference. A release that is not yet promoted to the
  registry is not eligible, so the newest servable candidate wins. `<k8s>`
  marks how a component tracks a cloud's Kubernetes minor — `any` for
  independent ones, `cilium` for the cilium release that lists the minor in
  its e2e-tested set, `same:<name>`/`chart:<name>` to follow another
  component, or `minor`, `minor-short`, `minor-trail1` for versions that
  encode the minor — and `<scope>` is `shared` or the cloud that runs it.
  The check fails if a pinned tag is unavailable.
- `oci-mirror.sh <name> <repo:tag>` — `skopeo copy` re-encode of one upstream
  image's `linux/amd64` and `linux/arm64` platforms to a zstd:chunked OCI layout
  (all other architectures and operating systems are dropped; Windows variants
  carry multi-GB layers). Layer-format verification follows, then `pack.sh`
  level 12 (the blobs are already compressed) to a `-oci.tar.zst` asset plus a
  `release-info.env` provenance file. Takes an `OCI_WORK` work dir.
  The source tag is inspected once, then config reads and copies use that
  manifest's immutable digest so provenance and payload cannot diverge when
  an upstream tag moves.
- `k3s-mirror.sh <version>` — verbatim mirror of the k3s node binaries, zstd
  airgap tarballs, `k3s-images.txt`, and `install.sh`; binaries/airgap are
  verified against upstream `sha256sum-<arch>.txt` and everything else against
  GitHub asset digests. Takes `K3S_WORK` and `GH_TOKEN`.
- k3s-system images — `check.sh` resolves each built k3s version's image list
  from its own `k3s-images.txt` (minus the components the deployment
  disables) into the `k3s_system_images_matrix`; `build-k3s-system` runs
  `oci-mirror.sh` per (version, image) cell and `release-k3s-system` merges a
  version's cells into one `k3s-system/v<version>` release.
- `stacks.txt` — per-cloud Kubernetes targets: `<stack> k8s <minor>` per
  line. `check.sh` resolves each cloud's deployed set (the newest k3s patch
  of the target minor plus every component in `oci-images.txt` through its
  source and k8s rule), stepping the cloud down one minor whenever a coupled
  component cannot supply it. The resolved sets seed the build matrices and
  are published as a content-addressed `stacks/v<hash>` release whose
  `stacks.txt` asset lists `<stack> <product> <version-or-tag>` rows for
  consumers.
- `flatcar-mirror.sh <version> <arch> <upstream-file> <kind>` — verbatim
  mirror of one release artifact, verified against the upstream `.DIGESTS`
  sha512 sidecar. The artifact set is the `build-flatcar` matrix in
  `release.yml` (GCE is amd64-only: upstream ships no arm64 GCE image).
  Takes `FLATCAR_WORK`, `FLATCAR_CHANNEL` (default `stable`).
- `flatcar-zfs-sysext-build.sh <flatcar> <zfs>` — OpenZFS compiled against the
  target Flatcar kernel inside that release's developer container
  (`systemd-nspawn`), packed as a squashfs `.raw` sysext with the
  `VERSION_ID=<flatcar>` merge gate. Same-arch only. Takes
  `FLATCAR_ZFS_PLATFORM`, `FLATCAR_ZFS_WORK`, `FLATCAR_CHANNEL`, `GH_TOKEN`.
- `ci-tools.txt` — tracked tools: `<name> <gh-repo> <x64-url> <arm64-url>
  <mode>` per line. `{tag}`/`{ver}` expand in the URLs; `mode` is `bin` (bare
  binary), `tarbin:<member>` (one binary out of an archive), or `tardir`
  (whole archive to `opt/<name>`). The version source is `<gh-repo>`'s latest
  GitHub release, except `nodejs/node`, which resolves to the newest LTS point
  release from nodejs.org's `dist/index.json` (its GitHub latest is the
  Current line) — see `tool_latest` in `check.sh`.
- `tool-repack.sh <name> <tag>` — fetch + verify + repack one ci-tools.txt row
  into `linux-x64`/`linux-arm64` tar.zst assets plus `release-info.env`.
  GitHub-hosted assets verify via the asset digest; other hosts via the
  `.sha256`/`.sha256sum` sidecar or a per-directory
  `SHASUMS256.txt`/`sha256sums.txt` (nodejs.org's convention). Takes
  `CI_TOOLS_WORK`, `GH_TOKEN`.
- `pulumi-plugins.txt` — tracked Pulumi resource provider binaries:
  `<name> <gh-repo>` per line. The version source is the repo's latest GitHub
  release; `check.sh` emits a per-(provider, platform) build matrix for the
  missing releases. Verified against the upstream GitHub asset digest.
- `pulumi-plugin-repack.sh <name> <version>` — fetch, verify, and repack one
  provider's upstream tarball for `PULUMI_PLUGIN_PLATFORM`
  (`linux-x64`|`linux-arm64`|`darwin-arm64`) into
  `pulumi-plugin-<name>-<version>-<platform>.tar.zst`, staging
  `pulumi-resource-<name>` at `usr/local/bin/`. Takes `PULUMI_PLUGIN_WORK`,
  `GH_TOKEN`.
- `openjdk-repack.sh <version> <platform> <url> <sha256> <checksum-url>` —
  download one Temurin bundle, verify the sha256 from the Adoptium API
  response and the upstream `.sha256.txt` sidecar the checksum link points
  at, restage the JDK home as `home/` (flattening the macOS `Contents/Home`
  nesting), and pack a tar.zst.
  `check.sh` resolves the version plus per-platform URL + sha256 + sidecar
  link from the Adoptium v3 API (the newest GA feature release published for
  all platforms; a `version` input must exist on Adoptium for all
  platforms). Takes `OPENJDK_WORK`.
- `chrome-for-testing.txt` — pinned CfT versions to mirror, one per line.
  Consumer-declared pins, not upstream latest: update the list when a pin
  moves, and delete lines whose pins were dropped.
- `chrome-for-testing-repack.sh <cft-version>` — fetch the CfT `chrome` zip for
  `CFT_PLATFORM`, restage under `chrome-for-testing/<version>/<upstream-platform>/`,
  smoke-test `chrome --version`, pack a tar.zst. Exits 3 when upstream never
  shipped that platform at that version, so the matrix leg is skipped. Upstream
  publishes no checksums; `release-info.env` records measured archive +
  executable sha256s for the release notes. Takes `CFT_WORK`, `CFT_PLATFORM`.
- `playwright-browsers-repack.sh <playwright-version>` — run playwright's own
  installer (`install --only-shell chromium webkit`) on the native runner so
  the archive carries the canonical `ms-playwright/` layout and
  `INSTALLATION_COMPLETE` markers; smoke-tests the headless shell. Upstream
  publishes no browser checksums, so the installer's validation is the
  upstream check. Linux legs must build on ubuntu-26.04 runners (the packed
  WebKit is distro-versioned). Takes `PW_BROWSERS_WORK`, `PW_BROWSERS_PLATFORM`.
- `playwright-deps-repack.sh <playwright-version>` — record playwright's
  `install-deps chromium webkit` request with `--dry-run`, then re-resolve it
  against an empty dpkg status so apt expands the full runtime closure
  (including packages the runner already has) and picks one provider per
  virtual dependency; download every non-base package at the resolved version;
  consumers `dpkg -i` the result with no apt traffic. The base set
  (essential/protected and priority required/important/standard) is left to
  the same-release ubuntu image so the bundle never replaces core system
  packages. The platform token carries the distro (`ubuntu-26.04-x64`)
  because the deb set only fits that release. Takes `PW_DEPS_WORK`,
  `PW_DEPS_PLATFORM`.
- `<product>-build.sh <version>...` — build, smoke-test, and pack one product.
  The mirrors use `*-repack.sh` instead (`openjdk-repack.sh`,
  `mysql-repack.sh`, `sqlite-vec-repack.sh`, `llama-embedding-repack.sh`,
  `playwright-browsers-repack.sh`):
  they verify upstream checksums where published and re-archive rather than
  compile. sqlite-vec, llama-embedding, and playwright-browsers repack on each
  target's native runner so their smoke tests (loading `vec0`, running
  `llama-cli`, running the headless shell) exercise the packaged binaries.
  Multi-component products take one arg per component (postgres 4, valkey 2,
  libgit2 2). Each takes a `*_PLATFORM` env (e.g. `linux-x64`) and a `*_WORK`
  work dir.
- `pack.sh <dir> <out.tar.zst> <entry> [zstd-level]` — tar.zst + sha256
  sidecar; level defaults to 22 (max), already-compressed payloads pass a
  low level. Packing fails when an ELF file needs a newer system than
  `GLIBC_FLOOR` (see [Linux compatibility floors](#linux-compatibility-floors)).
- `publish-release.sh <tag> <title> <assets-dir>` — SHA256SUMS + release
  publish (notes on stdin). Every regular file in the assets dir ships, so
  mirrors can publish upstream artifacts verbatim; sidecars (`upstream-*`,
  `*.sha256`, `release-info.env`) are stripped before upload.
- `prune-releases.sh` — keep-45 retention (`KEEP_RELEASES`).
- `runner-tune.sh <apt|discard|writeback>...` — speed settings for disposable
  GitHub-hosted Linux runners; a no-op anywhere else. `apt` skips translation
  downloads, `discard` remounts `/` with `nodiscard`, and `writeback` raises the
  kernel's dirty-page limits. Use `writeback` only for jobs that write large
  files quickly and have memory to spare (currently the sysext build).
- `lib.sh` — shared helpers (`fetch`, `fetch_flatcar`, `sha256_of`,
  `sha512_of`, `ensure_cmds`, `setup_linux_toolchain`, `verify_extract`).
  Sourced, never executed.

## Linux compatibility floors

Builds run on Ubuntu 26.04, which can silently raise the glibc a binary needs.
`pack.sh` reads each ELF file's version requirements (glibc, loader feature
markers, libstdc++) and refuses to pack above the floor:

| Floor | Products | Why |
| --- | --- | --- |
| 2.39 | everything else (default) | Ubuntu 24.04 (`ubuntu-slim`), the oldest runner consumers use |
| 2.43 | postgres, playwright-browsers | Tied to 26.04 system libraries |

Set `GLIBC_FLOOR` on the `pack.sh` call to use a floor other than the default.
Bun and MySQL build on Ubuntu 24.04 runners because the host decides what they
need: Bun's compiled code, and the libraries copied into the MySQL archive.
The check needs `readelf` or
`llvm-readelf`; a macOS host without either skips it. A floor applies to assets
packed from then on, so force a rebuild to replace an existing release.

## Local development

Run the version check locally:

```sh
GH_TOKEN=$(gh auth token) GITHUB_REPOSITORY=teamoffy/tmfy-ci-releases \
  GITHUB_OUTPUT=/tmp/out sh scripts/check.sh
```

What runs where:

The supported target set is `linux-x64`, `linux-arm64`, and `darwin-arm64`;
products publish only their documented subset. Bun uses upstream's
`linux-aarch64` and `darwin-aarch64` names. Except for the four library
cross-builds below, source builders, browser repackers and Linux service
repackers require a matching host. Playwright's dependency bundle also checks the host
Ubuntu version against its asset label. Cross-platform archive-only repacks
(OpenJDK, CI tools, and Pulumi plugins) may run on a different host.

- **Published macOS targets** — aws-lc, zlib-ng, zstd and sqlite cross-compile
  on Ubuntu ARM64. Bun source builds run on three matching native
  runners, with LLVM LLD on macOS (see below); sqlite-vec and llama-embedding
  repack upstream's binaries on each platform's native runner so their smoke
  tests load `vec0` and run `llama-cli`. playwright-browsers runs playwright's
  installer on each platform's native runner (a Linux leg must be ubuntu-26.04
  — the WebKit build is distro-versioned) and smoke-tests the packed headless
  shell. chrome-for-testing repacks upstream's CfT `chrome` zip on each
  platform's native runner and runs the packed binary (`--version`); its
  versions come from `chrome-for-testing.txt` pins, not upstream latest.
  OpenJDK repacks the resolved Temurin
  bundles on the Linux runner for all three platforms — the repack is
  platform-independent, and its post-pack check re-extracts `home/bin/java`
  rather than executing the JDK. The `pulumi-plugin-*` repack is
  platform-independent too: it verifies and re-archives upstream's per-platform
  tarballs on the Linux runner.
- **Published Linux-only targets** — postgres, mysql, valkey, clickhouse,
  pebble, typesense, libgit2, flatcar-zfs-sysext, and playwright-deps. The
  first six and the sysext build reject non-Linux hosts; playwright-deps is
  Linux-only and distro-bound (its captured `.deb` closure only fits the
  ubuntu release it was built on). The sysext build additionally needs
  `systemd-nspawn`/`squashfs-tools`/`kmod` (installed via apt) and must run on
  the same architecture it targets — a kernel module is not cross-built. The
  libgit2 script also has a macOS build path for local testing, but the release
  workflow currently publishes only its Linux targets.
- **Mirrors** — k3s, flatcar, and the ci-tools repacks fetch+verify upstream
  artifacts; `flatcar-mirror.sh` pulls ~4 GB of images per run and the sysext
  build ~1 GB plus a full kernel-module compile, so local runs are slower than
  the binary repacks.

### Darwin library builds

The four library recipes select cross-compilation for `darwin-arm64` on
Linux ARM64. A Mac still selects a native build. Other mismatched targets
fail before downloading anything. For example, on Ubuntu 26.04 ARM64
with sudo access, run

```sh
ZSTD_PLATFORM=darwin-arm64 ZSTD_WORK="$PWD/.zstd-work" sh scripts/zstd-build.sh 1.6.0
```

Clang 21 uses the SHA-256-pinned [OSXCross Open SDK 26.5](https://github.com/tpoechtrager/osxcross-open-sdk/tree/c5f472a).
This sysroot has [documented sources](https://github.com/tpoechtrager/osxcross-open-sdk/blob/c5f472a/docs/SOURCES.md)
and per-component licenses. No proprietary SDK download or Apple terms
acceptance is involved. Bun still requires `libicucore` and
`CoreFoundation/CFFileDescriptor.h`, both absent in this Open SDK.

The Linux mold binary selects its Mach-O backend through `ld64.mold`.
Clang passes both the deployment floor and SDK version with
`-mlinker-version=705`. CMake sets final dylib paths at link time to
preserve signatures. Use LLVM ar for Darwin archives. GNU ar can produce
a symbol index that Apple's linker cannot read even with Mach-O members.

Before packing and after extraction, the Linux build links C consumers
and inspects the packaged libraries and programs. It checks ARM64, macOS
13.0, SDK 26.5, signature records, install names, local dependencies and
archive indexes. PR checks exercise AWS-LC and Zstd on Ubuntu.
An independent [weekly Mac job](.github/workflows/darwin-verify.yml) checks
the latest published archive of each product against its SHA256SUMS,
runs strict signature verification and executes the consumers. This job
also supports manual dispatch. Its result does not block or roll back
releases. To verify a trusted local archive on Apple Silicon, run

```sh
sh scripts/verify-darwin-release.sh zstd 1.6.0 .zstd-work/out/zstd-1.6.0-darwin-arm64.tar.zst
```

### Local checks

```sh
shellcheck scripts/*.sh && actionlint
python3 scripts/platform-test.py
python3 scripts/release-test.py
sh scripts/bun-source-test.sh
bun test scripts/bun-source-mach-metadata.test.ts
```

(`ubuntu-26.04*` runner labels are registered in `.github/actionlint.yaml`
until actionlint's runner database catches up.)

The native libraries, PostgreSQL, OpenZFS user space, and Valkey's Rust Bloom module use
[mold 3.1.0](https://github.com/rui314/mold/releases/tag/v3.1.0).
Linux needs the newer linker for GCC 16's `libatomic_asneeded.so` scripts.
The release adds beta Mach-O support, which the arm64 macOS recipes use
through Clang's `-fuse-ld=mold` option. `scripts/lib.sh` verifies each
platform's archive SHA256 before caching the linker. The release also adds
beta Windows x64 support. This repository has no Windows build targets.

Library packaging configures the final `/opt/<product>` install prefix and
uses `DESTDIR` for staging. Exported `.pc` and CMake files are checked for
temporary build paths before packing. libgit2 uses a build-only pkg-config
view for bundled libssh2 and keeps shared-library dependencies private in
older upstream CMake exports.

The ZFS build uses mold for user-space binaries and Flatcar's Kbuild linker
for kernel modules. The extension indexes the matching Flatcar base modules
together with ZFS inside the developer container. It verifies that base module
entries survive and that `modprobe --show-depends` resolves ZFS, then ships the
combined indexes without duplicating base kernel modules. The offline test uses fixtures;
booting the target Flatcar release and checking coexistence with other kernel
module extensions remain necessary integration checks. Another extension's
indexes can still override these files according to sysext overlay ordering.


## Bun source builds

Bun is built natively from source. `check.sh` resolves the latest stable
GitHub release with the scheduled 12-hour bake-in window. No branch tip,
`master`, or `canary` tag is used implicitly. Stable sources must support
trimmable builds and apply the reviewed CLI patch cleanly; unsupported
releases fail clearly rather than publishing an untrimmed binary or secretly
switching to development. Review and update the patch when upstream changes.

For a development source, explicitly dispatch:

```sh
gh workflow run release.yml -f product=bun \
  -f bun_development_commit=9749a871ac9f4fec0bc51eea60116890314e5e37 \
  -f bun_remove=aot,lint,fmt
```

This command triggers CI and publication; reviewing/downloading this patch
alone does neither. The development input is accepted only for manual
`product=bun` dispatches. `version` still identifies the stable release selected
by the normal resolver; the explicit development SHA replaces its source ref.
An empty development input means `bun-v<version>`, including when `version` is
omitted and the latest stable version is resolved. Supported removals are any
comma-separated subset of `aot,lint,fmt,bundler`, or `none`. Names are validated,
deduplicated and put in canonical order. Removing SQLite, package management,
the interpreter, or the transpiler is not supported by this recipe.

The default removals are `aot,lint,fmt`. That standard build of a stable release
publishes `bun/v<version>` with `bun-<version>-<platform>` assets, the names
consumers install. The bundler stays in it because consumers bundle during
`bun install` and deploys. Everything else uses a separate namespace:

- Stable, other removals: `bun-custom/v<version>-<canonical-removal-profile>-r3`
- Development: `bun-custom/dev-<full-commit>-<canonical-removal-profile>-r3`

The profile is part of the tag, so different removals do not overwrite each
other. The `r3` suffix is a recipe revision; bump it when changing source patches
or packaging behavior. A changed recipe does not rebuild an existing
`bun/v<version>` release; force it with `product=bun`. `bun-custom/` releases are
not pruned by `prune-releases.sh`.

### Native build and installation

The workflow builds and tests on three matching native runners:

- Linux x64: `ubuntu-24.04`.
- Linux ARM64: `ubuntu-24.04-arm`.
- macOS ARM64: `macos-26`.

The bundled source patch adds explicit `--macos-lld=on` support while preserving
native `xcrun` SDK discovery. macOS builds pass that flag and
`--osx-deployment-target=13.0` for the release link. Bun uses LLVM LLD on
Linux and macOS because mold 3.1.0 rejects Linux trimming's
`--save-temps=prelink` and the macOS release link's `--icf=safe`.
The macOS toolchain installs the official Homebrew LLVM and separate LLD
formulas, preferring `@23` when available and validating both installed versions
as 23.1.x. Bootstrap combines their tools in a local tool directory without
changing the Homebrew installations. The SDK comes from the native Mac
runner's existing Xcode installation. This recipe does not fetch an Apple SDK,
accept Apple terms, or build macOS on Linux. Host/target mismatches fail before
compilation. No x64 baseline, musl or Windows build is implied.

Native Linux and macOS checks are mandatory release gates; existing stock
mirror binaries are never substituted for source-built targets. Source
compilation is heavy: it downloads LLVM/Rust/WebKit and native dependencies. CI
uses two compile/link jobs on Linux and one on macOS, with a three-hour timeout
per platform (upstream Bun allows one hour per build on larger build agents).
Hosted runner disk, memory and time limits may still require a larger native
runner. All three platform builds
must pass before release publication; an untested platform is never marked
as verified based on a Linux test.

`bun-source-build.sh <version> prepare` fetches the exact source tag or explicit
commit, checks trimmable support and cleanly applies
`scripts/patches/bun-runtime-cli.patch`. It records the tracked source diff and
requires the same diff before and after native compilation. Changing or removing
the applied patch fails the build; untracked generated outputs are allowed.
`bun-source-bootstrap.sh` prepares the
native toolchain and writes `$BUN_WORK/toolchain.env`. It installs the
dated Rust nightly from the prepared source's `rust-toolchain.toml` with
`rust-src` for Bun's standard library build. The build phase then runs the upstream
release build with `--trimmable=on` and explicit `--canary=on` for development
or `--canary=off` for stable. CI checkout SHA variables are cleared for the build
so `GIT_SHA` describes Bun, not this recipe repository. The new executable must
report that exact source commit via `Bun.revision` before trimming. The recipe
runs five focused upstream test files with that freshly built full executable
before trimming: `build-cli-config-flags`, `macos-cross-config`,
`build-trimmable-config`, `compile-trim-runtime-refused-options` and the
macOS FFI `mh-execute-header` regression. On native
Mac runners the real Mac-specific configuration tests run rather than skip.
Any failure stops packaging. It then uses that executable to compile
a guarded placeholder with `allow: ["cli", "spawn"]` and the requested removals, and packages the
trimmed native executable as `bun-<platform>/bun`. An invalid trim-feature probe
must fail, detecting runtimes that silently ignore the trim option.

The source patch recognizes only an explicit embedded
`--bun-custom-reusable-runtime-v1` marker before compiled application startup
and enters the native runtime CLI. Ordinary compiled programs are unchanged.
The marker also narrows runtime-code requirements to interpreter/transpiler
without bypassing each removed API's own guard. Both baseline and requested
trim builds embed that marker. There is no JavaScript re-exec fallback, shell
launcher or user environment requirement: `bun` is the actual native ELF/Mach-O executable,
including when reached through a symlink or launched as `process.execPath`.

Smoke tests run against both the staged and re-extracted binary: symlink
invocation, clean-environment subprocesses and inherited/clean-environment fork
IPC, Worker messages and actual `--hot` file-edit reruns with bounded waits and
process cleanup, a 200,000-call arithmetic hot loop, plain `Bun.serve` with local fetch, a `bun:test` assertion, normal JS,
TypeScript, in-memory SQLite create/insert/query, offline local-file dependency
installation and package scripts. Each selected removed command must fail with
a feature-unavailable diagnostic. An AOT CLI rejection alone could be caused by
bundler removal, so the recipe also reads the executable's embedded feature
metadata using the exact source's own feature model and reader. It builds a
no-removal baseline and requires the final removed indices to equal that
baseline plus the requested groups (and, when `aot` is removed, the
`compiled-code` runtime-operation features). JIT, interpreter, transpiler, package
manager, both SQLite features, hot reload and process.execve must be retained.
`spawn` is explicitly allowed to preserve `--watch`/`--hot` and subprocesses;
`InternalForTesting` is removed when the selected bundler group includes it.
Provenance JSON records the source reference,
full commit, source-patch SHA-256, runtime version/revision, feature list and
binary sizes, actual embedded feature metadata, host glibc and the highest
GLIBC symbol version required by Linux ELF binaries. macOS provenance instead
records Mach-O architecture/deployment target/SDK version and verifies the
final trimmed binary still declares macOS 13.0.0 and an 18 MiB `LC_MAIN` stack. Native identity and
signature policy are checked before packaging and after re-extraction: ARM64 macOS requires a valid signature. Packaged macOS smoke also compiles and loads a
tiny dylib referencing `_mh_execute_header`, checking both retained FFI and the
LLD export-trie regression. Each platform's provenance is stamped only
after its smoke suite passes. Release assembly requires all three native passes
and matching source/patch/profile identity. Provenance is embedded and uploaded
per platform. Archive checksums
are produced through the existing `pack.sh` and `publish-release.sh` flow.

Local use (downloads and compiles source, but does not publish):

```sh
export BUN_WORK="$PWD/.bun-source-work"
export BUN_REMOVE=aot,lint,fmt
sh scripts/bun-source-build.sh 1.5.0 prepare
# Native macOS: install LLVM 23.1.x and archive prerequisites as in release.yml;
# Xcode and its SDK must already be installed and selected with xcode-select.
sh scripts/bun-source-bootstrap.sh
sh scripts/bun-source-build.sh 1.5.0 build
```

`BUN_BUILD_JOBS` controls native compilation parallelism (default two).
`BUN_CUSTOM_LINK_JOBS` separately limits Linux LLD threads and ThinLTO jobs;
it defaults to `BUN_BUILD_JOBS` and is recorded in provenance. The patched
upstream linker flags apply both `--threads` and `--thinlto-jobs` where supported. This bounds
concurrency, not total memory: the final link can still require substantial RAM
and hosted runner limits may require a larger native runner. `BUN_BOOTSTRAP_BUN`
selects the bootstrap runtime; `BUN_SOURCE_BUN` overrides the expected newly
built binary path for a different upstream output layout. Neither skips native
compilation. Use a fresh `BUN_WORK` for another source reference. Run offline
recipe checks with `sh scripts/bun-source-test.sh`.


### Linux runtime compatibility

This recipe builds against the 24.04 runner's own headers and libraries, so the
binary supports glibc 2.39 and newer. It does not provision upstream's older
glibc sysroot, and so does not match the official release's older Linux support.

The packaged provenance records `hostGlibc`, all `glibcSymbolVersions`, and
`highestRequiredGlibcSymbolVersion` measured with readelf. That highest symbol
version is a necessary libc requirement, not proof of compatibility with every
distribution providing it. Runtime smoke tests cover the native build host only,
so validate an older deployment image separately.
