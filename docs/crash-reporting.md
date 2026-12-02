# Crash reporting

Palate’s production device builds start Sentry Cocoa during app launch. Firebase Analytics starts when the journal opens. Development and simulator builds leave both services disabled.

## Archive and symbols

Load the production HTTPS DSN into `PALATE_SENTRY_DSN` and the private symbol-upload credential into `SENTRY_AUTH_TOKEN` before running `./native/ios/Build/submit.sh`. The script requires Xcode signing credentials and the standalone `sentry-cli` executable on PATH. It defaults to the `palate` project in the `jonluca-apps` organization at `https://errors.watchtrader.net/`. Set `SENTRY_URL`, `SENTRY_ORG`, or `SENTRY_PROJECT` to override those destinations.

The script writes the DSN to a temporary, owner-readable Xcode configuration, builds the archive, and uploads its dSYMs. The private upload token stays in the build environment. Xcode manages the distribution build number. Confirm symbol processing in the collector after distribution.

## Data collected

Handled failures use a fixed operation name. Sentry sends native crash reports with screenshots, view hierarchies, replay, performance traces, logs, request capture and automatic breadcrumbs disabled. Collector-side scrubbing removes native exception reasons and installation or device identifiers. The iOS privacy manifest describes the crash and interaction data. Keep credentials, personal content and identifiers out of operation names and analytics parameters.
