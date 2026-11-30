import { buildUpdatedCatalog } from "./michelin-catalog-update";
import {
  catalogDirectory,
  catalogFile,
  installedCatalogFile,
  shippedVersion,
  shippedManifest,
} from "./michelin-catalog-file";
import { File } from "expo-file-system";
import { getDatabase } from "@/utils/db/core";
import { installPublishedMichelinCatalog } from "@/utils/db/michelin";
import { recomputeSuggestedRestaurantsIfNeeded } from "@/utils/db/visit-suggestions";
import { CATALOG_PREFIX, installedCatalogVersion, setInstalledCatalogVersion } from "@/utils/michelin-catalog-version";
import { isJsonNumber, isJsonObject, isJsonString, parseJsonValue } from "@/utils/runtime-json";

const API = "https://michelin-guide-tracker.jonlucadecaro96.workers.dev";
let checkedAt = 0;
let refresh: Promise<boolean> | undefined;
let cleaned = false;

function parseManifest(text: string) {
  const data = parseJsonValue(text);
  if (
    !isJsonObject(data) ||
    data.schemaVersion !== 1 ||
    !isJsonString(data.version) ||
    !isJsonString(data.publishedAt) ||
    !Number.isFinite(Date.parse(data.publishedAt)) ||
    !/^[0-9a-f]{64}$/.test(data.version) ||
    !isJsonObject(data.artifact) ||
    data.artifact.sha256 !== data.version ||
    data.artifact.url !== `/v1/catalog/releases/${data.version}.sqlite` ||
    !isJsonNumber(data.artifact.byteLength) ||
    !Number.isSafeInteger(data.artifact.byteLength) ||
    data.artifact.byteLength <= 0
  ) {
    throw new Error("Invalid Michelin catalog manifest");
  }
  return {
    hash: data.version,
    publishedAt: data.publishedAt,
    bytes: data.artifact.byteLength,
    url: API + data.artifact.url,
  };
}

/** Must run under the guide writer along with any bundled or downloaded import. */
export async function installShippedCatalogIfNeeded(): Promise<boolean> {
  const db = await getDatabase();
  const installed = installedCatalogVersion();
  if (installed && installedCatalogFile()) {
    if (installed === shippedVersion) {
      return false;
    }
    const prior = await db.getFirstAsync<{ publishedAt: string }>(
      "SELECT json_extract(value,'$.publishedAt') AS publishedAt FROM app_metadata WHERE key='michelin_catalog_receipt' AND json_extract(value,'$.version')=?",
      [installed],
    );
    if (!prior?.publishedAt || Date.parse(prior.publishedAt) >= Date.parse(shippedManifest.publishedAt)) {
      return false;
    }
  }
  const { getMichelinReferenceFile } = await import("./michelin");
  const file = await getMichelinReferenceFile();
  await installPublishedMichelinCatalog(
    decodeURIComponent(new URL(file.uri).pathname),
    shippedVersion,
    JSON.stringify({
      version: shippedVersion,
      etag: null,
      publishedAt: shippedManifest.publishedAt,
      byteLength: shippedManifest.artifact.byteLength,
    }),
    shippedManifest.artifact.byteLength,
  );
  return true;
}

