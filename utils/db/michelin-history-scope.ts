import { CATALOG_PREFIX } from "../michelin-catalog-version.ts";

// Historical reservation matches include former listings from the same installed
// edition. Ignore leftover records from any earlier import on this device.
export const MICHELIN_VISIT_HISTORY_SCOPE_SQL = `(
  NOT EXISTS (SELECT 1 FROM app_metadata WHERE key = ?)
  OR CASE WHEN m.datasetVersion GLOB 'historical-${CATALOG_PREFIX}*'
       THEN substr(m.datasetVersion, length('historical-') + 1) ELSE m.datasetVersion END
     = (SELECT value FROM app_metadata WHERE key = ?)
)`;

// The archived award stays available for visits. A published guide only makes a
// present-day award claim for the projection tagged with its active version.
export const CURRENT_MICHELIN_AWARD_SQL = `CASE WHEN EXISTS (
  SELECT 1 FROM app_metadata WHERE key = 'michelin_dataset_version'
    AND value GLOB '${CATALOG_PREFIX}*' AND value IS NOT m.datasetVersion
) THEN NULL ELSE m.award END`;
