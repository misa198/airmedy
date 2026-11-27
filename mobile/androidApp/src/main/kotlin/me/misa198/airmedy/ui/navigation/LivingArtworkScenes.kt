package me.misa198.airmedy.ui.navigation

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** Cover pixel treatment for the Mesh gradient, on unpremultiplied RGBA bytes. Ported from macOS. */
internal object LivingArtworkImage {
    const val SIZE = 32

    fun filter(pixels: ByteArray, width: Int, height: Int) {
        adjustColors(pixels, width * height)
        blur(pixels, width, height, radius = 2, quality = 4)
    }

    /** Contrast 0.4, saturation 3, contrast 1.7, brightness 0.75; alpha is untouched. */
    fun adjustColors(pixels: ByteArray, count: Int) {
        // Results round half to even and clamp to 0...255.
        fun store(value: Double): Byte = Math.rint(value.coerceIn(0.0, 255.0)).toInt().toByte()
        for (offset in 0 until count * 4 step 4) {
            var r = (pixels[offset].toInt() and 255).toDouble()
            var g = (pixels[offset + 1].toInt() and 255).toDouble()
            var b = (pixels[offset + 2].toInt() and 255).toDouble()
            r = (r - 128) * 0.4 + 128
            g = (g - 128) * 0.4 + 128
            b = (b - 128) * 0.4 + 128
            val gray = r * 0.3 + g * 0.59 + b * 0.11
            r = gray * -2 + r * 3
            g = gray * -2 + g * 3
            b = gray * -2 + b * 3
            r = (r - 128) * 1.7 + 128
            g = (g - 128) * 1.7 + 128
            b = (b - 128) * 1.7 + 128
            pixels[offset] = store(r * 0.75)
            pixels[offset + 1] = store(g * 0.75)
            pixels[offset + 2] = store(b * 0.75)
        }
    }

    /** Repeated edge-clamped box blur over all four channels. */
    fun blur(pixels: ByteArray, width: Int, height: Int, radius: Int, quality: Int) {
        val wm = width - 1
        val hm = height - 1
        val rad1 = radius + 1
        val div2 = 1.0 / ((radius + rad1) * (radius + rad1)).toDouble()
        val sums = IntArray(width * height * 4)
        val sum = IntArray(4)
        fun channel(offset: Int) = pixels[offset].toInt() and 255
        repeat(quality) {
            for (y in 0 until height) {
                val row = y * width * 4
                for (c in 0 until 4) sum[c] = channel(row + c) * rad1
                for (i in 1..radius) for (c in 0 until 4) sum[c] += channel(row + (min(i, wm) shl 2) + c)
                for (x in 0 until width) {
                    val target = (y * width + x) * 4
                    for (c in 0 until 4) {
                        sums[target + c] = sum[c]
                        sum[c] += channel(row + (min(x + rad1, wm) shl 2) + c) - channel(row + (max(x - radius, 0) shl 2) + c)
                    }
                }
            }
            for (x in 0 until width) {
                var index = x
                for (c in 0 until 4) sum[c] = sums[index * 4 + c] * rad1
                for (i in 1..radius) {
                    index += if (i > hm) 0 else width
                    for (c in 0 until 4) sum[c] += sums[index * 4 + c]
                }
                for (y in 0 until height) {
                    val offset = (y * width + x) * 4
                    val next = (x + min(y + rad1, hm) * width) * 4
                    val previous = (x + max(y - radius, 0) * width) * 4
                    for (c in 0 until 4) {
                        pixels[offset + c] = (sum[c] * div2 + 0.5).toInt().coerceIn(0, 255).toByte()
                        sum[c] += sums[next + c] - sums[previous + c]
                    }
                }
            }
        }
    }
}

/** Mesh gradient cover fades. Alpha runs in -0.1...1.1 at one unit per 500ms. Ported from macOS. */
internal class LivingArtworkFades<T> {
    class Layer<T>(val content: T, var alpha: Double = 0.0)

    val layers = mutableListOf<Layer<T>>()
    var isNoCover = true

    /** Advances fades by [delta] milliseconds; returns true once nothing is fading. */
    fun advance(delta: Double): Boolean {
        if (layers.isEmpty()) return false
        val deltaFactor = delta / 500
        if (isNoCover) {
            var hasActiveStates = false
            for (index in layers.indices.reversed()) {
                val layer = layers[index]
                if (layer.alpha <= -0.1) {
                    layers.removeAt(index)
                } else {
                    layer.alpha = max(-0.1, layer.alpha - deltaFactor)
                    hasActiveStates = true
                }
            }
            return !hasActiveStates
        }
        val latest = layers.last()
        if (latest.alpha >= 1.1) {
            repeat(layers.size - 1) { layers.removeAt(0) }
        } else {
            latest.alpha = min(1.1, latest.alpha + deltaFactor)
        }
        return layers.size == 1 && layers[0].alpha >= 1.1
    }

