package `in`.chargekaro.business_app

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import android.util.Base64
import android.view.WindowManager
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.IntegrityTokenRequest
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The `in.chargekaro/security` channel used by AppSecurity in shared_data:
 *  - setSecure: FLAG_SECURE on/off (blocks screenshots, screen recording and
 *    the recent-apps preview) while an OTP or payment screen is open.
 *  - checkDevice: a simple root / emulator check. LOG ONLY.
 *  - integrityToken: a Play Integrity token. LOG ONLY.
 */
object SecurityChannel {
    private const val NAME = "in.chargekaro/security"

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    val on = call.argument<Boolean>("on") == true
                    activity.runOnUiThread {
                        if (on) {
                            activity.window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                }
                "checkDevice" -> result.success(checkDevice(activity))
                "integrityToken" -> {
                    val nonce = call.argument<String>("nonce")
                    val project = call.argument<Number>("project")?.toLong() ?: 0L
                    if (nonce.isNullOrEmpty() || project == 0L) {
                        result.success(null)
                    } else {
                        try {
                            val encoded = Base64.encodeToString(nonce.toByteArray(), Base64.URL_SAFE or Base64.NO_WRAP)
                            IntegrityManagerFactory.create(activity.applicationContext)
                                .requestIntegrityToken(
                                    IntegrityTokenRequest.builder().setNonce(encoded).setCloudProjectNumber(project).build(),
                                )
                                .addOnSuccessListener { result.success(it.token()) }
                                .addOnFailureListener { result.success(null) }
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun checkDevice(activity: Activity): Map<String, Any> {
        val signals = mutableListOf<String>()
        val suPaths = listOf(
            "/system/bin/su", "/system/xbin/su", "/sbin/su", "/system/su", "/system/bin/.ext/su",
            "/system/usr/we-need-root/su", "/data/local/su", "/data/local/bin/su", "/data/local/xbin/su",
            "/su/bin/su", "/system/app/Superuser.apk", "/system/xbin/daemonsu",
        )
        if (suPaths.any { File(it).exists() }) signals.add("su_binary")
        if (Build.TAGS?.contains("test-keys") == true) signals.add("test_keys")
        val rootApps = listOf(
            "com.topjohnwu.magisk", "eu.chainfire.supersu", "com.koushikdutta.superuser",
            "com.noshufou.android.su", "com.kingroot.kinguser", "me.weishu.kernelsu",
        )
        val pm = activity.packageManager
        for (p in rootApps) {
            try {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(p, 0)
                signals.add("root_app")
                break
            } catch (e: PackageManager.NameNotFoundException) {
            } catch (e: Exception) {
            }
        }
        if (File("/sbin/.magisk").exists() || File("/data/adb/magisk").exists()) signals.add("magisk")
        val emulator = Build.FINGERPRINT.startsWith("generic") ||
            Build.FINGERPRINT.contains("emulator") ||
            Build.MODEL.contains("Emulator") ||
            Build.MODEL.contains("Android SDK built for") ||
            Build.HARDWARE.contains("goldfish") ||
            Build.HARDWARE.contains("ranchu") ||
            Build.PRODUCT.contains("sdk") ||
            Build.MANUFACTURER.contains("Genymotion")
        return mapOf("rooted" to signals.isNotEmpty(), "signals" to signals.distinct(), "emulator" to emulator)
    }
}
