package com.insdruva.app

import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

class WalkReplayTest {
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
