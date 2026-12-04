# R8 rules for release builds (code shrinking + obfuscation).
# Flutter embedding and plugins.
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**
# Flutter references Play Core deferred components even when unused.
-dontwarn com.google.android.play.core.splitcompat.**
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**
# Play Integrity (SecurityChannel.kt).
-keep class com.google.android.play.core.integrity.** { *; }
# Keep line numbers for crash reports, hide source file names.
-keepattributes SourceFile,LineNumberTable,Signature,*Annotation*,InnerClasses,EnclosingMethod
-renamesourcefileattribute SourceFile

# flutter_local_notifications stores scheduled notifications with Gson.
-keep class com.dexterous.** { *; }
-keep class com.google.gson.** { *; }
-keep class * extends com.google.gson.TypeAdapter
# Firebase messaging.
-keep class com.google.firebase.** { *; }
-dontwarn com.google.firebase.**
# mobile_scanner (ML Kit).
-keep class com.google.mlkit.** { *; }
-dontwarn com.google.mlkit.**
