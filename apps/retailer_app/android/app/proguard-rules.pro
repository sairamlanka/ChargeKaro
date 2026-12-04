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
# Firebase auth.
-keep class com.google.firebase.** { *; }
-dontwarn com.google.firebase.**
# Razorpay checkout (from Razorpay's Android docs).
-keepclassmembers class * { @android.webkit.JavascriptInterface <methods>; }
-dontwarn com.razorpay.**
-keep class com.razorpay.** { *; }
-optimizations !method/inlining/
-keepclasseswithmembers class * { public void onPayment*(...); }
-keep class proguard.annotation.Keep
-keep class proguard.annotation.KeepClassMembers

# Release builds: remove Android log calls (ours and the libraries') so
# nothing is written to logcat. (MobSF "The App logs information".)
-assumenosideeffects class android.util.Log {
    public static boolean isLoggable(java.lang.String, int);
    public static int v(...);
    public static int d(...);
    public static int i(...);
    public static int w(...);
    public static int e(...);
    public static int wtf(...);
    public static java.lang.String getStackTraceString(java.lang.Throwable);
}
