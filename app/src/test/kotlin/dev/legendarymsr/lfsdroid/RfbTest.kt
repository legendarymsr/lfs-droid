package dev.legendarymsr.lfsdroid

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream

class RfbTest {
    @Test fun protocolVersionParsingAndNegotiation() {
        assertEquals(3 to 8, RfbProtocol.parseProtocolVersion("RFB 003.008\n".toByteArray()))
        assertEquals(3 to 3, RfbProtocol.parseProtocolVersion("RFB 003.003\n".toByteArray()))
        assertEquals("RFB 003.008\n", RfbProtocol.chooseProtocolVersion(3, 8))
        assertEquals("RFB 003.008\n", RfbProtocol.chooseProtocolVersion(3, 9))
        assertEquals("RFB 003.007\n", RfbProtocol.chooseProtocolVersion(3, 7))
        assertEquals("RFB 003.003\n", RfbProtocol.chooseProtocolVersion(3, 3))
    }

    @Test fun clientMessageEncoders() {
        val pf = RfbProtocol.encodeSetPixelFormat32Bgra()
        assertEquals(20, pf.size)
        assertEquals(0, pf[0].toInt())
        assertEquals(32, pf[4].toInt())
        assertEquals(24, pf[5].toInt())
        assertEquals(0, pf[6].toInt()) // little-endian
        assertEquals(1, pf[7].toInt()) // true-color

        val enc = RfbProtocol.encodeSetEncodings(intArrayOf(RfbProtocol.ENC_COPYRECT, RfbProtocol.ENC_RAW, RfbProtocol.ENC_DESKTOP_SIZE))
        assertEquals(16, enc.size)
        assertEquals(2, enc[0].toInt())
        assertEquals(3, enc[3].toInt())
        assertEquals(-223, ((enc[12].toInt() shl 24) or ((enc[13].toInt() and 0xFF) shl 16) or ((enc[14].toInt() and 0xFF) shl 8) or (enc[15].toInt() and 0xFF)))

        val req = RfbProtocol.encodeFramebufferUpdateRequest(true, 10, 20, 720, 1280)
        assertArrayEquals(byteArrayOf(3, 1, 0, 10, 0, 20, 2, 0xD0.toByte(), 5, 0), req)

        val key = RfbProtocol.encodeKeyEvent(X11Keysym.RETURN, true)
        assertArrayEquals(byteArrayOf(4, 1, 0, 0, 0, 0, 0xFF.toByte(), 0x0D), key)

        val ptr = RfbProtocol.encodePointerEvent(RfbProtocol.BTN_RIGHT, 300, 500)
        assertArrayEquals(byteArrayOf(5, 4, 1, 44, 1, 0xF4.toByte()), ptr)
    }

    @Test fun keysymMapping() {
        assertEquals('a'.code, X11Keysym.fromChar('a'))
        assertEquals('Z'.code, X11Keysym.fromChar('Z'))
        assertEquals(X11Keysym.RETURN, X11Keysym.fromChar('\n'))
        assertEquals(X11Keysym.RETURN, X11Keysym.fromChar('\r'))
        assertEquals(X11Keysym.TAB, X11Keysym.fromChar('\t'))
        assertEquals(X11Keysym.BACKSPACE, X11Keysym.fromChar('\u007f'))
        assertEquals(0x010020AC, X11Keysym.fromChar('€'))
    }

