import manifest from "@/assets/michelin-catalog.json";
import { Directory, File, Paths } from "expo-file-system";
import { CATALOG_PREFIX, installedCatalogByteLength, installedCatalogVersion } from "@/utils/michelin-catalog-version";

export const catalogDirectory = () => new Directory(Paths.document, "michelin-catalog");
export const catalogFile = (version: string) => new File(catalogDirectory(), version + ".sqlite");

export function installedCatalogFile(): File | null {
  const version = installedCatalogVersion();
  if (!version) {
    return null;
  }
  const file = catalogFile(version);
  const bytes = version === shippedVersion ? shippedManifest.artifact.byteLength : installedCatalogByteLength();
  return file.exists && (!bytes || file.size === bytes) ? file : null;
}

export const shippedManifest = manifest;
export const shippedVersion = CATALOG_PREFIX + manifest.version;
