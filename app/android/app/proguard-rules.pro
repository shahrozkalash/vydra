# Vydra release rules (M5 P5). R8 runs on release builds only.
# Flutter + the mobile_video_pro plugin reach native code and
# platform channels reflectively; keep the entry points R8
# would otherwise rename or strip.
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class dev.mobilevideopro.** { *; }
# ONNX Runtime (the Cutout brain) loads models via JNI.
-keep class ai.onnxruntime.** { *; }
# Media3 transformer/exporter internals are reflection-heavy.
-keep class androidx.media3.** { *; }
# Play Billing entry points.
-keep class com.android.billingclient.** { *; }
