# R8 keep rules for the ImageFind Android app.
#
# The Flutter Gradle plugin enables R8 minification + shrinking for release
# builds (see FlutterPlugin.kt: isMinifyEnabled = true) and only injects
# flutter_proguard_rules.pro. package:media_kit reaches its native libraries
# (libmpv.so, libmediakitandroidhelper.so) through JNI and reflection, so the
# plugin entry points and every JNI-visible member must survive shrinking.

# media_kit's Android plugin publishes the JNI JavaVM that the Dart side waits
# for (`MediaKitLibsAndroidVideoPlugin`, `MediaKitAndroidHelper`).
-keep class com.alexmercerind.** { *; }
-dontwarn com.alexmercerind.**

# Standard JNI rule: never rename native methods or the classes declaring them.
-keepclasseswithmembernames class * {
    native <methods>;
}

# Honour @Keep annotated members even when R8 cannot see a Java caller.
-keepclassmembers class * {
    @androidx.annotation.Keep *;
}
