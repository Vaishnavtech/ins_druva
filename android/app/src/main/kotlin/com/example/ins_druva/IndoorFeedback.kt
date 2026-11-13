package com.insdruva.app

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.speech.tts.TextToSpeech
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/** Local navigation feedback. No network speech or audio recordings are used. */
internal class IndoorFeedback(private val context: Context) : MethodChannel.MethodCallHandler {
    private val prefs = context.getSharedPreferences("indoor_guidance", Context.MODE_PRIVATE)
    private val main = Handler(Looper.getMainLooper())
    private val pendingVoice = mutableListOf<MethodChannel.Result>()
    private var generation = 0
    private var tts: TextToSpeech? = null
    private var ready = false
    private var utterance = 0
    private val timeout = Runnable { failVoice("The speech engine did not respond.") }
    private val audio = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    @Suppress("DEPRECATION")
    private val vibrator: Vibrator? by lazy {
        if (Build.VERSION.SDK_INT >= 31) context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        else context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "voiceEnabled" -> result.success(prefs.getBoolean("voice", false))
                "setVoice" -> if (call.arguments == true) enableVoice(result) else {
                    prefs.edit().putBoolean("voice", false).apply()
                    close()
                    result.success(false)
                }
                "stop" -> { tts?.stop(); vibrator?.cancel(); result.success(null) }
                "release" -> { close(); result.success(null) }
                "cue" -> {
                    val pulse = call.argument<String>("pulse")
                    val speech = call.argument<String>("speech")
                    val vibrationError = pulse?.let { vibrate(it) }
                    val voiceError = if (speech != null && ready && tts?.speak(speech,
                            TextToSpeech.QUEUE_FLUSH, null, "druva-${++utterance}") != TextToSpeech.SUCCESS)
                        "The speech engine could not play this instruction." else null
                    result.success(vibrationError ?: voiceError)
                }
                else -> result.notImplemented()
            }
        } catch (e: RuntimeException) {
            if (call.method == "setVoice" && pendingVoice.contains(result)) failVoice("Could not open an offline speech engine.")
            else result.error("feedback", "Audio or vibration is unavailable on this device.", null)
        }
    }

    private fun enableVoice(result: MethodChannel.Result) {
        if (ready) { result.success(true); return }
        pendingVoice.add(result)
        if (tts != null) return
        val id = ++generation
        main.postDelayed(timeout, 8000)
        tts = TextToSpeech(context.applicationContext) { status -> main.post {
            if (id != generation) return@post
            val engine = tts ?: return@post
            if (status != TextToSpeech.SUCCESS) {
                failVoice("The offline speech engine is unavailable.")
                return@post
            }
            try {
                val local = engine.voices.orEmpty().filter {
                    !it.isNetworkConnectionRequired && it.locale.language == "en" &&
                        !it.features.orEmpty().contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED)
                }.sortedWith(compareByDescending<android.speech.tts.Voice> { it.locale == Locale.getDefault() }
                    .thenByDescending { it.quality }.thenBy { it.latency })
                if (local.none { engine.setVoice(it) == TextToSpeech.SUCCESS }) {
                    failVoice("Install an English offline voice in Android speech settings to enable guidance.")
                    return@post
                }
                engine.setAudioAttributes(audio)
                main.removeCallbacks(timeout)
                ready = true
                prefs.edit().putBoolean("voice", true).apply()
                pendingVoice.forEach { it.success(true) }
                pendingVoice.clear()
            } catch (e: RuntimeException) { failVoice("Could not use the installed offline voice.") }
        } }
    }

    private fun failVoice(message: String) {
        val waiting = pendingVoice.toList()
        pendingVoice.clear()
        close()
        waiting.forEach { it.error("voice", message, null) }
    }

    @Suppress("DEPRECATION")
    private fun vibrate(pulse: String): String? {
        val motor = vibrator
        if (motor == null || !motor.hasVibrator()) return "This device has no vibration motor."
        if (Settings.System.getInt(context.contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1) == 0) return null
        val times = when (pulse) {
            "right" -> longArrayOf(0, 120)
            "left" -> longArrayOf(0, 120, 135, 120)
            "arrival" -> longArrayOf(0, 480)
            else -> return null
        }
        if (Build.VERSION.SDK_INT >= 26) motor.vibrate(VibrationEffect.createWaveform(times, -1), audio)
        else motor.vibrate(times, -1, audio)
        return null
    }

    fun close() {
        ++generation
        main.removeCallbacks(timeout)
        ready = false
        tts?.stop()
        tts?.shutdown()
        tts = null
        vibrator?.cancel()
        pendingVoice.forEach { it.success(false) }
        pendingVoice.clear()
    }
}
