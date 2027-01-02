package io.github.kosokotemilade762.lorachat

import android.app.Activity
import android.app.Notification
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.provider.MediaStore
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.os.Handler
import android.os.Looper
import android.os.Bundle
import android.view.Display
import android.view.Surface
import android.view.WindowManager
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.display.DisplayManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "lorachat/heading")
            .setStreamHandler(HeadingStreamHandler(applicationContext))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lorachat/alerts")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canFullScreen" -> result.success(canFullScreen())
                    "openFullScreenSettings" -> {
                        openFullScreenSettings()
                        result.success(null)
                    }
                    // No screenshots, and blank in the app switcher.
                    "setPrivateScreen" -> {
                        val secure = WindowManager.LayoutParams.FLAG_SECURE
                        if (call.arguments == true) window.addFlags(secure) else window.clearFlags(secure)
                        result.success(null)
                    }
                    // The last SOS alert is about to close: lock the app again.
                    "sosAlertGone" -> {
                        showOverLockScreen(false)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lorachat/background")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> result.success(BoardLinkService.show(applicationContext, call.arguments as String))
                    "hide" -> {
                        BoardLinkService.hide(applicationContext)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        widgets = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lorachat/widgets").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> {
                        HomeWidgets.save(applicationContext, call.arguments as String)
                        result.success(null)
                    }
                    "add" -> result.success(HomeWidgets.add(applicationContext, call.arguments as String))
                    // The widget that opened the app, asked once at start-up.
                    "takeRoute" -> {
                        result.success(widgetRoute)
                        widgetRoute = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lorachat/thumbnail")
            .setMethodCallHandler { call, result ->
                if (call.method == "pickImage") {
                    pickImage(result)
                    return@setMethodCallHandler
                }
                if (call.method != "encodeWebp") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val source = call.argument<ByteArray>("source")
                val maxSide = call.argument<Int>("maxSide") ?: 64
                val quality = call.argument<Int>("quality") ?: 60
                if (source == null) {
                    result.error("bad_args", "no source", null)
                    return@setMethodCallHandler
                }
                // Decoding a big photo takes a moment: do it off the UI thread.
                thumbnailWorker.execute {
                    val out = try {
                        Thumbnails.encodeWebp(source, maxSide, quality)
                    } catch (e: Exception) {
                        null
                    }
                    mainHandler.post {
                        if (out == null) result.error("encode_failed", "could not make a thumbnail", null)
                        else result.success(out)
                    }
                }
            }
    }

    private var widgets: MethodChannel? = null
    private var widgetRoute: String? = null

    private fun routeOf(intent: Intent?): String? =
        if (intent?.action == HomeWidgets.ACTION_OPEN) intent.data?.schemeSpecificPart else null

    override fun onDestroy() {
        if (isFinishing) HomeWidgets.markClosed(applicationContext)
        // The Bluetooth link ends with this screen: nothing left to keep going.
        BoardLinkService.hide(applicationContext)
        super.onDestroy()
    }

    /** Android 14+ lets the user refuse full-screen alerts (DECISIONS #92). */
    private fun canFullScreen(): Boolean {
        if (Build.VERSION.SDK_INT < 34) return true
        return getSystemService(NotificationManager::class.java).canUseFullScreenIntent()
    }

    private fun openFullScreenSettings() {
        if (Build.VERSION.SDK_INT < 34) return
        try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                    Uri.parse("package:$packageName"),
                ),
            )
        } catch (e: ActivityNotFoundException) {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")),
            )
        }
    }

    private val thumbnailWorker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pickResult: MethodChannel.Result? = null

    /**
     * Lets the user choose one photo with Android's own picker and returns its
     * bytes (null if they cancel). Android 13+ has the system photo picker,
     * which needs no storage permission; older phones get the document picker.
     */
    private fun pickImage(result: MethodChannel.Result) {
        pickResult?.success(null) // a picker that never came back
        pickResult = result
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*") // else videos too
        } else {
            Intent(Intent.ACTION_GET_CONTENT)
                .setType("image/*")
                .addCategory(Intent.CATEGORY_OPENABLE)
        }
        try {
            startActivityForResult(intent, PICK_IMAGE)
        } catch (e: Exception) {
            pickResult = null
            result.error("no_picker", "no photo picker on this phone", null)
        }
    }

    @Deprecated("FlutterActivity still routes results through this")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_IMAGE) return
        val result = pickResult ?: return
        pickResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        thumbnailWorker.execute {
            val bytes = try {
                contentResolver.openInputStream(uri)?.use { input ->
                    // Big enough for any phone photo; refuse anything silly.
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(64 * 1024)
                    var total = 0
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                        if (total > MAX_PICK_BYTES) return@use null
                        out.write(buf, 0, n)
                    }
                    out.toByteArray()
                }
            } catch (e: Exception) {
                null
            }
            mainHandler.post {
                if (bytes == null) result.error("read_failed", "could not read that photo", null)
                else result.success(bytes)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // A rotated or restored activity keeps its old intent: only a new start counts.
        if (savedInstanceState == null) widgetRoute = routeOf(intent)
        super.onCreate(savedInstanceState)
        wakeForSos(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        wakeForSos(intent)
        routeOf(intent)?.let { widgets?.invokeMethod("open", it) }
    }

    override fun onStop() {
        super.onStop()
        showOverLockScreen(false)
    }

    /**
     * Someone's SOS (DECISIONS #88): its full-screen notification opens the
     * app, which then shows over the lock screen and turns the screen on.
     * Only for SOS, and only until the alert closes ("sosAlertGone") or the
     * app leaves the screen, so your chats are never shown over the lock
     * screen. Any app can send this intent, so it only counts while our own
     * SOS notification is really up.
     */
    private fun wakeForSos(intent: Intent?) {
        val payload = intent?.getStringExtra("payload") ?: return
        if (intent.action == "SELECT_NOTIFICATION" && payload.startsWith("sos:") && sosIsShowing()) {
            showOverLockScreen(true)
        }
    }

    private fun sosIsShowing(): Boolean =
        getSystemService(NotificationManager::class.java).activeNotifications.any {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                it.notification.channelId == SOS_CHANNEL
            } else {
                it.notification.category == Notification.CATEGORY_ALARM
            }
        }

    private fun showOverLockScreen(on: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
            setTurnScreenOn(on)
        } else {
            @Suppress("DEPRECATION")
            val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (on) window.addFlags(flags) else window.clearFlags(flags)
        }
    }

    companion object {
        private const val PICK_IMAGE = 4207

        /** PluginNotificationSink's channel for SOS alerts. */
        private const val SOS_CHANNEL = "sos_v1"
        private const val MAX_PICK_BYTES = 40 * 1024 * 1024
    }
}

