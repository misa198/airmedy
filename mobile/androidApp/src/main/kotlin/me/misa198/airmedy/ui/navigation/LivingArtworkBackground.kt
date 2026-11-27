package me.misa198.airmedy.ui.navigation

import android.animation.ValueAnimator
import android.database.ContentObserver
import android.graphics.Bitmap
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLExt
import android.opengl.GLES30
import android.opengl.GLUtils
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.IntSize
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import me.misa198.airmedy.player.LivingArtworkStyle
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * The Living artwork renderer chosen in Playback Settings, ported from the macOS Mesh gradient and
 * Blurred renderers. Without a cover the view stays transparent, so the view underneath shows through.
 */
@Composable
internal fun LivingArtworkBackground(
    style: LivingArtworkStyle,
    artwork: FullScreenArtwork?,
    onFailure: () -> Unit,
) {
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val lifecycleState by lifecycle.currentStateFlow.collectAsState()
    var motionEnabled by remember { mutableStateOf(ValueAnimator.areAnimatorsEnabled()) }
    var size by remember { mutableStateOf(IntSize.Zero) }
    var image by remember { mutableStateOf<ImageBitmap?>(null) }
    DisposableEffect(context) {
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) { motionEnabled = ValueAnimator.areAnimatorsEnabled() }
        }
        context.contentResolver.registerContentObserver(Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE), false, observer)
        onDispose { context.contentResolver.unregisterContentObserver(observer) }
    }
    val renderer = remember { LivingArtworkRenderer(onFrame = { image = it }, onFailure = onFailure) }
    DisposableEffect(renderer) { onDispose { renderer.close() } }
    val cover = artwork?.let { LivingArtworkCover(it.source ?: it, it.image.asAndroidBitmap()) }
    LaunchedEffect(style, cover?.key, lifecycleState, motionEnabled, size, density) {
        renderer.update(style, cover, lifecycleState.isAtLeast(Lifecycle.State.STARTED), motionEnabled, size, density)
    }
    // Compose owns the final pixels, including panel transforms, clipping and Haze recording.
    Box(Modifier.fillMaxSize().clipToBounds().onSizeChanged { size = it }.testTag("living_artwork_background")) {
        image?.let {
            Image(bitmap = it, contentDescription = null, contentScale = ContentScale.FillBounds, modifier = Modifier.fillMaxSize())
            ArtworkDither()
        }
    }
}

/** A cover identified by its source, so a re-decoded bitmap of the same file does not restart a fade. */
private class LivingArtworkCover(val key: Any, val bitmap: Bitmap)

/**
 * Renders into small offscreen GL framebuffers and reads each frame back into an immutable bitmap,
 * which avoids native-view layers escaping Compose/Haze transforms. Inputs are applied on the GL thread.
 */
