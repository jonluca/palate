import { createHash } from "node:crypto";
import {
  closeSync,
  createWriteStream,
  existsSync,
  linkSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  readSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { basename, join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { fileURLToPath, pathToFileURL } from "node:url";

const assets = fileURLToPath(new URL("../assets/", import.meta.url));
const cache = join(assets, ".michelin-build");
const saved = join(cache, "previous");
const origin = "https://michelin-guide-tracker.jonlucadecaro96.workers.dev";
const catalog = join(assets, "michelin-catalog.sqlite");
const manifest = join(assets, "michelin-catalog.json");
const descriptions = join(assets, "michelin-descriptions.sqlite");

function sha256(file) {
  const digest = createHash("sha256");
  const fd = openSync(file, "r");
  try {
    const buffer = Buffer.allocUnsafe(1024 * 1024);
    let bytes;
    while ((bytes = readSync(fd, buffer)) > 0) {
      digest.update(buffer.subarray(0, bytes));
    }
    return digest.digest("hex");
  } finally {
    closeSync(fd);
  }
}

function validate(data) {
  const { version, artifact } = data;
  if (
    data.schemaVersion !== 1 ||
    !version?.match(/^[0-9a-f]{64}$/) ||
    !Number.isFinite(Date.parse(data.publishedAt)) ||
    artifact?.sha256 !== version ||
    !Number.isSafeInteger(artifact.byteLength) ||
    artifact.byteLength <= 0 ||
    artifact.url !== "/v1/catalog/releases/" + version + ".sqlite"
  ) {
    throw new Error("Unrecognized Michelin catalog manifest");
  }
  return data;
}

function verified(dbPath = catalog, manifestPath = manifest) {
  const data = validate(JSON.parse(readFileSync(manifestPath, "utf8")));
  if (statSync(dbPath).size !== data.artifact.byteLength || sha256(dbPath) !== data.version) {
    throw new Error("Michelin SQLite does not match its manifest SHA-256 and length.");
  }
  return data;
}

function prepareDescriptions(temp) {
  const source = join(assets, "michelin.db");
  const hash = sha256(source);
  if (existsSync(descriptions)) {
    const prior = new DatabaseSync(descriptions, { readOnly: true });
    try {
      if (prior.prepare("SELECT source_hash FROM build_source").get()?.source_hash === hash) {
        return;
      }
    } catch {
      // Regenerate an old or damaged local extraction.
    } finally {
      prior.close();
    }
  }
  const out = join(temp, "descriptions.sqlite");
  const db = new DatabaseSync(out);
  try {
    const sourceUri = pathToFileURL(source).href + "?mode=ro&immutable=1";
    db.prepare("ATTACH DATABASE ? AS original").run(sourceUri);
    db.exec(`CREATE TABLE restaurant_descriptions(id INTEGER PRIMARY KEY, description TEXT NOT NULL);
      CREATE TABLE build_source(source_hash TEXT NOT NULL);
      BEGIN;
      INSERT INTO restaurant_descriptions SELECT id, description FROM original.restaurants
        WHERE description IS NOT NULL AND length(trim(description)) > 0 ORDER BY id;`);
    db.prepare("INSERT INTO build_source VALUES (?)").run(hash);
    db.exec("COMMIT");
  } finally {
    db.close();
  }
  renameSync(out, descriptions);
  console.log("Prepared bundled restaurant descriptions from the original local guide.");
}

function recoverSeed(temp) {
  if (!existsSync(saved)) {
    return verified();
  }
  let data;
  try {
    data = verified();
  } catch {
    data = verified(join(saved, basename(catalog)), join(saved, basename(manifest)));
    for (const path of [catalog, manifest]) {
      const recovery = join(temp, basename(path));
      linkSync(join(saved, basename(path)), recovery);
      renameSync(recovery, path);
    }
  }
  rmSync(saved, { recursive: true });
  return data;
}

async function fetchPublic(path, timeout) {
  const response = await fetch(origin + path, { redirect: "error", signal: AbortSignal.timeout(timeout) });
  if (!response.ok) {
    throw new Error("Tracker returned HTTP " + response.status);
  }
  return response;
}

async function refreshSeed(local, temp) {
  const nextFile = join(temp, "next.sqlite");
  const nextManifest = join(temp, "next.json");
  let latest;
  try {
    latest = validate(await (await fetchPublic("/v1/catalog/manifest", 4_000)).json());
    if (latest.version === local.version) {
      return local;
    }
    if (Date.parse(latest.publishedAt) < Date.parse(local.publishedAt)) {
      throw new Error("Tracker returned an older release");
    }
    const download = await fetchPublic(latest.artifact.url, 90_000);
    await pipeline(Readable.fromWeb(download.body), createWriteStream(nextFile));
    writeFileSync(nextManifest, JSON.stringify(latest, null, 2) + "\n");
    verified(nextFile, nextManifest);
    const db = new DatabaseSync(nextFile, { readOnly: true });
    try {
      if (
        db.prepare("PRAGMA quick_check").get().quick_check !== "ok" ||
        db.prepare("PRAGMA user_version").get().user_version !== 1
      ) {
        throw new Error("Invalid catalog SQLite");
      }
    } finally {
      db.close();
    }
  } catch (error) {
    console.warn("Guide refresh deferred; packaging the verified offline seed: " + error.message);
    return local;
  }

  // Recover the verified pair if a process is killed between the two file renames.
  const backup = join(temp, "previous");
  mkdirSync(backup);
  for (const file of [catalog, manifest]) {
    linkSync(file, join(backup, basename(file)));
  }
  renameSync(backup, saved);
  renameSync(nextFile, catalog);
  renameSync(nextManifest, manifest);
  rmSync(saved, { recursive: true });
  return latest;
}

const args = process.argv.slice(2);
if (args.length && !(args.length === 1 && args[0] === "--refresh")) {
  throw new Error("Expected [--refresh]");
}
mkdirSync(cache, { recursive: true });
const lock = new DatabaseSync(join(cache, "build-lock.sqlite"));
let temp;
try {
  // Metro and EAS may prepare the same assets concurrently. SQLite releases
  // this local lock automatically if either process exits early.
  lock.exec("PRAGMA busy_timeout=210000; BEGIN IMMEDIATE");
  temp = mkdtempSync(join(cache, "prepare-"));
  let guide = recoverSeed(temp);
  if (args.length && process.env.EXPO_OFFLINE !== "1") {
    guide = await refreshSeed(guide, temp);
  }
  prepareDescriptions(temp);
  console.log("Bundled Michelin catalog " + guide.version);
} finally {
  if (temp) {
    rmSync(temp, { recursive: true, force: true });
  }
  lock.close();
}
