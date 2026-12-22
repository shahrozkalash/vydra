# Vydra — app (Stage 5)

The phone app itself: a Flutter shell carrying the six decided tabs
(Edit / Color & Image / Effects & Tracking / Audio / AI Studio /
Export & License), the locked Apple-clean dark design system, and the
`mobile_video_pro` plugin as the on-device export engine. Premium is
**Vydra Pass** (15-day device trial + store billing arrive in M5).

## What M1 is

Milestone 1 = **skeleton + build pipeline, no editing features yet**:

- Project-list home (empty state: "No projects yet" + New Project button;
  project creation arrives in M2).
- Editor shell: preview placeholder, bottom navigation with the six tabs,
  and a placeholder panel per tab listing its tools by their user-facing
  names (MODULES.md).
- Dark-only Material 3 theme built from the design tokens in
  `lib/theme.dart` (charcoal stage `#0E0E12`, frosted surfaces, radii
  16–20, Inter with platform fallback, one accent — electric violet
  `#8B7CFF` — reserved for the active tool and premium).
- A GitHub Actions workflow that builds a debug APK in the cloud.

Nothing is compiled on the development machine — its Gradle cannot run
(Java TCP is blocked there). Code is written here; CI compiles; the phone
(an Oppo F17) verifies.

## How to build

1. Create a GitHub repo whose root contains **both** `app/` and
   `flutter_plugin/` as siblings (the app's pubspec depends on the plugin
   by the relative path `../flutter_plugin/mobile_video_pro`). Pushing
   `editor-app/` as the repo root satisfies this.
2. GitHub only runs workflows from the **repo root**, so copy
   `app/.github/workflows/build-apk.yml` to `<repo-root>/.github/workflows/`
   and give the `flutter pub get` / `flutter build apk` / upload steps
   `working-directory: app` (the artifact path becomes
   `app/build/app/outputs/flutter-apk/app-debug.apk`).
   (If the repo root ever *is* `app/` itself, the workflow works as-is —
   but then the plugin must be vendored inside `app/` and the pubspec
   path adjusted.)
3. Push, or run the workflow manually (Actions → Build APK → Run
   workflow). When it finishes, download the **vydra-debug-apk** artifact
   and install the APK on the phone.

The workflow's "Fetch Gradle wrapper" step exists because this scaffold
is written by hand and ships without the Gradle wrapper binaries
(`gradlew`, `gradle-wrapper.jar`); it downloads the pinned Gradle 8.10.2
wrapper set on the first build only. Once someone runs `gradle wrapper`
or `flutter create .` on a machine with a working toolchain and commits
the generated files, that step can be deleted.

## Layout

```
lib/main.dart    App entry: project-list home + editor shell (six tabs)
lib/theme.dart   Design tokens + the dark-only Material 3 theme
android/         Minimal hand-written Gradle scaffold (Kotlin DSL)
.github/         The APK build workflow (see "How to build" above)
```

## Known M1 placeholders

- Launcher icon is a simple generated violet "V" — the real icon is an
  M6 (store readiness) item.
- Inter is named as the font family but the font files are not bundled
  yet; the platform fallback applies until they are added as assets.
- `applicationId` is `com.vydra.vydra`, a placeholder that can change
  freely any time before first publish.
- The `mobile_video_pro` plugin has never been compiled (static checks
  only, per its own connection report) — the first CI build is its first
  real test, and defects there are expected and fixable.

Eraser wired under Overlay/Photo Mask; spatial grade (Texture/Clarity/Dehaze) rides PhotoCompositeLayer.spatial.
