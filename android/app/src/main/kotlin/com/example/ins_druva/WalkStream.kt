package com.insdruva.app

import android.content.Context
import android.content.Intent
import android.hardware.*
import android.os.*
import io.flutter.plugin.common.EventChannel
import java.util.ArrayDeque
import kotlin.math.sqrt

internal fun walkFeatures(matrix: FloatArray, gyro: FloatArray, accel: FloatArray) =
    FloatArray(6) { index ->
        val v = if (index < 3) gyro else accel
        val row = index % 3 * 3
        matrix[row]*v[0] + matrix[row+1]*v[1] + matrix[row+2]*v[2]
    }

internal class WalkStream(private val context: Context) : EventChannel.StreamHandler {
    private val ui = Handler(Looper.getMainLooper())
    private val manager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var active: Session? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        val options = arguments as? Map<*, *>
        val pathHz = (options?.get("pathHz") as? Int)?.takeIf { it in listOf(10,20,40) } ?: 10
        val headingHz = (options?.get("headingHz") as? Int)?.takeIf { it in listOf(0,10,20,40) } ?: 10
        val session = Session(events, pathHz, headingHz, (options?.get("captureId") as? Number)?.toLong(),
            options?.get("indoor") == true)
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

    private data class Sample(val t: Long, val v: FloatArray, val compassUsable: Boolean = false)
    private inner class Session(val events: EventChannel.EventSink, val pathHz: Int, val headingHz: Int,
        val captureId: Long?, val indoor: Boolean) : SensorEventListener {
        val thread = HandlerThread("Walk sensors").apply { start() }
        val worker = Handler(thread.looper)
        val models = WalkModels(context, pathHz, headingHz)
        val stepLength = context.getSharedPreferences("ins_instruments", Context.MODE_PRIVATE)
            .getFloat("stride", 0.70f).toDouble()
        val motion = WalkMotion(stepLength)
        @Volatile var stopped = false
        val rotation = manager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            ?: manager.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
        val queues = List(3) { ArrayDeque<Sample>() }
        var trace: java.io.BufferedWriter? = null
        var raw: java.io.BufferedWriter? = null
        inline fun captureIo(write: () -> Unit) {
            try { write() } catch (e: java.io.IOException) {
                for (writer in listOf(raw, trace)) runCatching { writer?.close() }
                raw = null
                trace = null
                ui.post { if (active === this && !stopped)
                    events.success(mapOf("traceWarning" to "Sensor trace interrupted. Walk tracking continues.")) }
            }
        }
        fun openCapture() {
            val id = captureId ?: return
            val dir = java.io.File(context.getExternalFilesDir(null) ?: context.filesDir,
                "walk-traces/$id/${SystemClock.elapsedRealtimeNanos()}")
            if (!dir.mkdirs()) throw java.io.IOException("Could not create the walk trace folder.")
            trace = dir.resolve("samples.csv").bufferedWriter()
            raw = dir.resolve("sensors.csv").bufferedWriter()
            dir.resolve("settings.txt").writeText("pathHz=$pathHz\nheadingHz=$headingHz\nrotationType=${rotation?.type}\nstepLength=$stepLength\n")
            trace!!.appendLine("t_ns,epoch,gx,gy,gz,ax,ay,az,vx,vy,phone,body,raw_vx,raw_vy")
            raw!!.appendLine("t_ns,type,x,y,z,w,accuracy,heading_accuracy_rad")
            manager.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)?.let {
                manager.registerListener(this, it, SensorManager.SENSOR_DELAY_GAME, worker)
            }
            val alternate = manager.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            if (alternate != null && alternate.type != rotation?.type)
                manager.registerListener(this, alternate, 5000, worker)
        }
        var next = 0L
        var lastBearingPacket = 0L
        var phoneAngle: Double? = null
        var phoneAngleNs: Long? = null
        var epoch = 0
        var lastOutput = 0L
        var lastVelocityNs: Long? = null
        val watchdog = object : Runnable {
            override fun run() {
                if (stopped) return
                if (SystemClock.elapsedRealtime() - lastOutput > 6000) fail(
                    "Motion readings interrupted. Resume when sensors are available.",
                    lastVelocityNs?.let { SystemClock.elapsedRealtimeNanos() - it }
                )
                else worker.postDelayed(this, 2000)
            }
        }

