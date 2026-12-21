// Vydra custom bootstrap (2026-12-21): NO service worker.
// The default bootstrap registers Flutter's caching service
// worker, which kept serving stale builds after deploys
// (old UI survived reloads). Omitting serviceWorkerSettings
// means _flutter.loader.load() registers nothing, so every
// load comes from the network / HTTP cache revalidation.
// Tokens below are substituted by `flutter build web`
// (docs.flutter.dev/platform-integration/web/initialization).
{{flutter_js}}
{{flutter_build_config}}
_flutter.loader.load();
