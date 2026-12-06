package io.github.kosokotemilade762.lorachat

import android.content.Context
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "lorachat/heading")
            .setStreamHandler(HeadingStreamHandler(applicationContext))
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
