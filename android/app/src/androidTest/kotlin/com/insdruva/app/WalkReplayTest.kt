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
        val input = floats("motion.bin")
        val expected = floats("expected.bin")
        var predictions = 0
        var worst = 0f
        WalkModels(instrumentation.targetContext).use { models ->
            models.load()
            val frame = FloatArray(6)
            while (input.hasRemaining()) {
                input.get(frame)
                models.add(frame)?.let { output ->
                    predictions++
                    output.forEach { value ->
                        val reference = expected.get()
                        worst = maxOf(worst, abs(value - reference))
                        assertEquals("prediction $predictions", reference, value, 0.0002f)
                    }
                }
            }
        }
        assertEquals(0, expected.remaining())
        android.util.Log.i("WalkReplay", "$predictions predictions, maximum absolute difference $worst")
    }
}
