// Learn more https://docs.expo.io/guides/customizing-metro
const { getSentryExpoConfig } = require("@sentry/react-native/metro");
const { withUniwindConfig } = require("uniwind/metro");
const path = require("path");
const { execFileSync } = require("node:child_process");

const projectRoot = __dirname;
// Expo sets the bundle mode before loading Metro for export and native export:embed.
const releaseBundle =
  globalThis.__DEV__ === false || (globalThis.__DEV__ == null && process.env.NODE_ENV === "production");
const prepare = [path.join(projectRoot, "scripts/prepare-michelin-assets.mjs")];
if (releaseBundle) {
  prepare.push("--refresh");
}
execFileSync(process.execPath, prepare, { stdio: "inherit" });

/** @type {import('expo/metro-config').MetroConfig} */
const config = getSentryExpoConfig(__dirname);

config.resolver.nodeModulesPaths = [...config.resolver.nodeModulesPaths, path.join(projectRoot, "node_modules")];

config.resolver.assetExts = [...new Set([...config.resolver.assetExts, "csv", "db", "sqlite"])];

module.exports = withUniwindConfig(config, {
  cssEntryFile: "./globals.css",
  extraThemes: ["sepia", "bubblegum"],
});