        fun start() { worker.post {
            try {
                if (stopped) return@post
                models.load()
                captureIo { openCapture() }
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
            worker.post {
                manager.unregisterListener(this)
                worker.removeCallbacks(watchdog)
                for (writer in listOf(raw, trace)) {
                    try { writer?.close() } catch (e: java.io.IOException) {
                        android.util.Log.e("WalkTrace", "Could not finish sensor trace", e)
                    }
                }
                models.close()
                thread.quitSafely()
            }
        }
        fun fail(message: String, missingNs: Long? = null) {
            stopped = true
            ui.post { if (active === this) { events.error("walk", message, missingNs); onCancel(null) } }
        }
        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        override fun onSensorChanged(event: SensorEvent) {
            if (stopped) return
            try {
                raw?.let { writer ->
                    val v = event.values
                    val orientation = event.sensor.type == Sensor.TYPE_GAME_ROTATION_VECTOR ||
                        event.sensor.type == Sensor.TYPE_ROTATION_VECTOR
                    val w = if (orientation) v.getOrNull(3) ?: sqrt((1f-v[0]*v[0]-v[1]*v[1]-v[2]*v[2]).coerceAtLeast(0f)) else null
                    val headingAccuracy = if (event.sensor.type == Sensor.TYPE_ROTATION_VECTOR) v.getOrNull(4) else null
                    captureIo { writer.appendLine("${event.timestamp},${event.sensor.type},${v[0]},${v[1]},${v[2]},${w ?: ""},${event.accuracy},${headingAccuracy ?: ""}") }
                }
                if (event.sensor.type == Sensor.TYPE_GAME_ROTATION_VECTOR && event.sensor.type != rotation?.type) return
                val axis = when (event.sensor.type) {
                    Sensor.TYPE_GYROSCOPE -> 0
                    Sensor.TYPE_ACCELEROMETER -> 1
                    rotation?.type -> 2
                    else -> return
                }
                val q = queues[axis]
                if (q.isNotEmpty()) {
                    val gap = event.timestamp - q.last.t
                    if (gap <= 0) return
                    if (gap > 150_000_000L || q.size > 200) {
                        queues.forEach { it.clear() }; models.reset(); motion.reset(); next = 0; epoch++
                        phoneAngleNs = null
                    }
                }
                val values = if (axis == 2) FloatArray(4).also {
                    SensorManager.getQuaternionFromVector(it, event.values)
                } else event.values.copyOf(3)
                val magnetic = rotation?.type == Sensor.TYPE_ROTATION_VECTOR
                val errorRad = if (axis == 2 && magnetic) event.values.getOrNull(4) else null
                val compassUsable = axis == 2 && magnetic &&
                    event.accuracy >= SensorManager.SENSOR_STATUS_ACCURACY_MEDIUM &&
                    (errorRad == null || errorRad < 0 || errorRad <= Math.toRadians(25.0))
                q.add(Sample(event.timestamp, values, compassUsable))
                if (queues.any { it.size < 2 }) return
                if (next == 0L) next = queues.maxOf { it.first.t }
                while (queues.all { it.last.t >= next }) {
                    val gyro = interpolate(queues[0], next)
                    val accel = interpolate(queues[1], next)
                    val quat = interpolate(queues[2], next)
                    val norm = sqrt(quat.sumOf { (it * it).toDouble() }).toFloat()
                    val matrix = FloatArray(9)
                    SensorManager.getRotationMatrixFromVector(matrix, floatArrayOf(quat[1]/norm, quat[2]/norm, quat[3]/norm, quat[0]/norm))
                    val features = walkFeatures(matrix, gyro, accel)
                    // The second matrix column is the phone top edge in world coordinates.
                    val east = matrix[1].toDouble()
                    val north = matrix[4].toDouble()
                    if (east*east + north*north > 0.04) {
                        phoneAngle = kotlin.math.atan2(east,north)
                        phoneAngleNs = next
                    }
                    val output = models.add(features)
                    motion.observe(next, features)
                    val rawX = output?.get(0)
                    val rawY = output?.get(1)
                    if (output != null) {
                        motion.correct(next, output, models.bodyAngle)
                        lastVelocityNs = next
                    }
                    trace?.let { writer -> captureIo { writer.appendLine("$next,$epoch,${features.joinToString(",")},${output?.get(0) ?: ""},${output?.get(1) ?: ""},${phoneAngle ?: ""},${models.bodyAngle ?: ""},${rawX ?: ""},${rawY ?: ""}") } }
                    if (output != null || next - lastBearingPacket >= 25_000_000L) {
                        val fix = listOf(next, epoch, output?.get(0)?.toDouble(), output?.get(1)?.toDouble(),
                            models.bodyAngle, phoneAngle)
                        // Keep free-walk packets unchanged. Indoor guidance must distinguish a
                        // magnetic reference from arbitrary game-vector yaw and a held phone angle.
                        val packet = if (indoor) fix + listOf(magnetic,
                            queues[2].first.compassUsable, phoneAngleNs) else fix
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
