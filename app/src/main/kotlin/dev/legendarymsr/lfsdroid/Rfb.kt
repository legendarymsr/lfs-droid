package dev.legendarymsr.lfsdroid

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean

/** Standard X11 keysyms used by RFB KeyEvent messages. */
object X11Keysym {
    const val BACKSPACE = 0xFF08
    const val TAB = 0xFF09
    const val RETURN = 0xFF0D
    const val ESC = 0xFF1B
    const val HOME = 0xFF50
    const val LEFT = 0xFF51
    const val UP = 0xFF52
    const val RIGHT = 0xFF53
    const val DOWN = 0xFF54
    const val PAGE_UP = 0xFF55
    const val PAGE_DOWN = 0xFF56
    const val END = 0xFF57
    const val DELETE = 0xFFFF
    const val SHIFT_L = 0xFFE1
    const val CTRL_L = 0xFFE3
    const val ALT_L = 0xFFE9
    const val SUPER_L = 0xFFEB

    /** Maps a Kotlin Char to its X11 keysym (RFC 6143 §7.5.4). */
    fun fromChar(c: Char): Int = when (c) {
        '\n', '\r' -> RETURN
        '\t' -> TAB
        '\b', '\u007f' -> BACKSPACE
        else -> when (val code = c.code) {
            in 0x20..0x7E -> code
            in 0xA0..0xFF -> code
            else -> if (code >= 0x100) 0x01000000 or code else 0
        }
    }
}

/** Pure-Kotlin RFB (VNC, RFC 6143) wire encoders and decoders. */
object RfbProtocol {
    const val ENC_RAW = 0
    const val ENC_COPYRECT = 1
    const val ENC_DESKTOP_SIZE = -223

    const val SEC_INVALID = 0
    const val SEC_NONE = 1

    const val MSG_FRAMEBUFFER_UPDATE = 0
    const val MSG_SET_COLOR_MAP = 1
    const val MSG_BELL = 2
    const val MSG_SERVER_CUT_TEXT = 3

    const val BTN_LEFT = 1
    const val BTN_MIDDLE = 2
    const val BTN_RIGHT = 4
    const val BTN_SCROLL_UP = 8
    const val BTN_SCROLL_DOWN = 16

    /** Parses a 12-byte RFB protocol banner ("RFB 003.008\n") into (major, minor). */
    fun parseProtocolVersion(banner: ByteArray): Pair<Int, Int> {
        require(banner.size == 12) { "expected 12-byte RFB banner, got ${banner.size}" }
        val s = String(banner, Charsets.US_ASCII)
        require(s.startsWith("RFB ") && s[7] == '.' && s[11] == '\n') { "invalid RFB banner: $s" }
        val major = s.substring(4, 7).toIntOrNull() ?: error("invalid RFB major version: $s")
        val minor = s.substring(8, 11).toIntOrNull() ?: error("invalid RFB minor version: $s")
        return major to minor
    }

    /** Picks the highest RFB version we speak (3.8, 3.7, or 3.3). */
    fun chooseProtocolVersion(serverMajor: Int, serverMinor: Int): String = when {
        serverMajor > 3 || (serverMajor == 3 && serverMinor >= 8) -> "RFB 003.008\n"
        serverMajor == 3 && serverMinor == 7 -> "RFB 003.007\n"
        else -> "RFB 003.003\n"
    }

    /**
     * SetPixelFormat (type 0): 32-bit true-color little-endian BGRX.
     * Each 4-byte pixel [B, G, R, X] maps directly to Android ARGB_8888 Int (0xFFRRGGBB).
     */
    fun encodeSetPixelFormat32Bgra(): ByteArray = byteArrayOf(
        0, 0, 0, 0,              // message-type=0, 3 bytes padding
        32,                      // bits-per-pixel
        24,                      // depth
        0,                       // big-endian-flag = false
        1,                       // true-color-flag = true
        0, 0xFF.toByte(),        // red-max = 255
        0, 0xFF.toByte(),        // green-max = 255
        0, 0xFF.toByte(),        // blue-max = 255
        16,                      // red-shift
        8,                       // green-shift
        0,                       // blue-shift
        0, 0, 0,                 // 3 bytes padding
    )

    /** SetEncodings (type 2). */
    fun encodeSetEncodings(encodings: IntArray): ByteArray {
        val out = ByteArray(4 + encodings.size * 4)
        out[0] = 2
        out[2] = ((encodings.size shr 8) and 0xFF).toByte()
        out[3] = (encodings.size and 0xFF).toByte()
        var p = 4
        for (enc in encodings) {
            out[p++] = ((enc ushr 24) and 0xFF).toByte()
            out[p++] = ((enc ushr 16) and 0xFF).toByte()
            out[p++] = ((enc ushr 8) and 0xFF).toByte()
            out[p++] = (enc and 0xFF).toByte()
        }
        return out
    }

