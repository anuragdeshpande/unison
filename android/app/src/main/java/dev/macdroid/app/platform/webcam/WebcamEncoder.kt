package dev.macdroid.app.platform.webcam

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.view.Surface
import java.nio.ByteBuffer

/** Low-latency H.264 hardware encoder wrapping Android `MediaCodec` surface input for Relay Webcam streaming. */
class WebcamEncoder(
    val width: Int,
    val height: Int,
    val fps: Int,
    private val onEncodedUnit: (data: ByteArray, isConfig: Boolean, isKeyFrame: Boolean, ptsMicros: Long) -> Unit,
) {
    private var codec: MediaCodec? = null
    var inputSurface: Surface? = null
        private set

    fun start() {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, width * height * 4)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        inputSurface = encoder.createInputSurface()
        encoder.start()
        codec = encoder
    }

    fun drainOnce() {
        val encoder = codec ?: return
        val info = MediaCodec.BufferInfo()
        while (true) {
            val outIndex = encoder.dequeueOutputBuffer(info, 10_000L)
            if (outIndex < 0) break
            val buf: ByteBuffer? = encoder.getOutputBuffer(outIndex)
            if (buf != null && info.size > 0) {
                buf.position(info.offset)
                buf.limit(info.offset + info.size)
                val bytes = ByteArray(info.size)
                buf.get(bytes)
                val isConfig = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                onEncodedUnit(bytes, isConfig, isKey, info.presentationTimeUs)
            }
            encoder.releaseOutputBuffer(outIndex, false)
        }
    }

    fun stop() {
        runCatching { codec?.signalEndOfInputStream() }
        runCatching { codec?.stop() }
        runCatching { codec?.release() }
        codec = null
        inputSurface = null
    }
}
