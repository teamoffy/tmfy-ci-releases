// Inspect the final trimmed Mach-O without running it. Native smoke/signature
// checks remain separate mandatory gates on the matching macOS runner.
export function inspectMacOS(file: Buffer, platform: string) {
  if (file.length < 32 || file.readUInt32LE(0) !== 0xfeedfacf) throw new Error("Expected a 64-bit little-endian Mach-O executable");
  if (platform !== "darwin-aarch64") throw new Error("Unknown macOS platform");
  const expectedCPU = 0x0100000c;
  if (file.readUInt32LE(12) !== 2) throw new Error("Mach-O output is not an executable");
  if (file.readUInt32LE(4) !== expectedCPU) throw new Error("Mach-O architecture does not match target");
  const version = (n: number) => `${n >>> 16}.${(n >>> 8) & 255}.${n & 255}`;
  const end = 32 + file.readUInt32LE(20);
  if (end > file.length) throw new Error("Truncated Mach-O load commands");
  let at = 32, minimum: string | undefined, sdk: string | undefined, stack: bigint | undefined;
  for (let n = 0; n < file.readUInt32LE(16); n++) {
    if (at + 8 > end) throw new Error("Truncated Mach-O command");
    const command = file.readUInt32LE(at), size = file.readUInt32LE(at + 4);
    if (size < 8 || size % 8 !== 0 || at + size > end) throw new Error("Invalid Mach-O command size");
    if (command === 0x32 && size >= 24) {
      if (file.readUInt32LE(at + 8) !== 1) throw new Error("Mach-O is not a macOS target");
      minimum = version(file.readUInt32LE(at + 12)); sdk = version(file.readUInt32LE(at + 16));
    }
    if (command === 0x24 && size >= 16) { minimum = version(file.readUInt32LE(at + 8)); sdk = version(file.readUInt32LE(at + 12)); }
    if (command === 0x80000028 && size >= 24) stack = file.readBigUInt64LE(at + 16);
    at += size;
  }
  if (at !== end) throw new Error("Mach-O command count/size mismatch");
  if (minimum !== "13.0.0") throw new Error(`Expected macOS 13.0.0 deployment target; got ${minimum}`);
  if (stack !== 0x1200000n) throw new Error(`Expected 18 MiB LC_MAIN stack; got ${stack}`);
  return { targetFormat: "Mach-O", minimumMacOS: minimum, sdkVersion: sdk, machMainStackBytes: Number(stack), nativeValidation: "pending" };
}