    @Test fun framebufferRawCopyRectAndDesktopSize() {
        val fb = RfbFramebuffer(4, 4)
        // 2x1 Raw rect at (1, 1): pixel0 = #7AA2F7 (Tokyo blue), pixel1 = #BB9AF7 (Tokyo purple)
        val raw = byteArrayOf(
            0xF7.toByte(), 0xA2.toByte(), 0x7A, 0x00,
            0xF7.toByte(), 0x9A.toByte(), 0xBB.toByte(), 0x00,
        )
        fb.applyRaw(1, 1, 2, 1, raw)
        assertEquals(0xFF7AA2F7.toInt(), fb.pixels[1 * 4 + 1])
        assertEquals(0xFFBB9AF7.toInt(), fb.pixels[1 * 4 + 2])
        assertEquals(RfbFramebuffer.BG_COLOR, fb.pixels[0])

        // Overlap-safe CopyRect from (1, 1) to (2, 1), 2x1
        fb.applyCopyRect(2, 1, 2, 1, 1, 1)
        assertEquals(0xFF7AA2F7.toInt(), fb.pixels[1 * 4 + 2])
        assertEquals(0xFFBB9AF7.toInt(), fb.pixels[1 * 4 + 3])
    }

    @Test fun readServerMessagesStream() {
        val fb = RfbFramebuffer(4, 4)
        val buf = ByteArrayOutputStream()
        val dos = DataOutputStream(buf)

        // 1) FramebufferUpdate with Raw (1x1 at 0,0) + CopyRect (1x1 from 0,0 to 1,0)
        dos.writeByte(RfbProtocol.MSG_FRAMEBUFFER_UPDATE)
        dos.writeByte(0) // padding
        dos.writeShort(2) // 2 rects
        // Rect 1: Raw 1x1 at (0,0) = #9ECE6A (Tokyo green) -> BGRX = 6A, CE, 9E, 00
        dos.writeShort(0); dos.writeShort(0); dos.writeShort(1); dos.writeShort(1)
        dos.writeInt(RfbProtocol.ENC_RAW)
        dos.write(byteArrayOf(0x6A, 0xCE.toByte(), 0x9E.toByte(), 0x00))
        // Rect 2: CopyRect 1x1 from (0,0) to (1,0)
        dos.writeShort(1); dos.writeShort(0); dos.writeShort(1); dos.writeShort(1)
        dos.writeInt(RfbProtocol.ENC_COPYRECT)
        dos.writeShort(0); dos.writeShort(0)

        // 2) Bell
        dos.writeByte(RfbProtocol.MSG_BELL)

        // 3) ServerCutText ("hi")
        dos.writeByte(RfbProtocol.MSG_SERVER_CUT_TEXT)
        dos.write(byteArrayOf(0, 0, 0))
        dos.writeInt(2)
        dos.write("hi".toByteArray())

        // 4) DesktopSize resize to 8x6
        dos.writeByte(RfbProtocol.MSG_FRAMEBUFFER_UPDATE)
        dos.writeByte(0)
        dos.writeShort(1)
        dos.writeShort(0); dos.writeShort(0); dos.writeShort(8); dos.writeShort(6)
        dos.writeInt(RfbProtocol.ENC_DESKTOP_SIZE)

        val dis = DataInputStream(ByteArrayInputStream(buf.toByteArray()))
        assertTrue(readRfbServerMessage(dis, fb))
        assertEquals(0xFF9ECE6A.toInt(), fb.pixels[0])
        assertEquals(0xFF9ECE6A.toInt(), fb.pixels[1])

        assertFalse(readRfbServerMessage(dis, fb)) // Bell
        assertFalse(readRfbServerMessage(dis, fb)) // ServerCutText

        assertTrue(readRfbServerMessage(dis, fb)) // DesktopSize
        assertEquals(8, fb.width)
        assertEquals(6, fb.height)
    }

    @Test fun desktopResolutionAndTouchMapping() {
        val (w, h) = desktopResolutionFor(1080, 2400)
        assertTrue(w % 2 == 0 && h % 2 == 0)
        assertTrue(w <= 720 && h <= 1280)
        assertEquals(0 to 0, mapTouchToFramebuffer(0f, 0f, 0, 0, 100, 200, 500, 1000))
        assertEquals(499 to 999, mapTouchToFramebuffer(100f, 200f, 0, 0, 100, 200, 500, 1000))
        assertEquals(250 to 500, mapTouchToFramebuffer(150f, 200f, 100, 100, 100, 200, 501, 1001))
    }
}