    /** FramebufferUpdateRequest (type 3). */
    fun encodeFramebufferUpdateRequest(incremental: Boolean, x: Int, y: Int, w: Int, h: Int): ByteArray = byteArrayOf(
        3,
        if (incremental) 1 else 0,
        ((x shr 8) and 0xFF).toByte(), (x and 0xFF).toByte(),
        ((y shr 8) and 0xFF).toByte(), (y and 0xFF).toByte(),
        ((w shr 8) and 0xFF).toByte(), (w and 0xFF).toByte(),
        ((h shr 8) and 0xFF).toByte(), (h and 0xFF).toByte(),
    )

    /** KeyEvent (type 4). */
    fun encodeKeyEvent(keysym: Int, down: Boolean): ByteArray = byteArrayOf(
        4,
        if (down) 1 else 0,
        0, 0,
        ((keysym ushr 24) and 0xFF).toByte(),
        ((keysym ushr 16) and 0xFF).toByte(),
        ((keysym ushr 8) and 0xFF).toByte(),
        (keysym and 0xFF).toByte(),
    )

    /** PointerEvent (type 5). */
    fun encodePointerEvent(buttonMask: Int, x: Int, y: Int): ByteArray {
        val cx = x.coerceIn(0, 65535)
        val cy = y.coerceIn(0, 65535)
        return byteArrayOf(
            5,
            (buttonMask and 0xFF).toByte(),
            ((cx shr 8) and 0xFF).toByte(), (cx and 0xFF).toByte(),
            ((cy shr 8) and 0xFF).toByte(), (cy and 0xFF).toByte(),
        )
    }

    /** Decodes one 32-bit little-endian BGRX pixel at [offset] to 0xFFRRGGBB. */
    fun decodeBgra32(src: ByteArray, offset: Int): Int {
        val b = src[offset].toInt() and 0xFF
        val g = src[offset + 1].toInt() and 0xFF
        val r = src[offset + 2].toInt() and 0xFF
        return (0xFF shl 24) or (r shl 16) or (g shl 8) or b
    }
}

/** In-memory ARGB_8888 framebuffer updated by Raw, CopyRect and DesktopSize rectangles. */
class RfbFramebuffer(width: Int = 1, height: Int = 1) {
    var width: Int = width.coerceAtLeast(1)
        private set
    var height: Int = height.coerceAtLeast(1)
        private set
    var pixels: IntArray = IntArray(this.width * this.height) { BG_COLOR }
        private set

    fun resize(newWidth: Int, newHeight: Int) {
        val w = newWidth.coerceAtLeast(1)
        val h = newHeight.coerceAtLeast(1)
        if (w == width && h == height) return
        width = w
        height = h
        pixels = IntArray(w * h) { BG_COLOR }
    }

    /** Copies a Raw 32-bit BGRX rectangle into the framebuffer. */
    fun applyRaw(x: Int, y: Int, w: Int, h: Int, data: ByteArray, dataOffset: Int = 0) {
        if (w <= 0 || h <= 0) return
        val maxY = minOf(h, height - y)
        val maxX = minOf(w, width - x)
        if (maxY <= 0 || maxX <= 0) return
        val startY = maxOf(0, -y)
        val startX = maxOf(0, -x)
        for (row in startY until maxY) {
            val dstRow = (y + row) * width + x
            val srcRow = dataOffset + (row * w) * 4
            for (col in startX until maxX) {
                pixels[dstRow + col] = RfbProtocol.decodeBgra32(data, srcRow + col * 4)
            }
        }
    }

    /** Copies an existing framebuffer rectangle from (srcX, srcY) to (dstX, dstY), overlap-safe. */
    fun applyCopyRect(dstX: Int, dstY: Int, w: Int, h: Int, srcX: Int, srcY: Int) {
        if (w <= 0 || h <= 0) return
        val copyW = minOf(w, width - dstX, width - srcX)
        val copyH = minOf(h, height - dstY, height - srcY)
        if (copyW <= 0 || copyH <= 0 || dstX < 0 || dstY < 0 || srcX < 0 || srcY < 0) return
        // Copy via temporary buffer so any overlap direction is always exact.
        val tmp = IntArray(copyW * copyH)
        for (row in 0 until copyH) {
            System.arraycopy(pixels, (srcY + row) * width + srcX, tmp, row * copyW, copyW)
        }
        for (row in 0 until copyH) {
            System.arraycopy(tmp, row * copyW, pixels, (dstY + row) * width + dstX, copyW)
        }
    }

