# CI Releases

Prebuilt dependencies for CI pipelines, published as GitHub release assets.
[`release.yml`](.github/workflows/release.yml) runs every 2nd day (06:17 UTC),
checks each product's upstream for a new version, and builds, smoke-tests, and
publishes anything not yet released here. Scheduled runs only pick up releases
at least
12 hours old — a pulled or compromised upstream release usually disappears
inside that window — while `workflow_dispatch` runs bypass it. Only `main` may
publish; a dispatch on any other branch runs no jobs. A dispatched `product`
builds only that product by default
(`force_only=true`); set `force_only=false` when a forced release needs
another product rebuilt in the same run. Product jobs run in parallel, and a
failed target does not cancel the other targets in its matrix. The newest 45
releases per product are kept.

## Products

Supported targets are Linux x64, Linux arm64, and macOS arm64 (Apple Silicon).
Each product publishes the subset listed below; Intel macOS, Windows, 32-bit
targets, and other Linux architectures are outside this mirror's scope.
Bun retains upstream's `aarch64` spelling in asset names and archive roots.

| Product | Tracks | Targets | Installs to |
|---|---|---|---|
| aws-lc | [aws/aws-lc](https://github.com/aws/aws-lc) | linux-x64, linux-arm64, darwin-arm64 | `/opt/aws-lc` |
| bun | [oven-sh/bun](https://github.com/oven-sh/bun) custom source build | linux-x64, linux-aarch64, darwin-aarch64 | `bun-<platform>/` |
| openjdk | [Eclipse Temurin (Adoptium)](https://adoptium.net/) GA builds via the v3 API | linux-x64, linux-arm64, darwin-arm64 | `home/` (the JDK home) |
| zlib-ng | [zlib-ng/zlib-ng](https://github.com/zlib-ng/zlib-ng) | linux-x64, linux-arm64, darwin-arm64 | `/opt/zlib-ng` |
| postgres | PostgreSQL (latest within addon compatibility) + timescaledb + pgvector + [PGSTY vchord](https://github.com/pgsty/vchord) | linux-x64, linux-arm64 | `/opt/postgresql` |
| mysql | [MySQL](https://github.com/mysql/mysql-server) latest LTS "Linux - Generic" repack | linux-x64, linux-arm64 | `/opt/mysql` |
| valkey | [valkey](https://github.com/valkey-io/valkey) + valkey-bloom | linux-x64, linux-arm64 | `/opt/valkey` |
| clickhouse | [ClickHouse](https://github.com/ClickHouse/ClickHouse) LTS tags | linux-x64, linux-arm64 | `/opt/clickhouse` |
| pebble | [letsencrypt/pebble](https://github.com/letsencrypt/pebble) | linux-x64, linux-arm64 | `/opt/pebble` |
| typesense | [typesense](https://github.com/typesense/typesense) | linux-x64, linux-arm64 | `/opt/typesense` |
| zstd | [facebook/zstd](https://github.com/facebook/zstd) | linux-x64, linux-arm64, darwin-arm64 | `/opt/zstd` |
| libgit2 | [libgit2](https://github.com/libgit2/libgit2) + [libssh2](https://github.com/libssh2/libssh2) | linux-x64, linux-arm64 | `/opt/libgit2` |
| sqlite-vec | [photostructure/sqlite-vec](https://github.com/photostructure/sqlite-vec) (npm) | linux-x64, linux-arm64, darwin-arm64 | `/opt/sqlite-vec` |
| sqlite | [SQLite](https://sqlite.org/) stable release tags | linux-x64, linux-arm64, darwin-arm64 | `/opt/sqlite` |
| playwright-browsers | [microsoft/playwright](https://github.com/microsoft/playwright) browser builds (Chromium headless shell, WebKit, FFmpeg) | linux-x64, linux-arm64 (ubuntu-26.04 WebKit), darwin-arm64 | `ms-playwright/` cache tree |
| playwright-deps | [microsoft/playwright](https://github.com/microsoft/playwright) — the full non-base apt dependency closure `install-deps` resolves | ubuntu-26.04-x64, ubuntu-26.04-arm64 | extracted `debs/` for `dpkg -i` |
| chrome-for-testing | [Chrome for Testing](https://googlechromelabs.github.io/chrome-for-testing/) `chrome` builds at consumer-pinned versions | linux-x64, linux-arm64, darwin-arm64 | `chrome-for-testing/<ver>/<upstream-platform>/` under a browser cache root |
| llama-embedding | [ggml-org/llama.cpp](https://github.com/ggml-org/llama.cpp) `vX.Y.Z` releases + [embeddinggemma-300M-GGUF](https://huggingface.co/ggml-org/embeddinggemma-300M-GGUF) | linux-x64, linux-arm64, darwin-arm64 | `/opt/llama-embedding` |
| k3s | [k3s-io/k3s](https://github.com/k3s-io/k3s) | verbatim upstream files, not tar.zst | — |
| k3s-system | k3s release's `k3s-images.txt` | per-image OCI `.tar.zst` assets | — |
| flatcar | [Flatcar stable channel](https://www.flatcar.org/releases/) | verbatim upstream files, amd64 + arm64 | — |
| flatcar-zfs-sysext | Flatcar stable + [openzfs/zfs](https://github.com/openzfs/zfs) | squashfs `.raw`, amd64 + arm64 | `/etc/extensions` |
| ci-tools | see [`ci-tools.txt`](scripts/ci-tools.txt) | linux-x64, linux-arm64 | `usr/local/bin`, `opt/` |
| `pulumi-plugin-<name>` | Pulumi resource providers in [`pulumi-plugins.txt`](scripts/pulumi-plugins.txt) (latest release of each) | linux-x64, linux-arm64, darwin-arm64 | `usr/local/bin` |

Version tracking:

- **postgres** is a four-component combo (`<pg>-timescale<ts>-pgvector<vec>-vchord<vc>`),
  with VectorChord tracked from [pgsty/vchord](https://github.com/pgsty/vchord).
  Addons resolve first and bound PostgreSQL: timescaledb's
  `.github/ci_settings.py` supplies per-major `EARLIEST`/`LATEST` bounds,
  pgvector's README supplies its minimum major, and VectorChord's release
  assets must include both Linux architecture zips for the PG major. The
  newest PostgreSQL release inside that shared range wins, so an addon's
  maximum major or minor holds the server back (for example, timescaledb
  2.32.0 caps PG 18 at 18.6 until 2.32.1+ supports 18.7) instead of always
  taking latest. A forced `pg/ts/vec/vchord` version bypasses this resolution.
  **valkey** is `<server>-bloom<bloom>`; **libgit2** is `<libgit2>-libssh2-<ssh2>`
  (the bundled SSH provider).
- valkey and pgvector publish no binary GitHub releases, so their git tags are
  tracked; clickhouse tracks LTS tags.
- **flatcar** and **flatcar-zfs-sysext** track the Flatcar *stable channel's*
  current release (`amd64-usr/current/version.txt`), not a GitHub repo —
  Flatcar has no releases API. The sysext version is the combo
  `<flatcar>-zfs<zfs>`.
- **openjdk** tracks the newest GA feature release on Adoptium (the v3 API's
  `most_recent_feature_release` — 27 today, a non-LTS line; whatever is
  newest wins regardless of LTS status). `feature_releases/<f>/ga` supplies
  each platform's download URL + sha256 at check time, and the release
  version is the JDK semver (`27.0.0`, `27.0.1`, …). While the API is
  unavailable, runs skip openjdk with a workflow warning and release everything
  else; a forced openjdk run fails.
- **mysql** tracks the latest LTS line, not the Innovation stream: Oracle's
  apt repo names its LTS components `mysql-<line>-lts`, so the highest is
  the current LTS series (9.7 today); within it, the newest git tag whose
  generic tarball is actually published wins — the CDN can lag the tag.

## macOS library builds

AWS-LC, zlib-ng, Zstd and SQLite for Apple Silicon target macOS 13 or newer.
The release workflow cross-compiles them on Ubuntu ARM64 using Clang 21,
mold 3.1.0 and the [OSXCross Open SDK](https://github.com/tpoechtrager/osxcross-open-sdk).
Linux checks the packaged Mach-O files and links test consumers before
publication. [Native verification](.github/workflows/darwin-verify.yml)
runs separately each week on a Mac against the latest published versions.
See the [build and verification instructions](CONTRIBUTING.md#darwin-library-builds).

## CPU compatibility

Source-built userland libraries and Valkey's bloom module use an architectural
baseline rather than the build runner's CPU: `x86-64-v3+pclmul+aes` on Linux
x64, `armv8-a` on Linux arm64, and `apple-m1` on macOS arm64. The macOS baseline
requires an Apple M1 or newer processor. Release optimization remains enabled.
AWS-LC, zlib-ng, zstd, and pgvector retain their runtime-selected accelerated
implementations; instructions above the baseline belong in CPU-dispatched
paths, not unconditional code. PostgreSQL explicitly overrides pgvector's
upstream `-march=native` default. The Rust bloom module uses the `x86-64-v3`
Rust target CPU with `+pclmulqdq,+aes` on Linux x64, or `generic`/`apple-m1`
elsewhere. `BUILD-INFO.txt` records the baseline and C/C++ flags.

The Linux x64 baseline requires x86-64-v3 (AVX2, FMA, BMI1/2, and related
features) plus PCLMUL and AES; older x86-64 CPUs without those features cannot
run these source-built x64 artifacts.

OpenZFS follows the target Flatcar developer container and kernel configuration.
Repacked binaries and OCI images retain upstream CPU requirements, not the
repack runner's CPU. Custom Bun uses its upstream source build CPU defaults;
the platform labels alone do not establish a lower instruction baseline.
Passing a smoke test on one runner does not prove a lower CPU baseline.

Run `sh scripts/cpu-baseline-test.sh` to check baseline selection, builder
wiring, runtime-dispatch settings, and compiler feature macros on the host.

## Mirrored node boot artifacts

Two products exist because every cluster node downloads them at boot:

- **k3s** — `k3s`/`k3s-arm64` binaries, `k3s-airgap-images-<arch>.tar.zst`,
  `k3s-images.txt`, and `install.sh`, byte-verbatim from
  [k3s-io/k3s](https://github.com/k3s-io/k3s). Binaries and airgap tarballs are
  verified against upstream `sha256sum-<arch>.txt` *and* their GitHub asset
  digests; `install.sh` is not a release asset upstream, so it is fetched from
  the tag's git tree with only its sha256 recorded in the notes. Airgap use:
  install the binary to `/usr/local/bin/k3s`, drop the airgap tarball into
  `/var/lib/rancher/k3s/agent/images/`, run `INSTALL_K3S_SKIP_DOWNLOAD=true
  sh install.sh`.
- **flatcar** — `flatcar-openstack-*` (UpCloud/Alibaba image imports),
  `flatcar-gce-*` (GCE import — amd64 only, upstream ships no arm64 GCE
  image), `flatcar-dev-container-*` (the kernel-matched build container),
  verified against upstream `.DIGESTS` sha512 sidecars. This is pin
  insurance: the channel CDN drops old versions while consumer pins keep
  referencing them.
- **flatcar-zfs-sysext** — OpenZFS built as a systemd-sysext squashfs image
  *inside the target Flatcar release's developer container*, so the module
  matches its kernel. Assets are `zfs-<zfs>-<flatcar>-<arch>.raw` — drop into
  `/etc/extensions` and run `systemd-sysext refresh`. The embedded,
  image-matched `extension-release.*` file pins `VERSION_ID=<flatcar>`, so a
  sysext only merges on the exact OS release it was built for.

## CI tools

`ci-tools.txt` drives verified mirrors of the public binaries and toolchains
the platform pins by sha256 (hadolint, osv-scanner, kubectl, helm, yq, pulumi,
aliyun-cli, upctl, actions-runner, node, pgdog), plus `actionlint` for this
repo's own checks workflow. Each tool gets its own
`<name>/v<version>` release with `linux-x64`/`linux-arm64` tar.zst assets
staging `usr/local/bin/<tool>` or `opt/<name>/`. `node` tracks nodejs.org's
newest LTS point release — GitHub's latest is the Current line — and lands in
`opt/node/`. Downloads are checked against the GitHub asset digest, the
upstream `.sha256`/`.sha256sum` sidecar for non-GitHub hosts (kubectl, helm),
or a per-directory `SHASUMS256.txt` (nodejs.org). One release per tool means
each tracks its own latest independently; the whole set force-rebuilds via
`product=ci-tools`.

## Pulumi provider plugins

`pulumi-plugins.txt` lists the Pulumi resource provider binaries the deployments
use, one row per provider (`<name> <gh-repo>`). Each provider tracks its repo's
latest GitHub release. Each upstream release tarball
(`pulumi-resource-<name>-v<version>-<os>-<arch>.tar.gz`) is verified against its
GitHub asset digest and repacked as max-zstd (level 22) tar.zst for linux-x64,
linux-arm64, and darwin-arm64; the binary is staged at `usr/local/bin/`, so
extract at `/`. Releases are `pulumi-plugin-<name>/v<version>`. Several SDKs
share one provider plugin — the CRD extension SDKs all use `kubernetes` — so
they resolve to that single release.

## OCI image mirrors

`oci-<name>/v<version>` releases repack upstream platform images as **zstd:chunked**
OCI image layouts (`skopeo copy --all --dest-compress-format zstd:chunked
--dest-compress-level 19`), one `<product>-<version>-oci.tar.zst` asset per
image covering the upstream `linux/amd64` and `linux/arm64` variants that exist.
Other architectures, operating systems, and attestation entries are excluded;
images with no supported platform fail the build. The tracked set lives in
[`oci-images.txt`](scripts/oci-images.txt): DaemonSets, CSI sidecars, cloud
controllers, and upgrade images. Tags come from each row's source — an
upstream GitHub release, a version-sorted registry tag filter, or a
chart-pinned tag derived from another component — filtered to what is
actually pushed to the registry, since a release can precede (or skip)
registry promotion and the newest servable candidate wins. A row with no
derivable source can still pin a literal `pin:<tag>`; the check fails if a
pinned tag is unavailable. The `<k8s>` and `<scope>` columns feed the
per-cloud stacks resolution below.

Each k3s version also has a `k3s-system/v<k3s-version>` release. It mirrors
pause, coredns, local-path-provisioner, klipper-helm, and busybox as individual
`oci-<image>-<tag>-oci.tar.zst` assets. The verified `k3s-images.txt` from that
k3s release supplies the list; traefik, metrics-server, and klipper-lb are
skipped because the deployment disables them.

## Per-cloud stacks

[`stacks.txt`](scripts/stacks.txt) declares each cloud's target Kubernetes
version — `gcp k8s latest` (the newest k3s minor) or an explicit minor such
as `1.37` to hold it back — and nothing else. `check.sh` computes the
deployed set: the newest k3s patch of that minor plus every in-scope
component in [`oci-images.txt`](scripts/oci-images.txt), resolved through
that row's source and its `<k8s>` coupling rule. A component that cannot
supply the target minor drops the whole cloud one minor and resolution
retries, so a cloud never runs ahead of its slowest dependency and moves up
by itself as soon as that dependency catches up. Coupling today: `cilium`
(and its operator and envoy, which follow it) must list the minor in
cilium's documented e2e-tested Kubernetes set (prereleases included) —
cilium runs on every node,
so it gates upgrades; `gcp-ccm` and `alicloud-csi-plugin` must match the
minor; `oci-ccm` may trail by one. Everything else tracks latest and never
holds a cloud back. A `k3s` resolution carries the k3s files, the
k3s-system images, and `rancher/k3s-upgrade` at the same version.

The resolved sets seed the build matrices and are published as a
content-addressed `stacks/v<hash>` release whose `stacks.txt` asset carries
one `<cloud> <product> <version-or-tag>` row per deployed version — that is
what consumers read, not the declaration file. For Kubernetes-minor-coupled
GitHub release images, the resolver picks the newest servable patch that
matches the cloud's allowed minor(s), so registry promotion lag does not hold
back a compatible older patch in that minor. If no compatible image is
servable, or another required image cannot be mirrored, that cloud is held out
until a later run. An unchanged resolution republishes nothing.

`oci-images.txt` remains the mirror's tracked set (each image at upstream
latest) — the stacks resolution picks which of those versions each cloud
runs, so a lagging CCM holds its cloud on the previous minor while the mirror
still carries the newer images.

```sh
curl -fsSL --retry 3 -O "https://github.com/teamoffy/tmfy-ci-releases/releases/download/oci-cilium/v1.20.2/oci-cilium-1.20.2-oci.tar.zst"
tar --zstd -xf oci-cilium-1.20.2-oci.tar.zst
skopeo copy --all --preserve-digests oci:oci-cilium-1.20.2:v1.20.2 docker://<registry>/<repo>:v1.20.2
```

`--preserve-digests` keeps the zstd:chunked metadata. A containers/storage
client, such as Podman or CRI-O, can then use range requests and reuse existing
chunks when partial pulls are enabled. This is not the eStargz format used by
stargz-snapshotter. The destination registry must accept OCI manifests with
zstd layers; preserving digests prevents transparent recompression. The
extracted directory also works with OCI-layout consumers directly, including
an S3 registry sync or `skopeo copy oci:... oci-archive:...` for
`ctr images import`.

## Assets

Release tags are `<product>/v<version>`. Native-product assets are named
`<product>-<version>-<platform>.tar.zst` and use `tar | zstd --ultra -22`; OCI
asset names and layouts are described above. Every release ships
`SHA256SUMS.txt`. Compiled-product archives embed `BUILD-INFO.txt` with
upstream URLs, checksums, and the build recipe. Custom Bun archives include
the native binary and provenance JSON. OpenJDK repacks the upstream JDK home
as-is, the verbatim
mirrors (k3s, flatcar) ship upstream files untouched, the ci-tools and
pulumi-plugin repacks carry only their staged binaries, and OCI assets are
self-contained image layouts — none of those carries `BUILD-INFO.txt`; their
provenance is recorded in the release notes. `zstd` is
preinstalled on `ubuntu-24.04+` and `macos-15+` runners, so
`tar --zstd -xf` works out of the box.

## Usage

```yaml
- run: |
    curl -fsSL --retry 3 -O "https://github.com/teamoffy/tmfy-ci-releases/releases/download/zstd/v1.5.7/zstd-1.5.7-linux-arm64.tar.zst"
    sudo tar --zstd -xf zstd-1.5.7-linux-arm64.tar.zst -C /
    sudo ldconfig   # products with shared libs, Linux only
```

Map `${RUNNER_OS}`/`${RUNNER_ARCH}` to the platform suffixes in the table
(`linux-*`, `darwin-*`). Watch the 64-bit ARM spelling: bun follows upstream and
uses `aarch64`, every other product uses `arm64`.

Product notes:

- **aws-lc**, **zlib-ng**: shared libs — run `sudo ldconfig` on Linux. zlib-ng
  exposes the zlib-ng API (`zlib-ng.h`, `-lz-ng`); point builds at the prefix via
  pkg-config or `-I`/`-L`. aws-lc macOS dylibs use `/opt/aws-lc/lib` install names.
- **postgres**: server + timescaledb + pgvector + vchord + pgcrypto + pg_stat_statements.
  Cluster creation and setting
  `shared_preload_libraries=timescaledb,vchord,pg_stat_statements` are consumer-side.
  Run `CREATE EXTENSION pg_stat_statements` in each database that needs query
  statistics. VectorChord is PGSTY's AGPL-3.0-only community fork; its license is
  at `opt/postgresql/share/licenses/vchord/LICENSE`, and the release notes name the
  `pgsty/vchord` source tag.
- **mysql**: repack of Oracle's "Linux - Generic" binaries for CI test lanes —
  `opt/mysql/bin/{mysqld,mysql,mysqladmin}`, `lib/`, `share/`; the runtime deps
  the ubuntu images lack (libaio, libnuma, ncurses) are bundled into
  `lib/private/`, which the binaries' `$ORIGIN/../lib/private` RUNPATH covers.
  Datadir init (`--initialize-insecure`), users, and flags are consumer-side.
- **valkey**: bloom module at `/opt/valkey/modules/libvalkey_bloom.so`.
- **clickhouse**: binaries in `usr/bin`, config in `etc/clickhouse-server`.
- **pebble**: binaries in `bin/`, test config/certs in `test/`.
- **typesense**: single `typesense-server` binary.
- **zstd**, **libgit2**: prebuilt alternatives to installing the development
  packages with apt. Point consumers at the prefix with
  `-I/opt/<name>/include -L/opt/<name>/lib`,
  `PKG_CONFIG_PATH=/opt/<name>/lib/pkgconfig`, or CMake `ZSTD_ROOT` /
  `GIT2_ROOT`. libgit2 bundles libssh2.
- **bun**: custom native source build with selectable removal of `aot`, `lint`,
  `fmt`, and `bundler`; SQLite, package management and normal JS/TS remain.
  All three targets build and test on matching native runners. macOS uses LLVM
  `ld64.lld` with the runner's existing Xcode SDK and a macOS 13.0 deployment
  target. CI builds and tests all targets natively before publishing; no stock
  binary is substituted. The default resolves the latest stable release tag,
  never master. The standard build removes `aot`, `lint` and `fmt`, keeps the
  bundler and publishes `bun/v<version>` with `bun-<version>-<platform>` assets.
  Development commits and other removal profiles use
  `bun-custom/<source>-<profile>-r3`. Unsupported stable releases fail clearly,
  and development use requires an explicit exact commit. See
  [Bun source builds](CONTRIBUTING.md#bun-source-builds).
  Archives contain the actual native executable `bun-<platform>/bun`, plus
  license and provenance. Install that binary into `~/.bun/bin/bun`; there is
  no shell launcher or sibling runtime requirement. An explicit embedded marker
  enters the patched native runtime CLI. These are custom builds, not upstream zips.
- **openjdk**: repack of Adoptium Temurin JDK bundles resolved at check time
  (the newest GA feature release published for all platforms; download URL +
  sha256 come from the Adoptium v3 API). The archive root is `home/`, so
  extract at the destination (`tar --zstd -xf <asset> -C <dest>`) and use
  `<dest>/home` as `JAVA_HOME` (`<dest>/home/bin/java`); the macOS bundle's
  `Contents/Home` nesting is flattened to the same layout.
- **sqlite**: shared/static libraries, headers, and a dynamically linked
  `sqlite3` CLI. The amalgamation's `sqlite3.c` is checked against the release
  log's SHA3-256; `BUILD-INFO.txt` records the source archive's measured SHA256.
  FTS5, RTree, dbstat, column metadata, statement scan status, thread safety,
  and extension loading are enabled. The shared-library round trip and CLI
  version are tested on Linux during packaging and on macOS during native verification. Prepend
  `/opt/sqlite/bin` to `PATH` and select `/opt/sqlite/lib/libsqlite3.so`
  (`libsqlite3.dylib` on macOS) explicitly; system library files stay untouched.
- **sqlite-vec**: repack of PhotoStructure's loadable `vec0` extension at
  `opt/sqlite-vec/lib/vec0.so` (`vec0.dylib` on macOS). Verified against the
  versioned npm tarball's `dist.integrity` (SRI) and smoke-tested by loading
  the extension (`vec_version()`); consumers load it by absolute path, e.g.
  `sqlite3_load_extension` or a `*_SQLITE_VEC_EXTENSION`-style env var.
- **chrome-for-testing**: repack of upstream's CfT `chrome` zip, rooted at
  `chrome-for-testing/<version>/<upstream-platform>/` (upstream tokens:
  `linux64`, `linux-arm64`, `mac-arm64`) — the layout a managed-browser
  runtime resolves under its browser cache root. Pin-driven via
  `scripts/chrome-for-testing.txt`: consumers declare the versions they use
  and the executable digest they verify, so this does not track upstream
  latest. A version without an upstream `chrome-<platform>.zip` (linux-arm64
  before ~v154) ships a partial platform set. Upstream has no checksums, so
  the release's `SHA256SUMS.txt` is the pin and consumers re-verify the
  extracted binary against their compiled-in digest. Smoke-tested with
  `chrome --version`.
- **playwright-browsers**: the browser trees playwright's own installer
  produces (`install --only-shell chromium webkit`), packed as
  `ms-playwright/` including the `INSTALLATION_COMPLETE` markers. Extract into
  the cache parent (`~/.cache` on Linux, `~/Library/Caches` on macOS) and
  `playwright install` has nothing to download; the system libraries
  `install-deps` would fetch are the **playwright-deps** product. The
  linux legs build on ubuntu-26.04 runners, so the packed WebKit is the
  ubuntu-26.04 build. Smoke-tested by running the packed headless shell
  (`--version`).
- **playwright-deps**: the system libraries a playwright browser needs on
  Linux — captured by recording the `playwright install-deps chromium webkit`
  request with `--dry-run` and re-resolving it against an empty dpkg status,
  so apt expands the full runtime closure, including packages the builder
  image already had, and picks one provider per virtual dependency. Every
  package except the distro base set (essential/protected and priority
  required/important/standard) that every same-release ubuntu image carries is
  downloaded at the resolved version, so consumer image drift cannot
  under-cover it. The archive root is `debs/`; consumers extract and run
  `sudo dpkg -i debs/*.deb`, with no apt index or archive traffic at all.
  Asset names carry the distro (`ubuntu-26.04-x64`, `ubuntu-26.04-arm64`)
  because the deb set only fits the ubuntu release it was captured on —
  package names like `libasound2t64` differ across releases. The release
  version follows the playwright version so it publishes in lockstep with
  `playwright-browsers`.
- **llama-embedding**: llama.cpp's official per-platform binary tarball plus
  the pinned EmbeddingGemma GGUF — a semantic-search test fixture.
  `opt/llama-embedding/native/` holds the libraries and CLI tools;
  `opt/llama-embedding/models/` holds `embeddinggemma-300M-Q8_0.gguf`. The
  version is llama.cpp's release version (`llama-embedding/v0.5.0`) — upstream
  ships binaries only on the daily `bNNNN` prerelease tags, and each release's
  `nightly-tag.txt` names the blessed build the repack mirrors. The
  model is revision-pinned in the repack script and bumps via a forced rebuild.
  The archive includes the Gemma terms, prohibited-use policy, required notice,
  and modification notice. Smoke-tested by running `llama-cli --version`.

## Resolving the latest asset URL

Pin exact URLs where possible; to resolve the newest release for a product:

```sh
gh api --paginate repos/teamoffy/tmfy-ci-releases/releases --jq \
  '.[] | select(.tag_name | startswith("aws-lc/"))
   | .assets[] | select(.name | endswith("linux-arm64.tar.zst")) | .browser_download_url' |
  head -n 1
```

Releases come back newest first, so `head -n 1` wins. Paginating matters: with
this many product lines in one repo, a product that has not shipped in a while
can fall off the first page.

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md) for pipeline internals, the scripts,
local runs, and force-rebuilds.

## License

The scripts and workflow in this repository are MIT licensed (see
[LICENSE](LICENSE)). The release assets are third-party software and carry
their upstream licenses, which are neither granted nor altered here; each
release lists the relevant terms in its notes.
