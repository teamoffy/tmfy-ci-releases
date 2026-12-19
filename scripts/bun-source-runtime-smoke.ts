// Execute with the packaged Bun, in the smoke test's disposable directory.
import { fork } from "node:child_process";
import { closeSync, openSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

writeFileSync("ipc-child.ts", `
if (!process.connected || typeof process.send !== "function") throw new Error("Child IPC is not connected");
process.once("message", (message: any) => {
  if (!process.connected || message?.value !== 42) throw new Error("Child received invalid handshake");
  process.send!({value: 42, connected: process.connected}, () => process.disconnect!());
});
process.send({ready: true, connected: process.connected});
`);
for (const clean of [false, true]) {
  const child = fork(join(process.cwd(), "ipc-child.ts"), [], clean ? { env: {} } : {});
  let timer: ReturnType<typeof setTimeout>;
  try {
    await new Promise<void>((resolve, reject) => {
      let ready = false, received = false;
      timer = setTimeout(() => reject(new Error(`Fork IPC timeout (clean=${clean})`)), 10000);
      child.on("message", (message: any) => {
        if (message?.ready === true && !ready) {
          if (message.connected !== true || !child.connected) return reject(new Error("Parent/child IPC not connected"));
          ready = true;
          child.send({ value: 42 }, error => { if (error) reject(error); });
        } else if (ready && message?.value === 42 && message.connected === true) {
          received = true;
        } else reject(new Error(`Invalid IPC message: ${JSON.stringify(message)}`));
      });
      child.once("error", reject);
      child.once("exit", (code, signal) => {
        if (code === 0 && !signal && ready && received) resolve();
        else reject(new Error(`Fork failed (clean=${clean}, code=${code}, signal=${signal}, ready=${ready}, reply=${received})`));
      });
    });
  } finally {
    clearTimeout(timer!);
    if (child.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
  }
}

writeFileSync("runtime-worker.ts", `self.onmessage = event => self.postMessage({value: event.data.value * 2});`);
const worker = new Worker(pathToFileURL(join(process.cwd(), "runtime-worker.ts")).href);
let workerTimer: ReturnType<typeof setTimeout>;
try {
  await new Promise<void>((resolve, reject) => {
    workerTimer = setTimeout(() => reject(new Error("Worker message timeout")), 10000);
    worker.onmessage = event => event.data?.value === 42 ? resolve() : reject(new Error("Worker returned wrong value"));
    worker.onerror = event => { event.preventDefault(); reject(new Error(`Worker failed: ${event.message}`)); };
    worker.postMessage({ value: 21 });
  });
} finally {
  clearTimeout(workerTimer!);
  worker.terminate();
}

const hotFile = join(process.cwd(), "hot-entry.ts");
const hotLog = join(process.cwd(), "hot-output.log");
writeFileSync(hotFile, 'console.log("HOT_FIRST"); setInterval(() => {}, 1000);\n');
const fd = openSync(hotLog, "w");
let hot: ReturnType<typeof Bun.spawn>;
try {
  hot = Bun.spawn([process.execPath, "--hot", hotFile], { stdin: "ignore", stdout: fd, stderr: fd, env: {} });
} finally { closeSync(fd); }
async function waitFor(marker: string) {
  const deadline = Date.now() + 15000;
  while (Date.now() < deadline) {
    const log = readFileSync(hotLog, "utf8");
    if (log.includes(marker)) return;
    if (hot.exitCode !== null) throw new Error(`--hot exited before ${marker}: ${log.slice(-4000)}`);
    await Bun.sleep(50);
  }
  throw new Error(`--hot did not reach ${marker}: ${readFileSync(hotLog, "utf8").slice(-4000)}`);
}
try {
  await waitFor("HOT_FIRST");
  // Let the initial evaluation finish before testing the watch notification.
  await Bun.sleep(200);
  writeFileSync(hotFile, 'console.log("HOT_SECOND"); setInterval(() => {}, 1000);\n');
  await waitFor("HOT_SECOND");
} finally {
  hot.kill("SIGKILL");
  await hot.exited;
}
console.log("Bidirectional fork IPC, Worker and --hot reload passed");

const server = Bun.serve({
  hostname: "127.0.0.1", port: 0,
  fetch(request) { return new Response(new URL(request.url).pathname === "/retained" ? "server-and-fetch-ok" : "wrong-path"); },
});
try {
  const response = await fetch(`http://127.0.0.1:${server.port}/retained`, { signal: AbortSignal.timeout(5000) });
  if (response.status !== 200 || await response.text() !== "server-and-fetch-ok") throw new Error("Bun.serve/fetch smoke failed");
} finally { server.stop(true); }
console.log("Bun.serve and local fetch passed");
