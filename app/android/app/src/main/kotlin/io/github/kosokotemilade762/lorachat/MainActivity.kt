package io.github.kosokotemilade762.lorachat

import android.content.Context
import android.content.Intent
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "lorachat/heading")
            .setStreamHandler(HeadingStreamHandler(applicationContext))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        wakeForSos(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        wakeForSos(intent)
    }

    override fun onStop() {
        super.onStop()
        showOverLockScreen(false)
    }

    /**
     * Someone's SOS (DECISIONS #67): its full-screen notification opens the
     * app, which then shows over the lock screen and turns the screen on.
     * Only for SOS, and only until the app leaves the screen, so your chats
     * are never shown over the lock screen otherwise.
     */
    private fun wakeForSos(intent: Intent?) {
        val payload = intent?.getStringExtra("payload") ?: return
        if (intent.action == "SELECT_NOTIFICATION" && payload.startsWith("sos:")) {
            showOverLockScreen(true)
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
    private val rotation = FloatArray(9)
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
        SensorManager.getOrientation(rotation, orientation)
        val deg = ((Math.toDegrees(orientation[0].toDouble()) + declination + 360.0) % 360.0).toFloat()
        // Skip tiny changes so the Dart side isn't flooded.
        if (!last.isNaN() && Math.abs(deg - last) < 0.5f) return
        last = deg
        sink?.success(deg.toDouble())
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
}
