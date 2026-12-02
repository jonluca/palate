# Crash reporting

Apple receives native crash symbols with the distribution build. When a production DSN is configured, device builds also start Sentry Cocoa during app launch. Firebase Analytics starts when the journal opens. Development and simulator builds leave both services disabled.

## Archive and symbols

Run `./native/ios/Build/submit.sh` with Xcode signing credentials to archive the app and submit it with native symbols. To enable a private collector, set `PALATE_SENTRY_DSN`, `SENTRY_URL` and `SENTRY_AUTH_TOKEN` and install `sentry-cli`. The default organization and project are `jonluca-apps` and `palate`.

For a configured collector the script writes the DSN to a temporary, owner-readable Xcode configuration and uploads the archive’s dSYMs to the collector. The private upload token stays in the build environment. Xcode manages the distribution build number.

## Data collected

Handled failures use a fixed operation name. Sentry sends native crash reports with screenshots, view hierarchies, replay, performance traces, logs, request capture and automatic breadcrumbs disabled. Collector-side scrubbing removes native exception reasons and installation or device identifiers. The iOS privacy manifest describes the crash and interaction data. Keep credentials, personal content and identifiers out of operation names and analytics parameters.