    companion object {
        const val BG_COLOR = 0xFF1A1B26.toInt() // Tokyo Night bg
    }
}

/** Reads one RFB server-to-client message from [input] and applies it to [fb]. Returns true if the framebuffer changed. */
fun readRfbServerMessage(input: DataInputStream, fb: RfbFramebuffer): Boolean {
    val type = input.readUnsignedByte()
    return when (type) {
        RfbProtocol.MSG_FRAMEBUFFER_UPDATE -> {
            input.readUnsignedByte() // padding
            val numRects = input.readUnsignedShort()
            var changed = false
            for (i in 0 until numRects) {
                val x = input.readUnsignedShort()
                val y = input.readUnsignedShort()
                val w = input.readUnsignedShort()
                val h = input.readUnsignedShort()
                val enc = input.readInt()
                when (enc) {
                    RfbProtocol.ENC_RAW -> {
                        val bytes = ByteArray(w * h * 4)
                        input.readFully(bytes)
                        fb.applyRaw(x, y, w, h, bytes)
                        changed = true
                    }
                    RfbProtocol.ENC_COPYRECT -> {
                        val srcX = input.readUnsignedShort()
                        val srcY = input.readUnsignedShort()
                        fb.applyCopyRect(x, y, w, h, srcX, srcY)
                        changed = true
                    }
                    RfbProtocol.ENC_DESKTOP_SIZE -> {
                        fb.resize(w, h)
                        changed = true
                    }
                    else -> throw IOException("unsupported RFB encoding: $enc")
                }
            }
            changed
        }
        RfbProtocol.MSG_SET_COLOR_MAP -> {
            input.readUnsignedByte() // padding
            input.readUnsignedShort() // first-color
            val count = input.readUnsignedShort()
            skipFully(input, count * 6L)
            false
        }
        RfbProtocol.MSG_BELL -> false
        RfbProtocol.MSG_SERVER_CUT_TEXT -> {
            skipFully(input, 3)
            val len = input.readInt().toLong() and 0xFFFFFFFFL
            skipFully(input, len)
            false
        }
        else -> throw IOException("unknown RFB server message type: $type")
    }
}

private fun skipFully(input: DataInputStream, count: Long) {
    var rem = count
    val scratch = ByteArray(4096)
    while (rem > 0) {
        val n = input.read(scratch, 0, minOf(rem, scratch.size.toLong()).toInt())
        if (n < 0) throw EOFException("unexpected EOF skipping $rem bytes")
        rem -= n
    }
}

/**
 * Minimal localhost RFB/VNC client (RFC 6143, Security None, Raw + CopyRect + DesktopSize).
 * Runs its reader on a daemon thread; writes are synchronized and safe to call from any thread.
 */
