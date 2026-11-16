package com.insdruva.app

import android.content.Context
import android.content.Intent
import android.hardware.*
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity(), SensorEventListener, EventChannel.StreamHandler {
    private lateinit var astra: AstraNavigation
    private lateinit var indoorFiles: IndoorFiles
    private lateinit var indoorFeedback: IndoorFeedback
    private lateinit var indoorHeading: IndoorHeading
    private lateinit var walk: WalkStream
    private lateinit var manager: SensorManager
    private val types = listOf(Sensor.TYPE_ACCELEROMETER, Sensor.TYPE_GYROSCOPE, Sensor.TYPE_MAGNETIC_FIELD)
    private var sink: EventChannel.EventSink? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        manager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        val messenger = engine.dartExecutor.binaryMessenger
        astra = AstraNavigation(this)
        MethodChannel(messenger, "astra/control").setMethodCallHandler(astra)
        EventChannel(messenger, "astra/estimates").setStreamHandler(astra)
        indoorFeedback = IndoorFeedback(applicationContext)
        indoorHeading = IndoorHeading(manager)
        MethodChannel(messenger, "druva/indoorFeedback").setMethodCallHandler(indoorFeedback)
        EventChannel(messenger, "druva/indoorHeading").setStreamHandler(indoorHeading)
        indoorFiles = IndoorFiles(this)
        MethodChannel(messenger, "druva/indoorFiles").setMethodCallHandler(indoorFiles)
        MethodChannel(messenger, "druva/info").setMethodCallHandler { call, result ->
            val prefs = getSharedPreferences("ins_instruments", Context.MODE_PRIVATE)
            if (call.method == "walkRates") result.success(listOf(prefs.getInt("walkPathHz",10),prefs.getInt("walkBodyHz",10),prefs.getInt("walkFollowBody",0),prefs.getInt("walkHeatmap",0)))
            else if (call.method == "saveWalkRates") {
                val rates=call.arguments as List<*>
                prefs.edit().putInt("walkPathHz",rates[0] as Int).putInt("walkBodyHz",rates[1] as Int)
                    .putInt("walkFollowBody", rates.getOrNull(2) as? Int ?: 0)
                    .putInt("walkHeatmap", rates.getOrNull(3) as? Int ?: 0).apply()
                result.success(null)
            }
            else if (call.method == "peak") result.success(prefs.getFloat("peak", 0f).toDouble())
            else if (call.method == "stride") result.success(prefs.getFloat("stride", 0.70f).toDouble())
            else if (call.method == "saveStride") {
                prefs.edit().putFloat("stride", (call.arguments as Number).toFloat()).apply()
                result.success(null)
            }
            else if (call.method == "savePeak") {
                val peak = (call.arguments as Number).toFloat()
                prefs.edit().putFloat("peak", maxOf(peak, prefs.getFloat("peak", 0f))).apply()
                result.success(null)
            }
            else if (call.method == "recordDirectory") result.success((getExternalFilesDir(null) ?: filesDir).absolutePath)
            else if (call.method != "sensors") result.notImplemented()
            else result.success(types.mapNotNull { type ->
                manager.getDefaultSensor(type)?.let {
                    mapOf("type" to type, "name" to it.name, "resolution" to it.resolution,
                        "range" to it.maximumRange, "minDelayUs" to it.minDelay)
                }
            })
        }
        walk = WalkStream(applicationContext)
        EventChannel(messenger, "druva/walk").setStreamHandler(walk)
        EventChannel(messenger, "druva/imu").setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        for (type in types) {
            val sensor = manager.getDefaultSensor(type)
            if (sensor == null || !manager.registerListener(this, sensor, 10000)) {
                if (type == Sensor.TYPE_MAGNETIC_FIELD) continue
                events.error("sensor", "Required motion sensor unavailable", null)
                onCancel(null)
                break
            }
        }
    }
    override fun onCancel(arguments: Any?) {
        manager.unregisterListener(this)
        sink = null
    }
    override fun onSensorChanged(event: SensorEvent) {
        sink?.success(listOf(event.sensor.type, event.timestamp, event.values[0].toDouble(),
            event.values[1].toDouble(), event.values[2].toDouble(), event.accuracy))
    }
    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    @Deprecated("Bridges the platform document picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (::indoorFiles.isInitialized && indoorFiles.onResult(requestCode, resultCode, data)) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (::astra.isInitialized) astra.permissionResult(requestCode)
    }
    override fun onPause() {
        if (::astra.isInitialized) astra.foreground(false)
        super.onPause()
    }
    override fun onResume() {
        super.onResume()
        if (::astra.isInitialized) astra.foreground(true)
    }
    override fun onDestroy() {
        if (::astra.isInitialized) astra.close()
        if (::indoorHeading.isInitialized) indoorHeading.onCancel(null)
        if (::indoorFeedback.isInitialized) indoorFeedback.close()
        if (::indoorFiles.isInitialized) indoorFiles.close()
        onCancel(null)
        if (::walk.isInitialized) walk.onCancel(null)
        super.onDestroy()
    }
}