async function updateCatalog(): Promise<boolean> {
  const database = await getDatabase(); // Restores the committed version, including after Reset Everything.
  const dir = catalogDirectory();
  dir.create({ intermediates: true, idempotent: true });
  const { withMichelinGuideWriter } = await import("./visit");
  const seeded = await withMichelinGuideWriter(installShippedCatalogIfNeeded);
  const active = installedCatalogFile();
  // Reclaim previous runs' files once. A reader holding yesterday's file may finish after a switch.
  if (!cleaned) {
    for (const entry of dir.list()) {
      if (
        entry instanceof File &&
        entry.name !== active?.name &&
        entry.name !== shippedVersion + ".sqlite" &&
        /^(?:catalog-v1-[0-9a-f]{64}\.sqlite(?:\.partial|\.bundled-partial)?|[0-9a-f]{64}\.(?:intermediate|patch))$/.test(
          entry.name,
        )
      ) {
        entry.delete();
      }
    }
    cleaned = true;
  }
  const previous = active ? installedCatalogVersion() : null;
  // Resume a refresh interrupted after COMMIT, even when the network is offline today.
  const repaired = previous ? (await recomputeSuggestedRestaurantsIfNeeded(previous)).refreshed : false;
  const receipt = previous
    ? await database.getFirstAsync<{ etag: string; bytes: number | null }>(
        "SELECT json_extract(value,'$.etag') AS etag,json_extract(value,'$.byteLength') AS bytes FROM app_metadata WHERE key='michelin_catalog_receipt' AND json_extract(value,'$.version')=?",
        [previous],
      )
    : null;
  const controller = new AbortController();
  let deadline = setTimeout(() => controller.abort(), 15_000);
  try {
    const result = await fetch(API + "/v1/catalog/manifest", {
      headers: receipt?.etag && receipt.bytes === active?.size ? { "If-None-Match": receipt.etag } : {},
      signal: controller.signal,
    });
    if (result.status === 304 && receipt?.etag) {
      return seeded || repaired;
    }
    if (!result.ok) {
      throw new Error(`Michelin catalog manifest returned HTTP ${result.status}`);
    }
    const manifest = parseManifest(await result.text());
    const version = CATALOG_PREFIX + manifest.hash;
    const tag = result.headers.get("ETag");
    const etag = tag && /^(?:W\/)?"[0-9a-f]{64}"$/.test(tag) ? tag : null;
    const nextReceipt = JSON.stringify({
      version,
      etag,
      publishedAt: manifest.publishedAt,
      byteLength: manifest.bytes,
    });
    if (previous === version && active?.size === manifest.bytes) {
      if (etag !== receipt?.etag || receipt?.bytes !== manifest.bytes) {
        await database.runAsync(
          "INSERT INTO app_metadata(key,value) SELECT 'michelin_catalog_receipt', ? WHERE EXISTS (SELECT 1 FROM app_metadata WHERE key='michelin_dataset_version' AND value=?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
          [nextReceipt, version],
        );
        setInstalledCatalogVersion(version, manifest.bytes);
      }
      return seeded || repaired;
    }
    clearTimeout(deadline);
    deadline = setTimeout(() => controller.abort(), 10 * 60_000);
    const destination = catalogFile(version);
    if (
      !destination.exists ||
      destination.size !== manifest.bytes ||
      (await destination.digest("SHA-256")) !== manifest.hash
    ) {
      if (destination.exists) {
        destination.delete();
      }
      const staging = new File(dir, destination.name + ".partial");
      try {
        if (staging.exists) {
          staging.delete();
        }
        await buildUpdatedCatalog(
          API,
          active,
          previous?.slice(CATALOG_PREFIX.length) ?? null,
          staging,
          manifest,
          controller.signal,
        );
        await staging.move(destination);
      } finally {
        // Expo File.move updates the object's URI to the destination.
        if (staging.uri !== destination.uri && staging.exists) {
          staging.delete();
        }
      }
    }
    await withMichelinGuideWriter(async () => {
      await installPublishedMichelinCatalog(
        decodeURIComponent(new URL(destination.uri).pathname),
        version,
        nextReceipt,
        manifest.bytes,
      );
    });
    await recomputeSuggestedRestaurantsIfNeeded(version);
    return true;
  } catch (error) {
    if (seeded || repaired || (installedCatalogVersion() !== previous && installedCatalogFile())) {
      console.warn("[MichelinDB] Guide refresh will retry:", error);
      return true;
    }
    throw error;
  } finally {
    clearTimeout(deadline);
  }
}

/** One conditional request on launch; foreground resumes share the in-flight check. */
export async function refreshMichelinCatalog(): Promise<boolean> {
  if (refresh) {
    return refresh;
  }
  if (Date.now() - checkedAt < 15 * 60_000) {
    return false;
  }
  refresh = updateCatalog()
    .then((changed) => {
      checkedAt = Date.now();
      return changed;
    })
    .finally(() => {
      refresh = undefined;
    });
  return refresh;
}
