package com.insdruva.app

import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import kotlin.math.atan2

/** Preview uses just the magnetic rotation vector. A relative yaw cannot orient a mapped floor. */
internal class IndoorHeading(private val manager: SensorManager) : EventChannel.StreamHandler, SensorEventListener {
    private var sink: EventChannel.EventSink? = null
    private val matrix = FloatArray(9)
    private val handler = Handler(Looper.getMainLooper())
    private var valid = false
    private var lastSent = 0L
    private val expire = Runnable { unavailable() }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        sink = events
        val sensor = manager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        if (sensor == null || !manager.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI))
            events.success(null)
    }

    override fun onCancel(arguments: Any?) {
        manager.unregisterListener(this)
        handler.removeCallbacks(expire)
        valid = false
        lastSent = 0
        sink = null
    }

    private fun unavailable() {
        if (valid) sink?.success(null)
        valid = false
    }

    override fun onSensorChanged(e: SensorEvent) {
        if (sink == null || e.sensor.type != Sensor.TYPE_ROTATION_VECTOR || e.values.size < 3) return
        val error = e.values.getOrNull(4)
        if (e.accuracy < SensorManager.SENSOR_STATUS_ACCURACY_MEDIUM ||
            (error != null && (!error.isFinite() || error > Math.toRadians(25.0)))) {
            unavailable()
            return
        }
        SensorManager.getRotationMatrixFromVector(matrix, e.values)
        val east = matrix[1].toDouble()
        val north = matrix[4].toDouble()
        if (!east.isFinite() || !north.isFinite() || east * east + north * north < 0.04) {
            unavailable()
            return
        }
        if (!valid || e.timestamp - lastSent >= 45_000_000L) {
            valid = true
            lastSent = e.timestamp
            handler.removeCallbacks(expire)
            handler.postDelayed(expire, 700)
            sink?.success(atan2(east, north))
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
        if (accuracy < SensorManager.SENSOR_STATUS_ACCURACY_MEDIUM) unavailable()
    }
}
