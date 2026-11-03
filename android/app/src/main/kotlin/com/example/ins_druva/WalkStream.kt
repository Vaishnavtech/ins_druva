package com.insdruva.app

import android.content.Context
import android.content.Intent
import android.hardware.*
import android.os.*
import io.flutter.plugin.common.EventChannel
import java.util.ArrayDeque
import kotlin.math.sqrt

internal class WalkStream(private val context: Context) : EventChannel.StreamHandler {
    private val ui = Handler(Looper.getMainLooper())
    private val manager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var active: Session? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        val options = arguments as? Map<*, *>
        val pathHz = (options?.get("pathHz") as? Int)?.takeIf { it in listOf(10,20,40) } ?: 10
        val headingHz = (options?.get("headingHz") as? Int)?.takeIf { it in listOf(0,10,20,40) } ?: 0
        val session = Session(events, pathHz, headingHz)
        active = session
        try {
            val service = Intent(context, WalkService::class.java)
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(service) else context.startService(service)
            session.start()
        } catch (e: RuntimeException) {
            events.error("start", e.message, null)
            onCancel(null)
        }
    }

    override fun onCancel(arguments: Any?) {
        active?.stop()
        active = null
        context.stopService(Intent(context, WalkService::class.java))
    }

    private data class Sample(val t: Long, val v: FloatArray)
    private inner class Session(val events: EventChannel.EventSink, pathHz: Int, headingHz: Int) : SensorEventListener {
        val thread = HandlerThread("Walk sensors").apply { start() }
        val worker = Handler(thread.looper)
        val models = WalkModels(context, pathHz, headingHz)
        @Volatile var stopped = false
        val rotation = manager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            ?: manager.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
        val queues = List(3) { ArrayDeque<Sample>() }
        var next = 0L
        var lastBearingPacket = 0L
        var phoneAngle: Double? = null
        var epoch = 0
        var lastOutput = 0L
        val watchdog = object : Runnable {
            override fun run() {
                if (stopped) return
                if (SystemClock.elapsedRealtime() - lastOutput > 6000) fail("Motion readings interrupted. Resume when sensors are available.")
                else worker.postDelayed(this, 2000)
            }
        }

        fun start() { worker.post {
            try {
                if (stopped) return@post
                models.load()
                for (sensor in listOf(manager.getDefaultSensor(Sensor.TYPE_GYROSCOPE),
                    manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER), rotation)) {
                    require(sensor != null && manager.registerListener(this, sensor, 5000, worker)) {
                        "This phone needs a gyroscope, accelerometer and rotation sensor."
                    }
                }
                lastOutput = SystemClock.elapsedRealtime()
                worker.postDelayed(watchdog, 6000)
            } catch (e: Exception) { fail(e.message ?: "Could not load walk models.") }
            catch (e: LinkageError) { fail("Walk inference is unavailable on this processor.") }
        } }

        fun stop() {
            stopped = true
            worker.post { manager.unregisterListener(this); worker.removeCallbacks(watchdog); models.close(); thread.quitSafely() }
        }
        fun fail(message: String) {
            stopped = true
            ui.post { if (active === this) { events.error("walk", message, null); onCancel(null) } }
        }
        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        override fun onSensorChanged(event: SensorEvent) {
            if (stopped) return
            try {
                val axis = when (event.sensor.type) {
                    Sensor.TYPE_GYROSCOPE -> 0
                    Sensor.TYPE_ACCELEROMETER -> 1
                    else -> 2
                }
                val q = queues[axis]
                if (q.isNotEmpty()) {
                    val gap = event.timestamp - q.last.t
                    if (gap <= 0) return
                    if (gap > 150_000_000L || q.size > 200) {
                        queues.forEach { it.clear() }; models.reset(); next = 0; epoch++
                    }
                }
                val values = if (axis == 2) FloatArray(4).also {
                    SensorManager.getQuaternionFromVector(it, event.values)
                } else event.values.copyOf(3)
                q.add(Sample(event.timestamp, values))
                if (queues.any { it.size < 2 }) return
                if (next == 0L) next = queues.maxOf { it.first.t }
                while (queues.all { it.last.t >= next }) {
                    val gyro = interpolate(queues[0], next)
                    val accel = interpolate(queues[1], next)
                    val quat = interpolate(queues[2], next)
                    val norm = sqrt(quat.sumOf { (it * it).toDouble() }).toFloat()
                    val matrix = FloatArray(9)
                    SensorManager.getRotationMatrixFromVector(matrix, floatArrayOf(quat[1]/norm, quat[2]/norm, quat[3]/norm, quat[0]/norm))
                    val features = FloatArray(6) { index ->
                        val v = if (index < 3) gyro else accel
                        val row = index % 3 * 3
                        matrix[row]*v[0] + matrix[row+1]*v[1] + matrix[row+2]*v[2]
                    }
                    // The second matrix column is the phone top edge in world coordinates.
                    val east = matrix[1].toDouble()
                    val north = matrix[4].toDouble()
                    if (east*east + north*north > 0.04) phoneAngle = kotlin.math.atan2(east,north)
                    val output = models.add(features)
                    if (output != null || next - lastBearingPacket >= 25_000_000L) {
                        val packet = listOf(next, epoch, output?.get(0)?.toDouble(), output?.get(1)?.toDouble(),
                            models.bodyAngle, phoneAngle)
                        if (output != null) lastOutput = SystemClock.elapsedRealtime()
                        lastBearingPacket = next
                        ui.post { if (active === this && !stopped) events.success(packet) }
                    }
                    next += 5_000_000L
                }
            } catch (e: Exception) { fail(e.message ?: "Motion inference interrupted.") }
        }
        private fun interpolate(q: ArrayDeque<Sample>, t: Long): FloatArray {
            var first = q.removeFirst()
            while (q.size > 1 && q.first.t <= t) first = q.removeFirst()
            val second = q.first
            q.addFirst(first)
            val a = first.v
            val b = second.v
            val fraction = ((t - first.t).toDouble() / (second.t - first.t)).toFloat()
            val sign = if (a.size == 4 && a.indices.sumOf { (a[it]*b[it]).toDouble() } < 0) -1 else 1
            return FloatArray(a.size) { a[it] + fraction * (sign*b[it] - a[it]) }
        }
    }
}