    companion object {
        fun easeInOutSine(x: Double): Double = -(cos(PI * x) - 1) / 2
    }
}

/** Blurred living artwork stage: four rotating sprites per cover. Ported from macOS. */
internal class BlurredArtworkScene<T> {
    class Sprite(var centerX: Double = 0.0, var centerY: Double = 0.0, var size: Double = 0.0, var rotation: Double)

    /** The four sprites of one cover. */
    class Container<T>(val content: T, rotations: List<Double>) {
        var alpha = 0.0
        var time = 0.0
        val sprites = rotations.map { Sprite(rotation = it) }
    }

    var current: Container<T>? = null
        private set

    /** Fading-out containers, in draw order. */
    val last = mutableListOf<Container<T>>()

    fun push(container: Container<T>) {
        current?.let(last::add)
        current = container
    }

    /** Advances by [delta] (frames at 60 fps); returns true when rendering can stop. */
    fun tick(delta: Double, width: Double, height: Double, staticMode: Boolean): Boolean {
        for (index in last.indices.reversed()) {
            last[index].alpha = max(0.0, last[index].alpha - delta / 60)
            if (last[index].alpha <= 0) last.removeAt(index)
        }
        val container = current ?: return false
        container.alpha = min(1.0, container.alpha + delta / 60)
        val maxSize = max(width, height)
        val s = container.sprites
        s[0].centerX = width / 2; s[0].centerY = height / 2
        s[1].centerX = width / 2.5; s[1].centerY = height / 2.5
        s[0].size = maxSize * sqrt(2.0)
        s[1].size = maxSize * 0.8
        s[2].size = maxSize * 0.5
        s[3].size = maxSize * 0.25
        container.time += delta
        s[0].rotation += delta / 1000
        s[1].rotation -= delta / 500
        s[2].rotation += delta / 1000
        s[3].rotation -= delta / 750
        val orbit = cos(container.time / 1000 * 0.75)
        s[2].centerX = width / 2 + width / 4 * orbit
        s[2].centerY = height / 2 + width / 4 * orbit
        val wobble = cos(container.time * 0.006 * 0.75)
        s[3].centerX = width / 2 + width / 4 * 0.1 + wobble
        s[3].centerY = height / 2 + width / 4 * 0.1 + wobble
        return container.alpha >= 1 && last.isEmpty() && staticMode
    }

    val drawOrder: List<Container<T>> get() = last + listOfNotNull(current)

    fun clear() {
        current = null
        last.clear()
    }
}

/** The blurred filter chain for a canvas size in points (dp). Ported from macOS. */
internal data class BlurredArtworkFilters(val width: Int, val height: Int, val flipBulges: Boolean) {
    /** Blur filters before the color matrices, as (strength, quality). */
    val blurs: List<Pair<Double, Double>>
    /** Normalized bulge centers with a top-left origin. */
    val bulgeCenters: List<Pair<Float, Float>>
    val bulgeRadius: Float

    init {
        val minBorder = min(width, height)
        val maxBorder = max(width, height)
        blurs = buildList {
            addAll(listOf(5.0 to 1.0, 10.0 to 1.0, 20.0 to 2.0, 40.0 to 2.0, 80.0 to 2.0))
            if (minBorder > 768) add(160.0 to 4.0)
            if (minBorder > 1536) add(320.0 to 4.0)
        }
        bulgeCenters = if (flipBulges) listOf(0.25f to 1f, 0.75f to 0f) else listOf(0.75f to 1f, 0.25f to 0f)
        bulgeRadius = (maxBorder + minBorder).toFloat() / 2
    }

    /** One dense Gaussian with the variance of the whole stacked chain. */
    val sigma: Double get() = sqrt(TAP_VARIANCE * blurs.sumOf { it.first * it.first / it.second })

    /** Power-of-two reduction that keeps the downsampled sigma at or below 16 texels. */
    val downsample: Int
        get() {
            var factor = 1
            while (factor < 16 && sigma / (factor * 2) >= 8) factor *= 2
            return factor
        }

    /** Size of the downsampled render targets. */
    val targetWidth: Int get() = max(1, (width + downsample - 1) / downsample)
    val targetHeight: Int get() = max(1, (height + downsample - 1) / downsample)

    companion object {
        /** Variance of one five-tap pass with unit tap spacing. */
        const val TAP_VARIANCE = 2 * (0.153388 * 4 + 0.221461)

        /** The blur after the color matrices. */
        val finalSigma: Double = sqrt(TAP_VARIANCE * 25)
    }
}
