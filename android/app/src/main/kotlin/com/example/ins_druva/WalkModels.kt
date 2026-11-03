package com.insdruva.app

import android.content.Context
import org.pytorch.executorch.EValue
import org.pytorch.executorch.Module
import org.pytorch.executorch.Tensor
import java.io.File

/** Runs on one worker thread. Both models consume gyro XYZ then accel XYZ in a level frame. */
internal class WalkModels(private val context: Context, pathHz: Int = 10, headingHz: Int = 10) : AutoCloseable {
    private val modules = mutableListOf<Module>()
    private lateinit var speed: Module
    private lateinit var heading: Module
    private val pathStep = 200 / pathHz
    private val headingStep = if (headingHz == 0) 0 else 200 / headingHz
    private var facing = FloatArray(2)
    val bodyAngle: Double? get() = if (headingStep > 0 && frames >= headingStep)
        kotlin.math.atan2(facing[0].toDouble(), facing[1].toDouble()) else null
    private val ring = FloatArray(200 * 6)
    private val chunk = FloatArray(headingStep * 6)
    private var frames = 0L
    private var hidden = FloatArray(150)
    private var cell = FloatArray(150)

    fun load() {
        fun model(name: String): Module {
            val target = File(context.cacheDir, "walk-${context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime}-$name.pte")
            if (!target.exists()) {
                val temp = File.createTempFile("walk", ".tmp", context.cacheDir)
                try {
                    context.assets.open("ronin_$name.pte").use { input ->
                        temp.outputStream().use { input.copyTo(it) }
                    }
                    check(temp.renameTo(target))
                } finally { temp.delete() }
            }
            return Module.load(target.path, Module.LOAD_MODE_FILE, 1).also { modules.add(it) }
        }
        speed = model("resnet")
        if (headingStep > 0) heading = model(if (headingStep == 20) "body_heading" else "body_heading_$headingStep")
    }

    fun reset() {
        frames = 0
        hidden.fill(0f)
        cell.fill(0f)
    }

    /** Returns velocity XY and heading sin/cos at the selected path cadence after one second of warm-up. */
    fun add(features: FloatArray): FloatArray? {
        val column = (frames % 200).toInt()
        for (i in 0..5) ring[i * 200 + column] = features[i]
        if (headingStep > 0) features.copyInto(chunk, (frames % headingStep).toInt() * 6)
        frames++
        fun value(data: FloatArray, vararg shape: Long) = EValue.from(Tensor.fromBlob(data, shape))
        if (headingStep > 0 && frames % headingStep == 0L) {
            val result = heading.forward(value(chunk, 1, headingStep.toLong(), 6), value(hidden, 3, 1, 50), value(cell, 3, 1, 50))
            hidden = result[1].toTensor().dataAsFloatArray
            cell = result[2].toTensor().dataAsFloatArray
            facing = result[0].toTensor().dataAsFloatArray
        }
        if (frames < 200 || frames % pathStep != 0L) return null
        val ordered = FloatArray(1200)
        val start = (frames % 200).toInt()
        for (i in 0..5) {
            val offset = i * 200
            ring.copyInto(ordered, offset, offset + start, offset + 200)
            ring.copyInto(ordered, offset + 200 - start, offset, offset + start)
        }
        val velocity = speed.forward(value(ordered, 1, 6, 200))[0].toTensor().dataAsFloatArray
        return floatArrayOf(velocity[0], velocity[1], facing[0], facing[1]).also { require(it.all(Float::isFinite)) }
    }

    override fun close() { modules.forEach { it.close() }; modules.clear() }
}
