import { expect, test } from "bun:test";
import { inspectMacOS } from "./bun-source-mach-metadata";
function fixture(cpu = 0x0100000c) {
  const file = Buffer.alloc(80);
  file.writeUInt32LE(0xfeedfacf, 0); file.writeUInt32LE(cpu, 4);
  file.writeUInt32LE(2, 12); file.writeUInt32LE(2, 16); file.writeUInt32LE(48, 20);
  file.writeUInt32LE(0x32, 32); file.writeUInt32LE(24, 36); file.writeUInt32LE(1, 40);
  file.writeUInt32LE(13 << 16, 44); file.writeUInt32LE(26 << 16, 48);
  file.writeUInt32LE(0x80000028, 56); file.writeUInt32LE(24, 60);
  file.writeBigUInt64LE(0x1200000n, 72);
  return file;
}
test("valid native Apple Silicon deployment/stack metadata", () => {
  expect(inspectMacOS(fixture(), "darwin-aarch64")).toMatchObject({minimumMacOS: "13.0.0", machMainStackBytes: 18 * 1024 * 1024});
});
test("reject wrong deployment floor", () => {
  const file = fixture(); file.writeUInt32LE(12 << 16, 44);
  expect(() => inspectMacOS(file, "darwin-aarch64")).toThrow("13.0.0");
});
test("reject lost or changed LC_MAIN stack", () => {
  const file = fixture(); file.writeBigUInt64LE(0n, 72);
  expect(() => inspectMacOS(file, "darwin-aarch64")).toThrow("18 MiB");
});
test("reject wrong CPU, non-macOS platform and truncated commands", () => {
  expect(() => inspectMacOS(fixture(0x01000007), "darwin-aarch64")).toThrow("architecture");
  expect(() => inspectMacOS(fixture(), "darwin-x64")).toThrow("Unknown macOS platform");
  const file = fixture(); file.writeUInt32LE(2, 40);
  expect(() => inspectMacOS(file, "darwin-aarch64")).toThrow("not a macOS");
  expect(() => inspectMacOS(fixture().subarray(0, 72), "darwin-aarch64")).toThrow("Truncated");
});
