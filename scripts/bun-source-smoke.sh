#!/bin/sh
# Exercise the packaged binary on its native target, including SQLite and PM.
set -eu
bun=${1:?usage: bun-source-smoke.sh <absolute bun binary> <remove list>}
remove=${2:?missing remove list}
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
PATH="$(dirname -- "$bun"):$PATH"; export PATH
work=$(mktemp -d "${TMPDIR:-/tmp}/bun-smoke.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
cd "$work"
"$bun" --version
mkdir -p 'symlink with spaces'
ln -s "$bun" 'symlink with spaces/bun'
[ "$(./'symlink with spaces/bun' -p '6 * 7')" = 42 ]
# Consumers install bunx as a symlink to the same executable.
ln -s "$bun" 'symlink with spaces/bunx'
[ "$(./'symlink with spaces/bunx' --version)" = "$("$bun" --version)" ]
"$bun" -e 'const r = Bun.spawnSync([process.execPath, "-p", "JSON.stringify(process.argv.slice(1))", "argument with spaces"], {env:{},stdout:"pipe",stderr:"pipe"}); if (r.exitCode !== 0 || !r.stdout.toString().includes("argument with spaces")) throw new Error("Clean-environment subprocess failed: " + r.stderr);'
"$bun" "$script_dir/bun-source-runtime-smoke.ts"
cat > retained.test.ts <<'TS'
import { expect, test } from "bun:test";
test("retained test runner", () => expect(6 * 7).toBe(42));
TS
"$bun" test ./retained.test.ts

if [ "$(uname -s)" = Darwin ]; then
	cat > mh-header-probe.c <<'C'
#include <mach-o/ldsyms.h>
__attribute__((visibility("default")))
const void* probe(void) { return (const void*)&_mh_execute_header; }
C
	cc -dynamiclib -o mh-header-probe.dylib mh-header-probe.c -undefined dynamic_lookup
	"$bun" -e 'const { dlopen } = require("bun:ffi"); const lib = dlopen("./mh-header-probe.dylib", {probe:{args:[],returns:"ptr"}}); try { const p = lib.symbols.probe(); if (p === null || p === 0) throw new Error("Mach-O header FFI export failed"); } finally { lib.close(); }'
fi

"$bun" -e 'if (6 * 7 !== 42) throw new Error("JS failed"); if (eval("21 * 2") !== 42 || new Function("return 42")() !== 42) throw new Error("Dynamic JS failed")'
[ "$("$bun" -p '6 * 7')" = 42 ]
"$bun" -e 'function hot(i) { return (i % 97) * 3 + 1; } let sum = 0; for (let i = 0; i < 200000; i++) sum += hot(i); if (sum !== 28998257) throw new Error("Hot-loop arithmetic failed: " + sum);'

cat > check.ts <<'TS'
import { Database } from "bun:sqlite";
const db = new Database(":memory:");
db.run("CREATE TABLE smoke (value INTEGER)");
db.run("INSERT INTO smoke VALUES (42)");
if (db.query("SELECT value FROM smoke").get().value !== 42) throw new Error("SQLite failed");
db.close();
const value: number = 42;
if (value !== 42) throw new Error("TypeScript failed");
console.log("JS/TypeScript/SQLite passed");
TS
"$bun" check.ts
mkdir local-dep
printf '{"name":"bun-local-smoke","version":"1.0.0","main":"index.js"}\n' > local-dep/package.json
printf 'module.exports = 42;\n' > local-dep/index.js
# File dependencies exercise install resolution and linking without a registry.
printf '{"name":"bun-smoke","scripts":{"check":"bun check.ts"},"dependencies":{"bun-local-smoke":"file:./local-dep"}}\n' > package.json
"$bun" install --ignore-scripts
"$bun" -e 'if (require("bun-local-smoke") !== 42) throw new Error("Package install failed")'
"$bun" run check
printf 'console.log("build probe");\n' > entry.js
# A nonzero exit alone is insufficient: require the removed-feature diagnostic.
expect_removed() {
	if "$bun" "$@" >removed.log 2>&1; then
		echo "Removed command unexpectedly succeeded: $*" >&2; exit 1
	fi
	grep -Ei "removed|disabled|not available|not included|unavailable|not supported|doesn't include|isn't available" removed.log >/dev/null || {
		cat removed.log >&2; echo "Missing removed-feature diagnostic: $*" >&2; exit 1
	}
}
case ",$remove," in *,bundler,*)
	expect_removed build entry.js --outfile=output.js
	"$bun" -e 'try { await Bun.build({entrypoints:["entry.js"]}); throw new Error("Bun.build unexpectedly available"); } catch (e) { if (e.code !== "ERR_FEATURE_REMOVED") throw e; }'
	;;
*)
	# Consumers bundle during `bun install` and deploys, so a retained bundler must work.
	"$bun" build entry.js --outfile=output.js
	"$bun" -e 'const r = await Bun.build({entrypoints:["entry.js"]}); if (!r.success) throw new Error("Bun.build failed: " + r.logs);'
	;; esac
case ",$remove," in *,aot,*)
	# If bundler is removed this CLI failure is ambiguous; the independent
	# embedded-feature metadata check in bun-source-trim.ts proves AOT removal.
	expect_removed build --compile --aot entry.js --outfile=output
	;; esac
case ",$remove," in *,lint,*) expect_removed lint entry.js ;; esac
case ",$remove," in *,fmt,*) expect_removed fmt entry.js ;; esac
echo 'Packaged Bun smoke tests passed'
