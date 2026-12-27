package com.example.an_xin_ban

import android.content.ComponentCallbacks2
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.provider.Settings
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
  private val controls = AccessibilityControls()

  override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
    if (!controls.onPermission(this, code)) {
      super.onRequestPermissionsResult(code, permissions, results)
    }
  }

  private var widgetChannel: MethodChannel? = null

  // The home-screen widget button that opened the app, until Flutter takes it.
  private var widgetAction: String? = null
  private var widgetActionAt = 0L

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    // Not again when the activity is only recreated.
    if (savedInstanceState == null) noteWidgetAction(intent)
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    if (noteWidgetAction(intent)) widgetChannel?.invokeMethod("tapped", null)
  }

  private fun noteWidgetAction(intent: Intent?): Boolean {
    val action = intent?.action ?: return false
    if (action != QuickTalkWidget.ACTION_LISTEN && action != QuickTalkWidget.ACTION_HELP && !action.startsWith(QuickTalkWidget.FAMILY_PREFIX)) return false
    // Reopened from the recent apps: the old tap is not asked for again.
    if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return false
    widgetAction = action
    widgetActionAt = SystemClock.elapsedRealtime()
    return true
  }

  /** "listen" or "help" for a widget tap of the last minute, or null. */
  fun widgetTap(take: Boolean): String? {
    val fresh = SystemClock.elapsedRealtime() - widgetActionAt < 60_000
    val tap = when (widgetAction.takeIf { fresh }) {
      QuickTalkWidget.ACTION_LISTEN -> "listen"
      QuickTalkWidget.ACTION_HELP -> "help"
      else -> widgetAction?.takeIf { fresh && it.startsWith(QuickTalkWidget.FAMILY_PREFIX) }
        ?.let { "family:" + it.removePrefix(QuickTalkWidget.FAMILY_PREFIX) }
    }
    if (take) widgetAction = null
    return tap
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    TorchControl.register(this, flutterEngine)
    controls.register(this, flutterEngine)
    AppLauncher.register(this, flutterEngine)
    widgetChannel = QuickTalkWidget.register(this, flutterEngine)
    // Read only: no changes to radio settings and no new runtime permission.
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "anxinban/network")
      .setMethodCallHandler { call, result ->
        if (call.method != "radioState") {
          result.notImplemented()
        } else {
          val airplane = runCatching {
            Settings.Global.getInt(contentResolver, Settings.Global.AIRPLANE_MODE_ON) != 0
          }.getOrNull()
          val wifi = runCatching {
            (applicationContext.getSystemService(WIFI_SERVICE) as WifiManager).isWifiEnabled
          }.getOrNull()
          result.success(mapOf("airplane" to airplane, "wifi" to wifi))
        }
      }

    val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "anxinban/breeze")
    val main = Handler(Looper.getMainLooper())
    val speech = recognizer ?: BreezeRecognizer(applicationContext).also { recognizer = it }
    val bge = BgeEncoder(applicationContext)
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "anxinban/bge")
      .setMethodCallHandler { call, result ->
        if (call.method != "embed") {
          result.notImplemented()
          return@setMethodCallHandler
        }
        val ids = call.argument<List<Int>>("ids")
        val mask = call.argument<List<Int>>("mask")
        if (ids == null || mask == null || ids.size != 512 || mask.size != 512 ||
          ids.any { it !in 0..21127 } || mask.any { it !in 0..1 }) {
          result.error("bge_input", "Invalid encoder input", null)
          return@setMethodCallHandler
        }
        speechExecutor.execute {
          val embedding = runCatching {
            speech.releaseModel()
            bge.embed(ids.toIntArray(), mask.toIntArray())
          }
          main.post {
            embedding.fold(
              onSuccess = { result.success(it) },
              onFailure = { result.error("bge", "Guide encoder unavailable", null) }
            )
          }
        }
      }
    val reportProgress = { percent: Int ->
      main.post { channel.invokeMethod("downloadProgress", percent) }
      Unit
    }
    channel.setMethodCallHandler { call, result ->
      when (call.method) {
        // With these two the UI can ask before the large download and show
        // whether it would use mobile data, instead of it starting unasked.
        "modelStatus" -> result.success(speech.modelStatus() + ("network" to networkKind()))
        "downloadModel" -> {
          window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
          speechExecutor.execute {
            val error = runCatching { speech.ensureModel(reportProgress) }.exceptionOrNull()
            main.post {
              window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
              channel.invokeMethod("downloadProgress", null)
              if (error == null) result.success(null)
              else result.error("download", error.message, null)
            }
          }
        }
        "transcribe" -> {
          val path = call.arguments as? String
          if (path == null) {
            result.notImplemented()
            return@setMethodCallHandler
          }
          speechExecutor.execute {
            try {
              if (speech.modelStatus()["ready"] != true) throw SpeechError("請先下載語音模型。")
              main.post { channel.invokeMethod("downloadProgress", null) }
              val text = speech.transcribe(path)
              main.post { result.success(text) }
            } catch (e: Throwable) {
              main.post {
                channel.invokeMethod("downloadProgress", null)
                result.error("speech", e.message, null)
              }
            }
          }
        }
        else -> result.notImplemented()
      }
    }
  }

  /** "none", "metered" (mobile data) or "unmetered" (usually Wi-Fi). */
  private fun networkKind(): String {
    val manager = getSystemService(ConnectivityManager::class.java) ?: return "none"
    val capabilities = manager.getNetworkCapabilities(manager.activeNetwork) ?: return "none"
    return when {
      !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "none"
      capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) -> "unmetered"
      else -> "metered"
    }
  }

  // Like iOS's memory warning: drop the ~1.6 GB model when the system needs memory.
  override fun onTrimMemory(level: Int) {
    super.onTrimMemory(level)
    if (level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND) {
      speechExecutor.execute { recognizer?.releaseModel() }
    }
  }

  companion object {
    // LiteRT model creation and inference must stay on one thread.
    private val speechExecutor = Executors.newSingleThreadExecutor()
    // Kept across activity recreation so the loaded model is reused.
    private var recognizer: BreezeRecognizer? = null
  }
}
