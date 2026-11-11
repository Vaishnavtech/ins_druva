package com.insdruva.app

import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

class WalkReplayTest {
    @Test fun gaitAndFacingAdjustOnlySupportedMotion() {
        val motion = WalkMotion(0.70)
        val frame = FloatArray(6)
        var t = 1_000_000_000L
        fun sample(east: Float, north: Float, angle: Double, walking: Boolean): FloatArray {
            frame[5] = (9.81 + if (walking) 3 * kotlin.math.sin(t * 1e-9 * 4 * Math.PI) else 0.0).toFloat()
            motion.observe(t, frame)
            return floatArrayOf(east, north).also {
                motion.correct(t, it, angle)
                t += 5_000_000L
            }
        }
        repeat(900) { sample(0f, 1f, 0.4, true) }
        val forward = sample(0f, 1f, 0.4, true)
        org.junit.Assert.assertTrue(forward[0] > 0f && forward[0] < 0.25f)
        org.junit.Assert.assertTrue(kotlin.math.hypot(forward[0],forward[1]) in 1.01f..1.101f)
        val backwards = sample(0f, -1f, 0.0, true)
        assertEquals(0f,backwards[0],0.0001f)
        org.junit.Assert.assertTrue(backwards[1] < 0)
        val sideways = sample(1f, 0f, 0.0, true)
        assertEquals(0f, sideways[1],0.0001f)
        repeat(110) { sample(0.1f, 0.2f, 0.4, false) }
        org.junit.Assert.assertArrayEquals(floatArrayOf(0f,0f), sample(0.1f, 0.2f, 0.4, false),0f)
        frame[2] = 1.2f // The phone is turning in a stationary person's hand.
        frame[3] = 0.5f
        org.junit.Assert.assertArrayEquals(floatArrayOf(0f,0f), sample(0.1f, 0.2f, 1.5, false),0f)
        val restarted = sample(0f,1f,0.0,true)
        org.junit.Assert.assertTrue(restarted[1] > 0)
        motion.reset()
        org.junit.Assert.assertArrayEquals(floatArrayOf(0f,1f), sample(0f, 1f, 0.4, true),0f)
    }

    @Test fun levelFrameSurvivesInversionAndVerticalPhone() {
        val matrix = FloatArray(9)
        val half = kotlin.math.sqrt(.5f)
        for ((rotation, gravity) in listOf(
            floatArrayOf(0f,0f,0f,1f) to floatArrayOf(0f,0f,9.81f),
            floatArrayOf(1f,0f,0f,0f) to floatArrayOf(0f,0f,-9.81f),
            floatArrayOf(half,0f,0f,half) to floatArrayOf(0f,9.81f,0f)
        )) {
            android.hardware.SensorManager.getRotationMatrixFromVector(matrix,rotation)
            val f = walkFeatures(matrix,floatArrayOf(1f,0f,0f),gravity)
            org.junit.Assert.assertArrayEquals(floatArrayOf(1f,0f,0f,0f,0f,9.81f),f,.0001f)
        }
    }

    @Test fun matchesOriginalCheckpointsThroughStreamingAndroidPath() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val assets = instrumentation.context.assets
        assumeTrue("Generate the reference with export_ronin.py --fixture-only", assets.list("")!!.contains("motion.bin"))
        fun floats(name: String) = ByteBuffer.wrap(assets.open(name).use { it.readBytes() })
            .order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        for ((pathHz, bodyHz) in listOf(10 to 10, 20 to 40, 40 to 20, 40 to 0)) {
            val input = floats("motion.bin")
            val expected = floats("expected.bin")
            var frameCount = 0
            var predictions = 0
            var worst = 0f
            WalkModels(instrumentation.targetContext, pathHz, bodyHz).use { models ->
                models.load()
                val frame = FloatArray(6)
                while (input.hasRemaining()) {
                    input.get(frame)
                    frameCount++
                    val output = models.add(frame)
                    val due = frameCount >= 200 && frameCount % (200 / pathHz) == 0
                    assertEquals("velocity cadence at frame $frameCount", due, output != null)
                    if (output == null) continue
                    predictions++
                    if (frameCount % 20 == 0) {
                        output.forEachIndexed { axis, value ->
                            val reference = expected.get()
                            if (axis < 2 || bodyHz != 0) {
                                worst = maxOf(worst, abs(value-reference))
                                assertEquals("frame $frameCount axis $axis", reference, value, 0.0002f)
                            }
                        }
                    }
                }
            }
            assertEquals(0, expected.remaining())
            android.util.Log.i("WalkReplay", "Path $pathHz, body $bodyHz: $predictions predictions, maximum difference $worst")
        }
    }
}
