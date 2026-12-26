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
// Cache-bust the app bundle itself (2026-12-27): GitHub
// Pages serves main.dart.js with max-age=600, so a phone
// that loaded the previous build kept the OLD UI for up
// to 10 minutes after a deploy ("Nothing changed, same
// again" — the deleted double panel kept showing). A
// per-load query on mainJsPath forces the fresh bundle
// every time; canvaskit assets are content-stable.
try {
  var builds = (_flutter.buildConfig && _flutter.buildConfig.builds) || [];
  for (var i = 0; i < builds.length; i++) {
    if (builds[i].mainJsPath) {
      builds[i].mainJsPath +=
        (builds[i].mainJsPath.indexOf('?') >= 0 ? '&' : '?') +
        'v=' + Date.now();
    }
  }
} catch (e) {
  // Load anyway — cache-busting must never block startup.
}
_flutter.loader.load();