class RfbClient(
    private val host: String = "127.0.0.1",
    private val port: Int = 5901,
    private val onConnected: (width: Int, height: Int, name: String) -> Unit = { _, _, _ -> },
    private val onFrame: (width: Int, height: Int, pixels: IntArray) -> Unit = { _, _, _ -> },
    private val onDisconnected: (String?) -> Unit = {},
) : AutoCloseable {
    private val closed = AtomicBoolean(false)
    private val writeLock = Any()
    @Volatile private var socket: Socket? = null
    @Volatile private var out: DataOutputStream? = null
    val framebuffer = RfbFramebuffer()

    fun start() {
        Thread({
            var err: String? = null
            try {
                runLoop()
            } catch (e: Exception) {
                if (!closed.get()) err = e.message ?: e.javaClass.simpleName
            } finally {
                close()
                onDisconnected(err)
            }
        }, "lfs-rfb").apply { isDaemon = true; start() }
    }

    private fun runLoop() {
        val s = Socket()
        s.tcpNoDelay = true
        s.connect(InetSocketAddress(host, port), 5000)
        socket = s
        val input = DataInputStream(BufferedInputStream(s.getInputStream(), 64 * 1024))
        val output = DataOutputStream(BufferedOutputStream(s.getOutputStream(), 8 * 1024))
        out = output

        // 1. ProtocolVersion handshake
        val banner = ByteArray(12)
        input.readFully(banner)
        val (major, minor) = RfbProtocol.parseProtocolVersion(banner)
        val chosen = RfbProtocol.chooseProtocolVersion(major, minor)
        val is38 = chosen.startsWith("RFB 003.008")
        val is37 = chosen.startsWith("RFB 003.007")
        synchronized(writeLock) {
            output.write(chosen.toByteArray(Charsets.US_ASCII))
            output.flush()
        }

        // 2. Security handshake (None = 1)
        if (is38 || is37) {
            val n = input.readUnsignedByte()
            if (n == 0) {
                val rlen = input.readInt()
                val rbuf = ByteArray(rlen.coerceIn(0, 4096))
                input.readFully(rbuf)
                throw IOException("VNC refused connection: ${String(rbuf, Charsets.UTF_8)}")
            }
            val types = ByteArray(n)
            input.readFully(types)
            if (types.none { (it.toInt() and 0xFF) == RfbProtocol.SEC_NONE }) {
                throw IOException("VNC server does not allow Security=None")
            }
            synchronized(writeLock) {
                output.writeByte(RfbProtocol.SEC_NONE)
                output.flush()
            }
            if (is38) {
                val secRes = input.readInt()
                if (secRes != 0) {
                    val rlen = input.readInt()
                    val rbuf = ByteArray(rlen.coerceIn(0, 4096))
                    input.readFully(rbuf)
                    throw IOException("VNC auth failed: ${String(rbuf, Charsets.UTF_8)}")
                }
            }
        } else {
            val secType = input.readInt()
            if (secType == RfbProtocol.SEC_INVALID) {
                val rlen = input.readInt()
                val rbuf = ByteArray(rlen.coerceIn(0, 4096))
                input.readFully(rbuf)
                throw IOException("VNC refused connection: ${String(rbuf, Charsets.UTF_8)}")
            }
            if (secType != RfbProtocol.SEC_NONE) throw IOException("unsupported RFB 3.3 security type: $secType")
        }

        // 3. ClientInit (shared = 1) & ServerInit
        synchronized(writeLock) {
            output.writeByte(1)
            output.flush()
        }
        val fbW = input.readUnsignedShort()
        val fbH = input.readUnsignedShort()
        skipFully(input, 16) // server's default pixel format (we set our own below)
        val nameLen = input.readInt().coerceIn(0, 4096)
        val nameBytes = ByteArray(nameLen)
        input.readFully(nameBytes)
        val desktopName = String(nameBytes, Charsets.UTF_8)

        framebuffer.resize(fbW, fbH)

        // 4. Configure 32-bit BGRA pixel format + encodings, request initial full frame
        sendRaw(RfbProtocol.encodeSetPixelFormat32Bgra())
        sendRaw(RfbProtocol.encodeSetEncodings(intArrayOf(RfbProtocol.ENC_COPYRECT, RfbProtocol.ENC_RAW, RfbProtocol.ENC_DESKTOP_SIZE)))
        sendRaw(RfbProtocol.encodeFramebufferUpdateRequest(false, 0, 0, framebuffer.width, framebuffer.height))
        onConnected(fbW, fbH, desktopName)

        // 5. Server message loop
        while (!closed.get()) {
            val changed = readRfbServerMessage(input, framebuffer)
            if (changed) {
                val snapshot = framebuffer.pixels.copyOf()
                onFrame(framebuffer.width, framebuffer.height, snapshot)
                sendRaw(RfbProtocol.encodeFramebufferUpdateRequest(true, 0, 0, framebuffer.width, framebuffer.height))
            }
        }
    }

    private fun sendRaw(bytes: ByteArray) {
        if (closed.get()) return
        val o = out ?: return
        synchronized(writeLock) {
            runCatching {
                o.write(bytes)
                o.flush()
            }
        }
    }

    fun sendKey(keysym: Int, down: Boolean) {
        if (keysym == 0) return
        sendRaw(RfbProtocol.encodeKeyEvent(keysym, down))
    }

    fun sendKeyPress(keysym: Int, modifiers: List<Int> = emptyList()) {
        if (keysym == 0) return
        for (m in modifiers) sendKey(m, true)
        sendKey(keysym, true)
        sendKey(keysym, false)
        for (m in modifiers.asReversed()) sendKey(m, false)
    }

    fun sendPointer(buttonMask: Int, x: Int, y: Int) {
        sendRaw(RfbProtocol.encodePointerEvent(buttonMask, x, y))
    }

    fun sendClick(buttonMask: Int, x: Int, y: Int) {
        sendPointer(0, x, y)
        sendPointer(buttonMask, x, y)
        sendPointer(0, x, y)
    }

    fun sendScroll(up: Boolean, x: Int, y: Int) {
        val btn = if (up) RfbProtocol.BTN_SCROLL_UP else RfbProtocol.BTN_SCROLL_DOWN
        sendPointer(btn, x, y)
        sendPointer(0, x, y)
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        runCatching { socket?.close() }
        socket = null
        out = null
    }
}
