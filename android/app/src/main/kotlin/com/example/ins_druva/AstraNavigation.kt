package com.insdruva.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.AtomicFile
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

class AstraNative {
    companion object { init { System.loadLibrary("astra") } }
    external fun create(config: DoubleArray): Long
    external fun event(handle: Long, kind: Int, values: DoubleArray): DoubleArray
    external fun destroy(handle: Long)
}

/** Owns only ASTRA's foreground GPS, estimator, preferences and local records. */
class AstraNavigation(private val activity: Activity) : MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler, LocationListener {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val prefs = activity.getSharedPreferences("astra", Context.MODE_PRIVATE)
    private val location = activity.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private val native by lazy { AstraNative() }
    private var sink: EventChannel.EventSink? = null
    private var handle = 0L // worker-owned
    @Volatile private var generation = 0
    @Volatile private var running = false
    private var foreground = true
    @Volatile private var closed = false
    private var geographic = false
    private var gps = prefs.getBoolean("gps", false)
    private var recovery = prefs.getBoolean("recovery", true)
    @Volatile private var learning = prefs.getBoolean("learning", false)
    private var gpsStatus = "Off"
    private var permissionAsked = false
    private var recording: java.io.BufferedWriter? = null
    private var recordBytes = 0L
    private var lastEstimate: DoubleArray? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) { sink=events }
    override fun onCancel(arguments: Any?) { sink=null; stop() }
    private fun numbers(value: Any?) = (value as List<*>).map { (it as Number).toDouble() }.toDoubleArray()
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when(call.method) {
            "settings" -> result.success(mapOf("gps" to gps,"recovery" to recovery,"learning" to learning,
                "review" to prefs.getString("review","No walks reviewed")))
            "configure" -> {
                val args=call.arguments as Map<*,*>
                gps=args["gps"]==true; recovery=args["recovery"]==true; learning=args["learning"]==true
                prefs.edit().putBoolean("gps",gps).putBoolean("recovery",recovery).putBoolean("learning",learning).apply()
                generation++
                dispatch(2,doubleArrayOf(if(gps)1.0 else 0.0,if(recovery)1.0 else 0.0))
                refreshGps(true); result.success(null)
            }
            "start" -> {
                val config=numbers(call.arguments)
                generation++; val token=generation
                geographic=config.getOrNull(3)==1.0; running=true; recordBytes=0
                config[11]=if(gps)1.0 else 0.0; config[12]=if(recovery)1.0 else 0.0
                worker.execute {
                    try {
                        if(handle!=0L) native.destroy(handle)
                        handle=native.create(config)
                        check(handle!=0L) { "Invalid ASTRA map configuration" }
                        recording?.close(); recording=null
                        if(learning) {
                            val dir=File(activity.filesDir,"astra/walks").apply { mkdirs() }
                            // Bounded local history; recording is explicitly opt-in.
                            dir.listFiles()?.sortedByDescending { it.lastModified() }?.drop(19)?.forEach { it.delete() }
                            recording=File(dir,"${System.currentTimeMillis()}.jsonl").bufferedWriter()
                            record("config",config)
                        }
                        main.post { if(!closed && token==generation) { refreshGps(true); result.success(null) }
                            else result.error("cancelled","Navigation changed",null) }
                    } catch(e: Throwable) { main.post { running=false; result.error("astra",e.message,null) } }
                }
            }
            "motion" -> { dispatch(0,numbers(call.arguments)); result.success(null) }
            "align" -> { dispatch(3,numbers(call.arguments)); result.success(null) }
            "anchor" -> { dispatch(4,numbers(call.arguments)); result.success(null) }
            "interrupt" -> { dispatch(5,doubleArrayOf()); result.success(null) }
            "stop" -> { stop(); result.success(null) }
            "deleteLearningData" -> {
                // Keep navigation settings and original Druva data separate.
                learning=false; prefs.edit().putBoolean("learning",false).remove("review").apply()
                worker.execute {
                    recording?.close(); recording=null
                    File(activity.filesDir,"astra/walks").listFiles()?.forEach { it.delete() }
                    File(activity.filesDir,"astra/last-review.json").delete()
                    main.post { result.success(null) }
                }
            }
            else -> result.notImplemented()
        }
    }
    private fun record(kind: String, values: DoubleArray) {
        if(!learning || recording==null || recordBytes>8*1024*1024) return
        // JSON does not permit NaN. Preserve missing values explicitly.
        val line="{\"kind\":\"$kind\",\"values\":["+values.joinToString(",") { if(it.isFinite()) it.toString() else "null" }+"]}\n"
        recording?.write(line); recording?.flush(); recordBytes+=line.length
    }
    private fun dispatch(kind: Int, values: DoubleArray) {
        val token=generation
        if(!running || closed) return
        if(kind==0 && !foreground) return
        worker.execute {
            if(token!=generation || handle==0L) return@execute
            try {
                record(kind.toString(),values)
                val output=native.event(handle,kind,values); lastEstimate=output
                main.post { if(token==generation && running && !closed) {
                    sink?.success(mapOf("estimate" to output.map { if(it.isFinite()) it else null },"gpsStatus" to gpsStatus))
                } }
            } catch(e: Exception) { main.post { if(token==generation) sink?.error("astra",e.message,null) } }
        }
    }
    private fun emitStatus() { sink?.success(mapOf("gpsStatus" to gpsStatus)) }
    private fun refreshGps(prompt: Boolean) {
        location.removeUpdates(this)
        gpsStatus=when {
            !gps -> "Off"
            !running -> "Ready when navigation starts"
            !foreground -> "Paused in background"
            !geographic -> "Map reference missing"
            activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)!=PackageManager.PERMISSION_GRANTED -> "Precise location permission needed"
            !location.isProviderEnabled(LocationManager.GPS_PROVIDER) -> "Location services off"
            else -> "Waiting for fix"
        }
        if(gps && geographic && foreground && (prompt || running) &&
            activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)!=PackageManager.PERMISSION_GRANTED) {
            if(prompt && !permissionAsked) {
                permissionAsked=true
                activity.requestPermissions(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION,Manifest.permission.ACCESS_COARSE_LOCATION),7641)
            }
        }
        if(gpsStatus=="Waiting for fix") {
            try { location.requestLocationUpdates(LocationManager.GPS_PROVIDER,1000L,0f,this,Looper.getMainLooper()) }
            catch(e: Exception) { gpsStatus="Location unavailable" }
        }
        emitStatus()
    }
    fun permissionResult(code: Int): Boolean {
        if(code!=7641) return false
        refreshGps(false); return true
    }
    fun foreground(value: Boolean) {
        foreground=value
        if(!value && running) dispatch(5,doubleArrayOf())
        refreshGps(false)
    }
    override fun onLocationChanged(fix: Location) {
        if(!gps || !running || !foreground || !fix.hasAccuracy()) return
        if(fix.isFromMockProvider) { gpsStatus="Test location ignored"; emitStatus(); return }
        dispatch(1,doubleArrayOf(fix.elapsedRealtimeNanos*1e-9,fix.latitude,fix.longitude,
            fix.accuracy.toDouble(),SystemClock.elapsedRealtimeNanos()*1e-9))
    }
    override fun onProviderDisabled(provider: String) { refreshGps(false) }
    override fun onProviderEnabled(provider: String) { refreshGps(false) }
    @Deprecated("Legacy location callback")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    private fun stop() {
        if(closed) return
        generation++; running=false; location.removeUpdates(this)
        worker.execute {
            recording?.close(); recording=null
            if(learning && handle!=0L && recordBytes>0) {
                val dir=File(activity.filesDir,"astra").apply { mkdirs() }
                val summary=JSONObject().put("version",1).put("walkedMetres",lastEstimate?.getOrNull(5)?:0.0)
                    .put("status","Walk recorded · RL training requires validated reference data")
                val file=AtomicFile(File(dir,"last-review.json")); val out=file.startWrite()
                try { out.write(summary.toString().toByteArray()); file.finishWrite(out) }
                catch(e: Exception) { file.failWrite(out) }
                prefs.edit().putString("review","Walk recorded · no trained RL model").apply()
            }
            if(handle!=0L) { native.destroy(handle); handle=0 }
        }
    }
    fun close() { stop(); closed=true; worker.shutdown() }
}
