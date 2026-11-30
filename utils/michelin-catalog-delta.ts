/** The two inputs are immutable. A partial output is never an installed edition. */
interface Input {
  offset: number | null;
  readBytes(count: number): Promise<Uint8Array>;
}
interface Output {
  writeBytes(bytes: Uint8Array): Promise<void>;
}
const BUFFER = 256 * 1024;
const hex = (bytes: Uint8Array) => Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
const uint32 = (bytes: Uint8Array, offset: number) =>
  new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint32(offset, true);

export async function applyMichelinDelta(
  source: Input,
  sourceBytes: number,
  patch: Input,
  patchBytes: number,
  output: Output,
  fromVersion: string,
  toVersion: string,
  targetBytes: number,
): Promise<void> {
  let consumed = 0;
  let written = 0;
  // Buffer instruction bytes so a run of small COPYs does not require separate native reads per opcode.
  let buffer = new Uint8Array(0);
  let cursor = 0;
  async function take(count: number): Promise<Uint8Array> {
    if (count > patchBytes - consumed) {
      throw new Error("Truncated Michelin delta");
    }
    if (count > buffer.length - cursor) {
      const remaining = buffer.subarray(cursor);
      const chunk = await patch.readBytes(Math.min(BUFFER, patchBytes - consumed - remaining.length));
      if (chunk.length + remaining.length < count) {
        throw new Error("Short Michelin delta read");
      }
      buffer = new Uint8Array(remaining.length + chunk.length);
      buffer.set(remaining);
      buffer.set(chunk, remaining.length);
      cursor = 0;
    }
    const bytes = buffer.subarray(cursor, cursor + count);
    cursor += count;
    consumed += count;
    return bytes;
  }
  const header = await take(76);
  if (
    String.fromCharCode(...header.subarray(0, 8)) !== "MGCATD01" ||
    hex(header.subarray(8, 40)) !== fromVersion ||
    hex(header.subarray(40, 72)) !== toVersion ||
    uint32(header, 72) !== targetBytes
  ) {
    throw new Error("Michelin delta does not match the release plan");
  }
  while (written < targetBytes) {
    const [opcode] = await take(1);
    if (opcode !== 1 && opcode !== 2) {
      throw new Error("Unrecognized Michelin delta instruction");
    }
    const args = await take(opcode === 1 ? 8 : 4);
    const length = uint32(args, opcode === 1 ? 4 : 0);
    if (!length || length > targetBytes - written) {
      throw new Error("Invalid Michelin delta output range");
    }
    if (opcode === 1) {
      const offset = uint32(args, 0);
      if (offset + length > sourceBytes) {
        throw new Error("Invalid Michelin delta source range");
      }
      source.offset = offset;
    }
    for (let copied = 0; copied < length;) {
      const count = Math.min(BUFFER, length - copied);
      const bytes = opcode === 1 ? await source.readBytes(count) : await take(count);
      if (bytes.length !== count) {
        throw new Error("Short Michelin delta copy");
      }
      await output.writeBytes(bytes);
      copied += count;
    }
    written += length;
  }
  if (consumed !== patchBytes) {
    throw new Error("Trailing Michelin delta data");
  }
}
