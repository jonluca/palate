// Also used in SQL to distinguish observed membership from the bundled award-year heuristic.
export const CATALOG_PREFIX = "catalog-v1-";

let installed: string | null = null;
let bytes: number | null = null;

export function installedCatalogVersion() {
  return installed;
}

export function installedCatalogByteLength() {
  return bytes;
}

export function setInstalledCatalogVersion(version: string | null, byteLength?: number | null) {
  bytes = byteLength && Number.isSafeInteger(byteLength) && byteLength > 0 ? byteLength : null;
  installed = version && /^catalog-v1-[0-9a-f]{64}$/.test(version) ? version : null;
}