// shortcut: low-resolution readback copies frames, use GPU image sharing if profiling shows copy/GC pressure.
private class LivingArtworkRenderer(
    private val onFrame: (ImageBitmap?) -> Unit,
    private val onFailure: () -> Unit,
) {
    private val thread = HandlerThread("LivingArtwork").apply { start() }
    private val handler = Handler(thread.looper)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var display = EGL14.EGL_NO_DISPLAY
    private var context = EGL14.EGL_NO_CONTEXT
    private var surface = EGL14.EGL_NO_SURFACE
    private var programs: Programs? = null

    private var style: LivingArtworkStyle? = null
    private var coverKey: Any? = null
    private var viewSize = IntSize.Zero
    private var density = 1f
    @Volatile private var active = false
    private var motion = true
    private var failed = false
    @Volatile private var closed = false
    private var lastFrame = 0L

    private val mesh = LivingArtworkFades<MeshLayer>()
    private var meshFrameTime = 0.0
    private val blurred = BlurredArtworkScene<CoverTexture>()
    private val flipBulges = kotlin.random.Random.nextBoolean()
    private var output: Target? = null
    private var meshTargets: MeshTargets? = null
    private var stage: Stage? = null
    private var pixels: ByteBuffer? = null

    @Volatile private var pendingImage: ImageBitmap? = null
    @Volatile private var pendingClear = false
    private val publishFrame = Runnable {
        if (closed || !active) return@Runnable
        if (pendingClear) onFrame(null) else pendingImage?.let(onFrame)
    }

    private val frame = object : Runnable {
        override fun run() {
            if (!active || failed || closed) return
            try {
                val now = SystemClock.uptimeMillis()
                val delta = if (lastFrame == 0L) 0.0 else (now - lastFrame).toDouble()
                lastFrame = now
                val stop = when (style) {
                    LivingArtworkStyle.Blurred -> renderBlurred(delta)
                    else -> renderMesh(delta)
                }
                if (stop) {
                    lastFrame = 0L
                } else {
                    handler.postDelayed(this, FRAME_INTERVAL_MS)
                }
            } catch (error: Exception) { fail(error) }
        }
    }

    fun update(style: LivingArtworkStyle, cover: LivingArtworkCover?, started: Boolean, animations: Boolean, size: IntSize, density: Float) {
        if (closed) return
        handler.post {
            if (failed || closed) return@post
            try {
                active = started
                motion = animations
                viewSize = size
                this.density = density
                if (this.style != style) {
                    clearScenes()
                    this.style = style
                    coverKey = null
                }
                if (active && size.width > 0 && size.height > 0) {
                    ensureContext()
                    if (cover?.key != coverKey) setCover(cover)
                }
                schedule()
            } catch (error: Exception) { fail(error) }
        }
    }

    private fun schedule() {
        handler.removeCallbacks(frame)
        lastFrame = 0L
        if (active && !failed && programs != null) handler.post(frame)
    }

    private fun setCover(cover: LivingArtworkCover?) {
        coverKey = cover?.key
        when (style) {
            LivingArtworkStyle.Blurred -> {
                // An empty source keeps the current cover.
                val bitmap = cover?.bitmap ?: return
                val rotations = List(4) { kotlin.random.Random.nextDouble() * Math.PI * 2 }
                blurred.push(BlurredArtworkScene.Container(createCoverTexture(bitmap), rotations))
            }
            else -> {
                if (cover == null) {
                    mesh.isNoCover = true
                    return
                }
                mesh.layers += LivingArtworkFades.Layer(createMeshLayer(cover.bitmap))
                mesh.isNoCover = false
            }
        }
    }

    // Mesh gradient

    private class MeshLayer(val vertexBuffer: Int, val indexBuffer: Int, val indexCount: Int, val texture: Int)

    private fun createMeshLayer(bitmap: Bitmap): MeshLayer {
        val size = LivingArtworkImage.SIZE
        val scaled = Bitmap.createScaledBitmap(bitmap, size, size, true)
        val argb = IntArray(size * size)
        scaled.getPixels(argb, 0, size, 0, 0, size, size)
        if (scaled !== bitmap) scaled.recycle()
        // getPixels returns unpremultiplied colors; the filter works on RGBA bytes.
        val rgba = ByteArray(size * size * 4)
        argb.forEachIndexed { index, color ->
            rgba[index * 4] = (color shr 16).toByte()
            rgba[index * 4 + 1] = (color shr 8).toByte()
            rgba[index * 4 + 2] = color.toByte()
            rgba[index * 4 + 3] = (color ushr 24).toByte()
        }
        LivingArtworkImage.filter(rgba, size, size)
        val texture = genTexture()
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA8, size, size, 0, GLES30.GL_RGBA,
            GLES30.GL_UNSIGNED_BYTE, ByteBuffer.allocateDirect(rgba.size).put(rgba).position(0))
        setSampling(GLES30.GL_LINEAR, GLES30.GL_LINEAR, GLES30.GL_MIRRORED_REPEAT)
        val geometry = LivingArtworkMesh.geometry(LivingArtworkMesh.chooseControlPoints())
        val buffers = IntArray(2)
        GLES30.glGenBuffers(2, buffers, 0)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, buffers[0])
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, geometry.vertices.size * 4,
            ByteBuffer.allocateDirect(geometry.vertices.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
                .put(geometry.vertices).position(0), GLES30.GL_STATIC_DRAW)
        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, buffers[1])
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, geometry.indices.size * 4,
            ByteBuffer.allocateDirect(geometry.indices.size * 4).order(ByteOrder.nativeOrder()).asIntBuffer()
                .put(geometry.indices).position(0), GLES30.GL_STATIC_DRAW)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, 0)
        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, 0)
        checkGl("mesh layer")
        return MeshLayer(buffers[0], buffers[1], geometry.indices.size, texture)
    }

    private fun deleteMeshLayer(layer: MeshLayer) {
        GLES30.glDeleteBuffers(2, intArrayOf(layer.vertexBuffer, layer.indexBuffer), 0)
        GLES30.glDeleteTextures(1, intArrayOf(layer.texture), 0)
    }

    /** MSAA keeps the folded mesh edges smooth before the frame is upscaled. */
    private class MeshTargets(val width: Int, val height: Int, val multisample: Target, val resolved: Target)

    private fun renderMesh(delta: Double): Boolean {
        val programs = checkNotNull(programs)
        val before = mesh.layers.toList()
        meshFrameTime += delta
        val canBeStatic = mesh.advance(delta)
        before.filter { layer -> mesh.layers.none { it === layer } }.forEach { deleteMeshLayer(it.content) }
        if (mesh.layers.isEmpty()) {
            publishClear()
            return true
        }
        val width = scaledSize(viewSize.width)
        val height = scaledSize(viewSize.height)
        val output = ensureOutput(width, height)
        val targets = meshTargets?.takeIf { it.width == width && it.height == height } ?: run {
            meshTargets?.let { it.multisample.delete(); it.resolved.delete() }
            MeshTargets(width, height,
                Target.renderbuffer(width, height, GLES30.GL_RGBA8, maxSamples(GLES30.GL_RGBA8)),
                Target.texture(width, height, GLES30.GL_RGBA8, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE)).also { meshTargets = it }
        }
        val angle = meshFrameTime / 1e4 * 2
        GLES30.glViewport(0, 0, width, height)
        mesh.layers.forEachIndexed { index, layer ->
            val content = layer.content
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, targets.multisample.framebuffer)
            GLES30.glDisable(GLES30.GL_BLEND)
            GLES30.glClearColor(0f, 0f, 0f, 0f)
            GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
            GLES30.glUseProgram(programs.mesh.id)
            GLES30.glUniform1f(programs.mesh["uAspect"], width.toFloat() / height)
            GLES30.glUniform1f(programs.mesh["uSin"], sin(angle).toFloat())
            GLES30.glUniform1f(programs.mesh["uCos"], cos(angle).toFloat())
            bindTexture(0, content.texture, programs.mesh["uAlbum"])
            GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, content.vertexBuffer)
            GLES30.glEnableVertexAttribArray(0)
            GLES30.glEnableVertexAttribArray(1)
            GLES30.glVertexAttribPointer(0, 2, GLES30.GL_FLOAT, false, 16, 0)
            GLES30.glVertexAttribPointer(1, 2, GLES30.GL_FLOAT, false, 16, 8)
            GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, content.indexBuffer)
            GLES30.glDrawElements(GLES30.GL_TRIANGLES, content.indexCount, GLES30.GL_UNSIGNED_INT, 0)
            GLES30.glDisableVertexAttribArray(0)
            GLES30.glDisableVertexAttribArray(1)
            GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, 0)
            GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, 0)
            resolve(targets.multisample, targets.resolved)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, output.framebuffer)
            if (index == 0) GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
            GLES30.glEnable(GLES30.GL_BLEND)
            GLES30.glBlendFuncSeparate(GLES30.GL_SRC_ALPHA, GLES30.GL_ONE_MINUS_SRC_ALPHA, GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
            GLES30.glUseProgram(programs.meshComposite.id)
            GLES30.glUniform1f(programs.meshComposite["uAlpha"],
                LivingArtworkFades.easeInOutSine(layer.alpha.coerceIn(0.0, 1.0)).toFloat())
            bindTexture(0, targets.resolved.texture, programs.meshComposite["uFrame"])
            GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
        }
        GLES30.glDisable(GLES30.GL_BLEND)
        publish(output)
        return canBeStatic && !motion
    }

    // Blurred

    private class CoverTexture(val id: Int)

    /** The cover as a mipmapped premultiplied RGBA texture, bounded to 1024 px. */
    private fun createCoverTexture(bitmap: Bitmap): CoverTexture {
        val scale = min(1.0, 1024.0 / max(bitmap.width, bitmap.height).coerceAtLeast(1))
        val width = max(1, (bitmap.width * scale).roundToInt())
        val height = max(1, (bitmap.height * scale).roundToInt())
        val source = if (width == bitmap.width && height == bitmap.height) bitmap else Bitmap.createScaledBitmap(bitmap, width, height, true)
        val texture = genTexture()
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, source, 0)
        if (source !== bitmap) source.recycle()
        GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        setSampling(GLES30.GL_LINEAR_MIPMAP_LINEAR, GLES30.GL_LINEAR, GLES30.GL_CLAMP_TO_EDGE)
        checkGl("cover texture")
        return CoverTexture(texture)
    }

    /** Downsampled render targets: a multisampled stage and two ping-pong textures. */
    private class Stage(val width: Int, val height: Int, val multisample: Target, val textures: Array<Target>)

    private fun renderBlurred(delta: Double): Boolean {
        val programs = checkNotNull(programs)
        val screenWidth = max(1, (viewSize.width / density).roundToInt())
        val screenHeight = max(1, (viewSize.height / density).roundToInt())
        val before = blurred.drawOrder
        // Elapsed milliseconds (capped at 100) as 60-fps frames.
        val stop = blurred.tick(min(delta, 100.0) * 0.06, screenWidth.toDouble(), screenHeight.toDouble(), !motion)
        before.filter { container -> blurred.drawOrder.none { it === container } }
            .forEach { GLES30.glDeleteTextures(1, intArrayOf(it.content.id), 0) }
        val containers = blurred.drawOrder
        if (containers.isEmpty()) {
            publishClear()
            return true
        }
        val filters = BlurredArtworkFilters(screenWidth, screenHeight, flipBulges)
        val stage = ensureStage(filters.targetWidth, filters.targetHeight)
        val outputWidth = scaledSize(viewSize.width)
        val outputHeight = scaledSize(viewSize.height)
        val output = ensureOutput(outputWidth, outputHeight)

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, stage.multisample.framebuffer)
        GLES30.glViewport(0, 0, stage.width, stage.height)
        GLES30.glClearColor(0f, 0f, 0f, 0f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
        // Normal blending on premultiplied colors.
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        val sprite = programs.sprite
        GLES30.glUseProgram(sprite.id)
        GLES30.glUniform2f(sprite["uScreen"], screenWidth.toFloat(), screenHeight.toFloat())
        for (container in containers) {
            bindTexture(0, container.content.id, sprite["uAlbum"])
            GLES30.glUniform1f(sprite["uAlpha"], container.alpha.toFloat())
            for (s in container.sprites) {
                GLES30.glUniform2f(sprite["uCenter"], s.centerX.toFloat(), s.centerY.toFloat())
                GLES30.glUniform1f(sprite["uSize"], s.size.toFloat())
                GLES30.glUniform1f(sprite["uRotation"], s.rotation.toFloat())
                GLES30.glDrawArrays(GLES30.GL_TRIANGLE_STRIP, 0, 4)
            }
        }
        GLES30.glDisable(GLES30.GL_BLEND)
        var source = stage.textures[0]
        var destination = stage.textures[1]
        resolve(stage.multisample, source)

        fun filterPass(program: Program, uniforms: () -> Unit) {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, destination.framebuffer)
            GLES30.glUseProgram(program.id)
            uniforms()
            bindTexture(0, source.texture, program["uSource"])
            GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
            val swap = source
            source = destination
            destination = swap
        }
        fun gaussian(sigma: Double) {
            val texelSigma = sigma / filters.downsample
            val radius = if (texelSigma < 0.25) 0 else min(96, ceil(texelSigma * 3).toInt())
            for (horizontal in listOf(true, false)) {
                filterPass(programs.gaussian) {
                    GLES30.glUniform2f(programs.gaussian["uDirection"],
                        if (horizontal) 1f / stage.width else 0f, if (horizontal) 0f else 1f / stage.height)
                    GLES30.glUniform1f(programs.gaussian["uSigma"], texelSigma.toFloat())
                    GLES30.glUniform1i(programs.gaussian["uRadius"], radius)
                }
            }
        }
        gaussian(filters.sigma)
        filterPass(programs.color) {}
        gaussian(BlurredArtworkFilters.finalSigma)

        // The output blends onto opaque black.
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, output.framebuffer)
        GLES30.glViewport(0, 0, outputWidth, outputHeight)
        GLES30.glClearColor(0f, 0f, 0f, 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        val out = programs.output
        GLES30.glUseProgram(out.id)
        GLES30.glUniform2f(out["uFirstCenter"], filters.bulgeCenters[0].first, filters.bulgeCenters[0].second)
        GLES30.glUniform2f(out["uSecondCenter"], filters.bulgeCenters[1].first, filters.bulgeCenters[1].second)
        GLES30.glUniform2f(out["uScreen"], screenWidth.toFloat(), screenHeight.toFloat())
        GLES30.glUniform2f(out["uOutput"], outputWidth.toFloat(), outputHeight.toFloat())
        GLES30.glUniform1f(out["uRadius"], filters.bulgeRadius)
        GLES30.glUniform1f(out["uStrength"], 1f)
        bindTexture(0, source.texture, out["uSource"])
        GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
        GLES30.glDisable(GLES30.GL_BLEND)
        publish(output)
        // Nothing changes on an empty stage, so idle after clearing it.
        return stop || blurred.current == null
    }

    private fun ensureStage(width: Int, height: Int): Stage {
        stage?.takeIf { it.width == width && it.height == height }?.let { return it }
        stage?.let { old -> old.multisample.delete(); old.textures.forEach { it.delete() } }
        // Half-float intermediates keep gradients from banding before the final dither; RGBA8 is the fallback.
        val created = runCatching { createStage(width, height, GLES30.GL_RGBA16F, GLES30.GL_HALF_FLOAT) }.getOrNull()
            ?: createStage(width, height, GLES30.GL_RGBA8, GLES30.GL_UNSIGNED_BYTE)
        stage = created
        return created
    }

    private fun createStage(width: Int, height: Int, format: Int, type: Int): Stage {
        val textures = arrayOf(
            Target.texture(width, height, format, GLES30.GL_RGBA, type),
            Target.texture(width, height, format, GLES30.GL_RGBA, type),
        )
        val multisample = try {
            Target.renderbuffer(width, height, format, maxSamples(format))
        } catch (error: Exception) {
            textures.forEach { it.delete() }
            throw error
        }
        return Stage(width, height, multisample, textures)
    }

    // Shared GL plumbing

    private class Program(val id: Int) {
        private val locations = HashMap<String, Int>()
        operator fun get(name: String): Int = locations.getOrPut(name) { GLES30.glGetUniformLocation(id, name) }
    }

    private class Programs(
        val mesh: Program, val meshComposite: Program,
        val sprite: Program, val gaussian: Program, val color: Program, val output: Program,
    ) {
        fun delete() = listOf(mesh, meshComposite, sprite, gaussian, color, output).forEach { GLES30.glDeleteProgram(it.id) }
    }

    /** A framebuffer backed by a texture, or by a (multisampled) renderbuffer. */
    private class Target(val width: Int, val height: Int, val framebuffer: Int, val texture: Int, val renderbuffer: Int) {
        fun delete() {
            GLES30.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
            if (texture != 0) GLES30.glDeleteTextures(1, intArrayOf(texture), 0)
            if (renderbuffer != 0) GLES30.glDeleteRenderbuffers(1, intArrayOf(renderbuffer), 0)
        }

        companion object {
            fun texture(width: Int, height: Int, internalFormat: Int, format: Int, type: Int): Target {
                val ids = IntArray(1)
                GLES30.glGenTextures(1, ids, 0)
                GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, ids[0])
                GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, internalFormat, width, height, 0, format, type, null)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
                return attach(width, height, ids[0], 0) {
                    GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, ids[0], 0)
                }
            }

            fun renderbuffer(width: Int, height: Int, internalFormat: Int, samples: Int): Target {
                val ids = IntArray(1)
                GLES30.glGenRenderbuffers(1, ids, 0)
                GLES30.glBindRenderbuffer(GLES30.GL_RENDERBUFFER, ids[0])
                GLES30.glRenderbufferStorageMultisample(GLES30.GL_RENDERBUFFER, samples, internalFormat, width, height)
                return attach(width, height, 0, ids[0]) {
                    GLES30.glFramebufferRenderbuffer(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_RENDERBUFFER, ids[0])
                }
            }

            private fun attach(width: Int, height: Int, texture: Int, renderbuffer: Int, attachment: () -> Unit): Target {
                val ids = IntArray(1)
                GLES30.glGenFramebuffers(1, ids, 0)
                GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, ids[0])
                attachment()
                val target = Target(width, height, ids[0], texture, renderbuffer)
                val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
                val error = GLES30.glGetError()
                if (status != GLES30.GL_FRAMEBUFFER_COMPLETE || error != GLES30.GL_NO_ERROR) {
                    target.delete()
                    error("Incomplete living artwork framebuffer: status $status, error $error")
                }
                return target
            }
        }
    }

    private fun maxSamples(format: Int): Int {
        val samples = IntArray(1)
        GLES30.glGetInternalformativ(GLES30.GL_RENDERBUFFER, format, GLES30.GL_SAMPLES, 1, samples, 0)
        GLES30.glGetError()
        return samples[0].coerceIn(0, SAMPLE_COUNT)
    }

    private fun resolve(from: Target, to: Target) {
        GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, from.framebuffer)
        GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, to.framebuffer)
        GLES30.glBlitFramebuffer(0, 0, from.width, from.height, 0, 0, to.width, to.height,
            GLES30.GL_COLOR_BUFFER_BIT, GLES30.GL_NEAREST)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
    }

    private fun ensureOutput(width: Int, height: Int): Target {
        output?.takeIf { it.width == width && it.height == height }?.let { return it }
        output?.delete()
        pixels = ByteBuffer.allocateDirect(width * height * 4).order(ByteOrder.nativeOrder())
        return Target.texture(width, height, GLES30.GL_RGBA8, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE).also { output = it }
    }

    private fun scaledSize(pixels: Int) = max(1, (pixels * OUTPUT_SCALE).roundToInt())

    private fun genTexture(): Int {
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        return ids[0]
    }

    private fun setSampling(minFilter: Int, magFilter: Int, wrap: Int) {
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, minFilter)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, magFilter)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, wrap)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, wrap)
    }

    private fun bindTexture(unit: Int, texture: Int, location: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glUniform1i(location, unit)
    }

    private fun checkGl(stage: String) {
        val error = GLES30.glGetError()
        check(error == GLES30.GL_NO_ERROR) { "Living artwork $stage failed with GL error $error" }
    }

    private fun publish(target: Target) {
        val buffer = checkNotNull(pixels)
        buffer.rewind()
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glPixelStorei(GLES30.GL_PACK_ALIGNMENT, 1)
        GLES30.glReadPixels(0, 0, target.width, target.height, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, buffer)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        checkGl("frame readback")
        buffer.rewind()
        // Never mutate published bitmaps: Compose and Haze may still be drawing them.
        val bitmap = Bitmap.createBitmap(target.width, target.height, Bitmap.Config.ARGB_8888)
        bitmap.copyPixelsFromBuffer(buffer)
        pendingImage = bitmap.asImageBitmap()
        pendingClear = false
        mainHandler.removeCallbacks(publishFrame)
        mainHandler.post(publishFrame)
    }

    private fun publishClear() {
        pendingImage = null
        pendingClear = true
        mainHandler.removeCallbacks(publishFrame)
        mainHandler.post(publishFrame)
    }

    private fun ensureContext() {
        if (programs != null) return
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        check(EGL14.eglInitialize(display, IntArray(2), 0, IntArray(2), 0))
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        check(EGL14.eglChooseConfig(display, intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGLExt.EGL_OPENGL_ES3_BIT_KHR,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_NONE,
        ), 0, configs, 0, 1, count, 0) && count[0] > 0)
        context = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0)
        check(context != EGL14.EGL_NO_CONTEXT)
        // Frames render into framebuffer objects; the pbuffer only makes the context current.
        surface = EGL14.eglCreatePbufferSurface(display, configs[0], intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        check(surface != EGL14.EGL_NO_SURFACE && EGL14.eglMakeCurrent(display, surface, surface, context))
        programs = Programs(
            mesh = Program(link(MeshVertexShader, MeshFragmentShader)),
            meshComposite = Program(link(FullscreenTriangleVertexShader, MeshCompositeFragmentShader)),
            sprite = Program(link(BlurredSpriteVertexShader, BlurredSpriteFragmentShader)),
            gaussian = Program(link(FullscreenTriangleVertexShader, BlurredGaussianFragmentShader)),
            color = Program(link(FullscreenTriangleVertexShader, BlurredColorFragmentShader)),
            output = Program(link(FullscreenTriangleVertexShader, BlurredOutputFragmentShader)),
        )
    }

    private fun link(vertexSource: String, fragmentSource: String): Int {
        val vertex = compileShader(GLES30.GL_VERTEX_SHADER, vertexSource)
        try {
            val fragment = compileShader(GLES30.GL_FRAGMENT_SHADER, fragmentSource)
            try {
                val program = GLES30.glCreateProgram()
                GLES30.glAttachShader(program, vertex)
                GLES30.glAttachShader(program, fragment)
                GLES30.glLinkProgram(program)
                val linked = IntArray(1)
                GLES30.glGetProgramiv(program, GLES30.GL_LINK_STATUS, linked, 0)
                if (linked[0] == 0) {
                    val message = GLES30.glGetProgramInfoLog(program)
                    GLES30.glDeleteProgram(program)
                    error(message)
                }
                return program
            } finally { GLES30.glDeleteShader(fragment) }
        } finally { GLES30.glDeleteShader(vertex) }
    }

    private fun compileShader(type: Int, source: String): Int {
        val shader = GLES30.glCreateShader(type)
        GLES30.glShaderSource(shader, source)
        GLES30.glCompileShader(shader)
        val compiled = IntArray(1)
        GLES30.glGetShaderiv(shader, GLES30.GL_COMPILE_STATUS, compiled, 0)
        if (compiled[0] == 0) {
            val message = GLES30.glGetShaderInfoLog(shader)
            GLES30.glDeleteShader(shader)
            error(message)
        }
        return shader
    }

    /** Drops every cover; GL objects are released while the context is current. */
    private fun clearScenes() {
        if (programs != null) {
            mesh.layers.forEach { deleteMeshLayer(it.content) }
            blurred.drawOrder.forEach { GLES30.glDeleteTextures(1, intArrayOf(it.content.id), 0) }
        }
        mesh.layers.clear()
        mesh.isNoCover = true
        meshFrameTime = 0.0
        blurred.clear()
    }

    private fun fail(error: Exception) {
        android.util.Log.w("LivingArtwork", "Falling back to solid background", error)
        failed = true
        release()
        mainHandler.post { if (!closed) onFailure() }
    }

    private fun release() {
        handler.removeCallbacks(frame)
        if (display != EGL14.EGL_NO_DISPLAY) {
            if (programs != null && context != EGL14.EGL_NO_CONTEXT) {
                clearScenes()
                output?.delete()
                meshTargets?.let { it.multisample.delete(); it.resolved.delete() }
                stage?.let { old -> old.multisample.delete(); old.textures.forEach { it.delete() } }
                programs?.delete()
            }
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (surface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, surface)
            if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
            EGL14.eglTerminate(display)
            EGL14.eglReleaseThread()
        }
        mesh.layers.clear()
        blurred.clear()
        programs = null
        output = null
        meshTargets = null
        stage = null
        display = EGL14.EGL_NO_DISPLAY
        context = EGL14.EGL_NO_CONTEXT
        surface = EGL14.EGL_NO_SURFACE
        pixels = null
        mainHandler.removeCallbacks(publishFrame)
        pendingImage = null
    }

    fun close() {
        if (closed) return
        closed = true
        handler.post { release(); thread.quitSafely() }
    }

    private companion object {
        /** About 30 fps. */
        const val FRAME_INTERVAL_MS = 33L
        /** Readback resolution relative to the view's pixels; both renderers are soft enough to upscale. */
        const val OUTPUT_SCALE = 0.2f
        const val SAMPLE_COUNT = 4
    }
}
