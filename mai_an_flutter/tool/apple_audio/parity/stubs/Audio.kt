package androidx.media3.common.audio

import java.nio.ByteBuffer
import java.nio.ByteOrder

interface AudioProcessor {
    class AudioFormat(@JvmField val sampleRate: Int, @JvmField val channelCount: Int, @JvmField val encoding: Int) {
        companion object { @JvmField val NOT_SET = AudioFormat(-1, -1, -1) }
    }
    companion object { @JvmField val EMPTY_BUFFER: ByteBuffer = ByteBuffer.allocateDirect(0).order(ByteOrder.nativeOrder()) }
}

abstract class BaseAudioProcessor : AudioProcessor {
    protected var inputAudioFormat = AudioProcessor.AudioFormat.NOT_SET
        private set
    private var pendingInput = AudioProcessor.AudioFormat.NOT_SET
    private var buffer = AudioProcessor.EMPTY_BUFFER
    private var outputBuffer = AudioProcessor.EMPTY_BUFFER
    private var inputEnded = false

    fun configure(f: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat { pendingInput = f; return onConfigure(f) }
    fun flush() { outputBuffer = AudioProcessor.EMPTY_BUFFER; inputEnded = false; inputAudioFormat = pendingInput; onFlush() }
    fun queueEndOfStream() { inputEnded = true }
    open fun getOutput(): ByteBuffer { val b = outputBuffer; outputBuffer = AudioProcessor.EMPTY_BUFFER; return b }
    open fun isEnded(): Boolean = inputEnded && outputBuffer === AudioProcessor.EMPTY_BUFFER
    fun reset() { flush(); buffer = AudioProcessor.EMPTY_BUFFER; onReset() }
    protected fun replaceOutputBuffer(size: Int): ByteBuffer {
        if (buffer.capacity() < size) buffer = ByteBuffer.allocateDirect(size).order(ByteOrder.nativeOrder()) else buffer.clear()
        outputBuffer = buffer
        return buffer
    }
    abstract fun queueInput(inputBuffer: ByteBuffer)
    protected open fun onConfigure(f: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat = f
    protected open fun onFlush() {}
    protected open fun onReset() {}
}