/**
 * Thumbnails for DM images (DECISIONS #67/#68): decode any photo Android can
 * read, scale it so the longest side is maxSide pixels, and encode lossy WebP.
 */
object Thumbnails {
    fun encodeWebp(source: ByteArray, maxSide: Int, quality: Int): ByteArray? {
        val full = decode(source, maxSide) ?: return null
        val scale = maxSide.toFloat() / maxOf(full.width, full.height)
        val w = maxOf(1, Math.round(full.width * minOf(1f, scale)))
        val h = maxOf(1, Math.round(full.height * minOf(1f, scale)))
        val small = Bitmap.createScaledBitmap(full, w, h, true)
        val out = ByteArrayOutputStream()
        @Suppress("DEPRECATION")
        val format = if (Build.VERSION.SDK_INT >= 30) Bitmap.CompressFormat.WEBP_LOSSY
                     else Bitmap.CompressFormat.WEBP  // lossy below quality 100
        if (!small.compress(format, quality.coerceIn(1, 99), out)) return null
        return out.toByteArray()
    }

    // Decodes at a reduced size straight away (a 12 MP photo would need ~48 MB).
    // ImageDecoder (Android 9+) also applies the photo's EXIF rotation.
    private fun decode(source: ByteArray, maxSide: Int): Bitmap? {
        if (Build.VERSION.SDK_INT >= 28) {
            val src = ImageDecoder.createSource(ByteBuffer.wrap(source))
            return ImageDecoder.decodeBitmap(src) { decoder, info, _ ->
                val big = maxOf(info.size.width, info.size.height)
                var sample = 1
                while (big / (sample * 2) >= maxSide * 2) sample *= 2
                decoder.setTargetSampleSize(sample)
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(source, 0, source.size, bounds)
        val big = maxOf(bounds.outWidth, bounds.outHeight)
        if (big <= 0) return null
        var sample = 1
        while (big / (sample * 2) >= maxSide * 2) sample *= 2
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        return BitmapFactory.decodeByteArray(source, 0, source.size, opts)
    }
}

/**
 * Compass heading for the Find screen (DECISIONS #58), in degrees clockwise
 * from true north. Uses the rotation-vector sensor (gyro + compass fused by
 * Android) and adds the magnetic declination for where the phone is.
 */
class HeadingStreamHandler(context: Context) : EventChannel.StreamHandler, SensorEventListener {
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var sink: EventChannel.EventSink? = null
    private var declination = 0f
    private var last = Float.NaN
    private val displays = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val rotation = FloatArray(9)
    private val turned = FloatArray(9)
    private val orientation = FloatArray(3)

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val sensor = sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        if (sensor == null) {
            events.error("unavailable", "This phone has no compass", null)
            return
        }
        val args = arguments as? Map<*, *>
        val lat = (args?.get("lat") as? Number)?.toFloat()
        val lon = (args?.get("lon") as? Number)?.toFloat()
        declination = if (lat != null && lon != null) {
            GeomagneticField(lat, lon, 0f, System.currentTimeMillis()).declination
        } else {
            0f
        }
        sink = events
        last = Float.NaN
        sensors.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
    }

    override fun onCancel(arguments: Any?) {
        sensors.unregisterListener(this)
        sink = null
    }

    override fun onSensorChanged(event: SensorEvent) {
        // Some older phones report 5 values; this call wants at most 4.
        val v = if (event.values.size > 4) event.values.copyOf(4) else event.values
        SensorManager.getRotationMatrixFromVector(rotation, v)
        // The sensor counts from the phone's own top; the Find arrow needs the
        // top of the screen, which is another side when the phone is on its side.
        val (x, y) = when (displays.getDisplay(Display.DEFAULT_DISPLAY)?.rotation) {
            Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
            Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
            Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
            else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
        }
        SensorManager.remapCoordinateSystem(rotation, x, y, turned)
        SensorManager.getOrientation(turned, orientation)
        val deg = ((Math.toDegrees(orientation[0].toDouble()) + declination + 360.0) % 360.0).toFloat()
        // Skip tiny changes so the Dart side isn't flooded.
        if (!last.isNaN() && Math.abs(deg - last) < 0.5f) return
        last = deg
        sink?.success(deg.toDouble())
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
}
