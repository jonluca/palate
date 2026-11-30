import { File, FileMode } from "expo-file-system";
import { isJsonNumber, isJsonObject, isJsonString, parseJsonValue } from "@/utils/runtime-json";
import { applyMichelinDelta } from "@/utils/michelin-catalog-delta";
import { catalogDirectory, shippedManifest } from "./michelin-catalog-file";

const SHA = /^[0-9a-f]{64}$/;
interface Step {
  fromVersion: string;
  toVersion: string;
  sha256: string;
  url: string;
  byteLength: number;
  targetByteLength: number;
}

function steps(text: string, from: string, to: string, targetBytes: number): Step[] {
  const plan = parseJsonValue(text);
  if (
    !isJsonObject(plan) ||
    plan.schemaVersion !== 1 ||
    plan.fromVersion !== from ||
    plan.toVersion !== to ||
    !Array.isArray(plan.patches)
  ) {
    throw new Error("Invalid Michelin release plan");
  }
  if (plan.mode === "snapshot" && plan.patches.length === 0) {
    return [];
  }
  if (plan.mode !== "delta" || !plan.patches.length || plan.patches.length > 4) {
    throw new Error("Invalid Michelin delta plan");
  }
  const result: Step[] = [];
  const seen = new Set([from]);
  let bytes = 0;
  let last = from;
  for (const p of plan.patches) {
    if (
      !isJsonObject(p) ||
      p.format !== "palate-delta-v1" ||
      p.fromVersion !== last ||
      !isJsonString(p.toVersion) ||
      !SHA.test(p.toVersion) ||
      seen.has(p.toVersion) ||
      !isJsonString(p.sha256) ||
      !SHA.test(p.sha256) ||
      p.url !== `/v1/catalog/patches/${last}/${p.toVersion}/${p.sha256}.bin` ||
      !isJsonNumber(p.byteLength) ||
      !Number.isSafeInteger(p.byteLength) ||
      p.byteLength <= 76 ||
      !isJsonNumber(p.targetByteLength) ||
      !Number.isSafeInteger(p.targetByteLength) ||
      p.targetByteLength <= 0 ||
      p.targetByteLength > 0xffffffff
    ) {
      throw new Error("Invalid Michelin patch descriptor");
    }
    result.push({
      fromVersion: last,
      toVersion: p.toVersion,
      sha256: p.sha256,
      url: p.url,
      byteLength: p.byteLength,
      targetByteLength: p.targetByteLength,
    });
    bytes += p.byteLength;
    last = p.toVersion;
    seen.add(last);
  }
  if (last !== to || result[result.length - 1]?.targetByteLength !== targetBytes || bytes >= targetBytes) {
    throw new Error("Incomplete or uneconomical Michelin delta chain");
  }
  return result;
}

export async function buildUpdatedCatalog(
  api: string,
  base: File | null,
  baseHash: string | null,
  target: File,
  manifest: { hash: string; bytes: number; url: string },
  signal: AbortSignal,
) {
  const temporary: File[] = [];
  try {
    let candidate = base;
    let candidateHash = baseHash;
    for (let attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        if (baseHash === shippedManifest.version) {
          break;
        }
        const { getMichelinReferenceFile } = await import("./michelin");
        candidate = await getMichelinReferenceFile();
        candidateHash = shippedManifest.version;
      }
      if (!candidate || !candidateHash) {
        continue;
      }
      const baseHashForPlan = candidateHash;
      const planUrl = `${api}/v1/catalog/updates?from=${baseHashForPlan}&to=${manifest.hash}`;
      const plan = await fetch(planUrl, { signal });
      if (plan.status === 409) {
        throw new Error("Michelin catalog changed during update");
      }
      if (plan.ok) {
        try {
          const chain = steps(await plan.text(), baseHashForPlan, manifest.hash, manifest.bytes);
          let input = candidate;
          if (chain.length && (await input.digest("SHA-256")) !== baseHashForPlan) {
            throw new Error("Michelin delta base digest mismatch");
          }
          for (const step of chain) {
            const patch = new File(catalogDirectory(), step.sha256 + ".patch");
            const next =
              step.toVersion === manifest.hash
                ? target
                : new File(catalogDirectory(), step.toVersion + ".intermediate");
            temporary.push(patch);
            if (next !== target) {
              temporary.push(next);
            }
            if (patch.exists) {
              patch.delete();
            }
            await File.downloadFileAsync(api + step.url, patch, { signal });
            if (patch.size !== step.byteLength || (await patch.digest("SHA-256")) !== step.sha256) {
              throw new Error("Michelin patch checksum mismatch");
            }
            next.create({ overwrite: true });
            const from = input.open(FileMode.ReadOnly);
            try {
              const wire = patch.open(FileMode.ReadOnly);
              try {
                const out = next.open(FileMode.ReadWrite);
                try {
                  await applyMichelinDelta(
                    from,
                    input.size,
                    wire,
                    patch.size,
                    out,
                    step.fromVersion,
                    step.toVersion,
                    step.targetByteLength,
                  );
                } finally {
                  out.close();
                }
              } finally {
                wire.close();
              }
            } finally {
              from.close();
            }
            if (next.size !== step.targetByteLength || (await next.digest("SHA-256")) !== step.toVersion) {
              throw new Error("Patched Michelin catalog checksum mismatch");
            }
            if (patch.exists) {
              patch.delete();
            }
            if (input !== candidate && input.exists) {
              input.delete();
            }
            input = next;
          }
          if (chain.length) {
            return;
          }
        } catch (error) {
          for (const file of temporary.splice(0)) {
            if (file.exists) {
              file.delete();
            }
          }
          if (target.exists) {
            target.delete();
          }
          if (signal.aborted) {
            throw error;
          }
          console.warn("[MichelinDB] Could not apply Michelin delta; using full catalog:", error);
        }
      }
    }
    if (target.exists) {
      target.delete();
    }
    await File.downloadFileAsync(manifest.url, target, { signal });
    if (target.size !== manifest.bytes || (await target.digest("SHA-256")) !== manifest.hash) {
      throw new Error("Downloaded Michelin catalog failed checksum verification");
    }
  } finally {
    for (const file of temporary) {
      if (file.exists) {
        file.delete();
      }
    }
  }
}
