@file:Suppress("DEPRECATION")

package com.example.an_xin_ban

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.hardware.Camera
import android.media.AudioManager
import android.os.Bundle
import android.provider.Settings
import android.view.TextureView
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

class AccessibilityControls {
    private val cameraRequest = 53207
    private var pending: MethodChannel.Result? = null

    fun onPermission(activity: Activity, code: Int): Boolean {
        if (code != cameraRequest) return false
        val reply = pending ?: return false
        pending = null
        if (activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            reply.success("denied")
        } else {
            reply.success(runCatching { adjust(activity, "magnifier") }.getOrDefault("error"))
        }
        return true
    }

    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "anxinban/controls")
            .setMethodCallHandler { call, result ->
                if (call.method == "magnifier" &&
                    activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                    if (pending != null) {
                        result.success("error")
                    } else {
                        pending = result
                        runCatching { activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), cameraRequest) }
                            .onFailure { pending = null; result.success("error") }
                    }
                } else {
                    result.success(runCatching { adjust(activity, call.method) }.getOrDefault("error"))
                }
            }
    }

    private fun adjust(activity: Activity, action: String): String {
        when (action) {
            "volumeUp", "volumeDown" -> {
                val audio = activity.getSystemService(AudioManager::class.java)
                if (audio.isVolumeFixed) return "error"
                val stream = AudioManager.STREAM_MUSIC
                val before = audio.getStreamVolume(stream)
                val direction = if (action == "volumeUp") AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER
                audio.adjustStreamVolume(stream, direction, AudioManager.FLAG_SHOW_UI)
                if (audio.getStreamVolume(stream) == before) return "limit"
            }
            "brightnessUp", "brightnessDown", "brightnessReset" -> {
                val attrs = activity.window.attributes
                if (action == "brightnessReset") {
                    attrs.screenBrightness = -1f
                } else {
                    val current = attrs.screenBrightness.takeIf { it >= 0 } ?:
                        (Settings.System.getInt(activity.contentResolver, Settings.System.SCREEN_BRIGHTNESS, 128) / 255f)
                    val next = if (action == "brightnessUp") (current + .15f).coerceAtMost(1f)
                        else (current - .15f).coerceAtLeast(.1f).coerceAtMost(current)
                    if (current == next) return "limit"
                    attrs.screenBrightness = next
                }
                activity.window.attributes = attrs
            }
            "magnifier" -> activity.startActivity(Intent(activity, MagnifierActivity::class.java))
            else -> return "error"
        }
        return "ok"
    }
}

// Preview only. No image capture, storage or microphone access.
class MagnifierActivity : Activity(), TextureView.SurfaceTextureListener {
    private lateinit var preview: TextureView
    private lateinit var notice: TextView
    private var camera: Camera? = null
    private var active = false
    private var zoom = 2
    private var aspect = 1f
    private val buttons = mutableListOf<Button>()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val layout = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        layout.setOnApplyWindowInsetsListener { view, insets ->
            view.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
            insets
        }
        notice = TextView(this).apply { textSize = 21f; gravity = android.view.Gravity.CENTER }
        layout.addView(notice)
        preview = TextureView(this).apply { surfaceTextureListener = this@MagnifierActivity }
        layout.addView(preview, LinearLayout.LayoutParams(-1, 0, 1f))
        val bar = LinearLayout(this)
        for (factor in listOf(1, 2, 4, 0)) {
            val button = Button(this).apply {
                text = if (factor == 0) "關閉" else "$factor×"
                textSize = 21f
                minHeight = (68 * resources.displayMetrics.density).toInt()
                setOnClickListener {
                    if (factor == 0) finish() else { zoom = factor; resize() }
                }
            }
            if (factor != 0) buttons.add(button)
            bar.addView(button, LinearLayout.LayoutParams(0, -2, 1f))
        }
        layout.addView(bar)
        setContentView(layout)
    }

    private fun allowed() = checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    override fun onResume() { super.onResume(); active = true; start() }
    override fun onPause() { active = false; release(); super.onPause() }
    override fun onSurfaceTextureAvailable(s: SurfaceTexture, w: Int, h: Int) = start()
    override fun onSurfaceTextureSizeChanged(s: SurfaceTexture, w: Int, h: Int) = resize()
    override fun onSurfaceTextureUpdated(s: SurfaceTexture) {}
    override fun onSurfaceTextureDestroyed(s: SurfaceTexture): Boolean { release(); return true }

    private fun start() {
        if (!active || !preview.isAvailable || camera != null) return
        if (!allowed()) {
            notice.text = "請在設定允許安心 BAN 使用相機"
            return
        }
        try {
            val info = Camera.CameraInfo()
            val id = (0 until Camera.getNumberOfCameras()).first {
                Camera.getCameraInfo(it, info)
                info.facing == Camera.CameraInfo.CAMERA_FACING_BACK
            }
            val cam = Camera.open(id)
            camera = cam
            val params = cam.parameters
            if (params.supportedFocusModes?.contains(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE) == true) {
                params.focusMode = Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE
            }
            val size = params.supportedPreviewSizes.minByOrNull { abs(it.width - 1920) } ?: params.previewSize
            params.setPreviewSize(size.width, size.height)
            cam.parameters = params
            val rotation = (info.orientation - windowManager.defaultDisplay.rotation * 90 + 360) % 360
            aspect = if (rotation % 180 == 0) size.width.toFloat() / size.height else size.height.toFloat() / size.width
            cam.setDisplayOrientation(rotation)
            cam.setPreviewTexture(preview.surfaceTexture)
            cam.startPreview()
            notice.visibility = View.GONE
            resize()
        } catch (_: Exception) {
            release()
            notice.visibility = View.VISIBLE
            notice.text = "相機無法開啟，請關閉後再試"
        }
    }

    private fun resize() {
        val w = preview.width.toFloat()
        val h = preview.height.toFloat()
        if (w == 0f || h == 0f) return
        val ratio = aspect * h / w
        preview.setTransform(Matrix().apply {
            setScale(maxOf(1f, ratio) * zoom, maxOf(1f, 1f / ratio) * zoom, w / 2, h / 2)
        })
        buttons.forEachIndexed { index, button -> button.isEnabled = (1 shl index) != zoom }
    }

    private fun release() {
        camera?.let { runCatching { it.stopPreview() }; it.release() }
        camera = null
    }
}
