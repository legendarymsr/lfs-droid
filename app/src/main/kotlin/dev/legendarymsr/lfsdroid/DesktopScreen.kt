package dev.legendarymsr.lfsdroid

import android.graphics.Bitmap
import android.graphics.Paint
import android.graphics.Rect
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress
import java.net.Socket
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

private const val VNC_PORT = 5901
private const val KBD_SENTINEL = " "

/** Computes an even framebuffer size matching the viewport aspect ratio, scaled for readability on high-DPI phones. */
fun desktopResolutionFor(viewW: Int, viewH: Int): Pair<Int, Int> {
    if (viewW <= 0 || viewH <= 0) return 720 to 1280
    val maxLong = 1280f
    val maxShort = 720f
    val longSide = maxOf(viewW, viewH).toFloat()
    val shortSide = minOf(viewW, viewH).toFloat()
    val scale = minOf(1f, maxLong / longSide, maxShort / shortSide)
    val w = ((viewW * scale).roundToInt().coerceAtLeast(320) / 2) * 2
    val h = ((viewH * scale).roundToInt().coerceAtLeast(320) / 2) * 2
    return w to h
}

/** Maps a view touch position into framebuffer coordinates given a letterboxed destination rect. */
fun mapTouchToFramebuffer(
    touchX: Float,
    touchY: Float,
    dstLeft: Int,
    dstTop: Int,
    dstWidth: Int,
    dstHeight: Int,
    fbWidth: Int,
    fbHeight: Int,
): Pair<Int, Int> {
    if (dstWidth <= 0 || dstHeight <= 0 || fbWidth <= 0 || fbHeight <= 0) return 0 to 0
    val nx = ((touchX - dstLeft) / dstWidth.toFloat()).coerceIn(0f, 1f)
    val ny = ((touchY - dstTop) / dstHeight.toFloat()).coerceIn(0f, 1f)
    val fx = (nx * (fbWidth - 1)).roundToInt().coerceIn(0, fbWidth - 1)
    val fy = (ny * (fbHeight - 1)).roundToInt().coerceIn(0, fbHeight - 1)
    return fx to fy
}

private fun fitRect(viewW: Int, viewH: Int, fbW: Int, fbH: Int): Rect {
    if (viewW <= 0 || viewH <= 0 || fbW <= 0 || fbH <= 0) return Rect(0, 0, viewW, viewH)
    val scale = minOf(viewW.toFloat() / fbW, viewH.toFloat() / fbH)
    val dw = (fbW * scale).roundToInt().coerceAtLeast(1)
    val dh = (fbH * scale).roundToInt().coerceAtLeast(1)
    val left = (viewW - dw) / 2
    val top = (viewH - dh) / 2
    return Rect(left, top, left + dw, top + dh)
}

@Composable
fun DesktopScreen(builder: Builder, onClose: () -> Unit) {
    var status by remember { mutableStateOf("Starting Xvfb + dwm…") }
    var error by remember { mutableStateOf<String?>(null) }
    var viewSize by remember { mutableStateOf(IntSize.Zero) }
    var bitmap by remember { mutableStateOf<Bitmap?>(null) }
    var frameTick by remember { mutableLongStateOf(0L) }
    var client by remember { mutableStateOf<RfbClient?>(null) }
    var serverProc by remember { mutableStateOf<Process?>(null) }

    // Sticky modifiers for touchscreen dwm control.
    var modSuper by remember { mutableStateOf(false) }
    var modCtrl by remember { mutableStateOf(false) }
    var modAlt by remember { mutableStateOf(false) }

    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    var field by remember { mutableStateOf(TextFieldValue(KBD_SENTINEL, TextRange(1))) }
    val paint = remember { Paint(Paint.FILTER_BITMAP_FLAG) }

    fun activeModifiers(): List<Int> = buildList {
        if (modSuper) add(X11Keysym.SUPER_L)
        if (modCtrl) add(X11Keysym.CTRL_L)
        if (modAlt) add(X11Keysym.ALT_L)
    }

    fun clearModifiers() {
        modSuper = false; modCtrl = false; modAlt = false
    }

    fun sendKey(keysym: Int, extraMods: List<Int> = emptyList()) {
        val c = client ?: return
        val mods = activeModifiers() + extraMods
        c.sendKeyPress(keysym, mods)
        if (mods.isNotEmpty()) clearModifiers()
    }

    fun shutdown() {
        client?.close()
        client = null
        runCatching { serverProc?.destroyForcibly() }
        serverProc = null
        kotlin.concurrent.thread(isDaemon = true) { builder.chroot.stopDesktop() }
    }

    DisposableEffect(Unit) {
        onDispose { shutdown() }
    }

    // Start the chroot desktop once we know the viewport dimensions.
    var launched by remember { mutableStateOf(false) }
    LaunchedEffect(viewSize) {
        if (launched || viewSize.width <= 0 || viewSize.height <= 0) return@LaunchedEffect
        launched = true
        val (fbW, fbH) = desktopResolutionFor(viewSize.width, viewSize.height)
        status = "Starting ${fbW}×${fbH}…"
        withContext(Dispatchers.IO) {
            try {
                runCatching { builder.installScripts() }
                builder.chroot.stopDesktop()
                val script = builder.chroot.desktopScript(fbW, fbH, VNC_PORT)
                val proc = ProcessBuilder("su", "-c", script).redirectErrorStream(true).start()
                serverProc = proc
                val logLines = StringBuilder()
                Thread({
                    runCatching {
                        proc.inputStream.bufferedReader().forEachLine { l ->
                            synchronized(logLines) {
                                if (logLines.length < 4000) logLines.append(l).append('\n')
                            }
                        }
                    }
                }, "lfs-desktop-log").apply { isDaemon = true; start() }

                // Poll 127.0.0.1:5901 until x11vnc starts listening (up to 15 s).
                var ready = false
                for (attempt in 0 until 60) {
                    if (!proc.isAlive) break
                    val ok = runCatching {
                        Socket().use { s -> s.connect(InetSocketAddress("127.0.0.1", VNC_PORT), 250) }
                        true
                    }.getOrDefault(false)
                    if (ok) { ready = true; break }
                    delay(250)
                }
                if (!ready) {
                    val out = synchronized(logLines) { logLines.toString().trim() }
                    error = if (out.isNotEmpty()) "Desktop failed to start:\n$out" else "Timed out waiting for VNC on 127.0.0.1:$VNC_PORT"
                    status = "Failed"
                    return@withContext
                }

                val rfb = RfbClient(
                    host = "127.0.0.1",
                    port = VNC_PORT,
                    onConnected = { w, h, _ ->
                        status = "Connected · ${w}×${h}"
                    },
                    onFrame = { w, h, pixels ->
                        val cur = bitmap
                        val bmp = if (cur != null && cur.width == w && cur.height == h) cur
                        else Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                        bmp.setPixels(pixels, 0, w, 0, 0, w, h)
                        bitmap = bmp
                        frameTick++
                    },
                    onDisconnected = { reason ->
                        if (reason != null && error == null) error = "Disconnected: $reason"
                        status = "Disconnected"
                    },
                )
                client = rfb
                rfb.start()
            } catch (e: Exception) {
                error = e.message ?: e.toString()
                status = "Failed"
            }
        }
    }

    Column(Modifier.fillMaxSize().background(Tokyo.bgDark)) {
        // Top bar
        Row(
            Modifier.fillMaxWidth().background(Tokyo.panel).padding(horizontal = 10.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            BasicText(
                "LFS Desktop · $status",
                style = TextStyle(color = Tokyo.blue, fontSize = 14.sp, fontWeight = FontWeight.Bold),
                maxLines = 1,
                modifier = Modifier.weight(1f),
            )
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                SmallChip("Kbd", Tokyo.purple) {
                    focus.requestFocus()
                    keyboard?.show()
                }
                SmallChip("Close", Tokyo.red) {
                    shutdown()
                    onClose()
                }
            }
        }

        // Hidden text field to capture soft keyboard input (same sentinel pattern as TerminalScreen).
        BasicTextField(
            value = field,
            onValueChange = { nv ->
                val delta = keyboardDelta(field.text, nv.text)
                if (delta.isNotEmpty()) {
                    for (ch in delta) {
                        val ks = X11Keysym.fromChar(ch)
                        if (ks != 0) sendKey(ks)
                    }
                }
                field = TextFieldValue(KBD_SENTINEL, TextRange(1))
            },
            keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Ascii, imeAction = ImeAction.None),
            modifier = Modifier.size(1.dp).focusRequester(focus),
        )

        // Framebuffer viewport
        Box(
            Modifier
                .fillMaxWidth()
                .weight(1f)
                .clipToBounds()
                .background(Tokyo.bgDark)
                .onSizeChanged { viewSize = it }
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val firstDown = awaitFirstDown(requireUnconsumed = false)
                        val downPos = firstDown.position
                        val downTime = System.currentTimeMillis()
                        var moved = false
                        var longPressSent = false
                        var twoFinger = false
                        var lastTwoY = 0f
                        var scrollAccum = 0f

                        fun toFb(pos: Offset): Pair<Int, Int> {
                            val bmp = bitmap ?: return 0 to 0
                            val dst = fitRect(size.width, size.height, bmp.width, bmp.height)
                            return mapTouchToFramebuffer(pos.x, pos.y, dst.left, dst.top, dst.width(), dst.height(), bmp.width, bmp.height)
                        }

                        while (true) {
                            val event = awaitPointerEvent()
                            val pressed = event.changes.filter { it.pressed }
                            if (pressed.isEmpty()) {
                                if (!twoFinger && !moved && !longPressSent) {
                                    val elapsed = System.currentTimeMillis() - downTime
                                    val (fx, fy) = toFb(downPos)
                                    if (elapsed >= 450L) client?.sendClick(RfbProtocol.BTN_RIGHT, fx, fy)
                                    else client?.sendClick(RfbProtocol.BTN_LEFT, fx, fy)
                                }
                                break
                            }
                            if (pressed.size >= 2) {
                                val avgY = (pressed[0].position.y + pressed[1].position.y) / 2f
                                val avgX = (pressed[0].position.x + pressed[1].position.x) / 2f
                                if (!twoFinger) {
                                    twoFinger = true
                                    lastTwoY = avgY
                                    scrollAccum = 0f
                                } else {
                                    scrollAccum += avgY - lastTwoY
                                    lastTwoY = avgY
                                    val step = 28f
                                    val (fx, fy) = toFb(Offset(avgX, avgY))
                                    while (abs(scrollAccum) >= step) {
                                        val up = scrollAccum > 0f
                                        client?.sendScroll(up, fx, fy)
                                        scrollAccum += if (up) -step else step
                                    }
                                }
                                pressed.forEach { it.consume() }
                            } else if (!twoFinger) {
                                val p = pressed[0]
                                val dist = hypot(p.position.x - downPos.x, p.position.y - downPos.y)
                                if (dist > 18f) moved = true
                                if (!moved && !longPressSent && System.currentTimeMillis() - downTime >= 450L) {
                                    longPressSent = true
                                    val (fx, fy) = toFb(downPos)
                                    client?.sendClick(RfbProtocol.BTN_RIGHT, fx, fy)
                                } else if (moved) {
                                    val (fx, fy) = toFb(p.position)
                                    client?.sendPointer(0, fx, fy)
                                }
                                p.consume()
                            }
                        }
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            val bmp = bitmap
            if (bmp != null) {
                Canvas(Modifier.fillMaxSize()) {
                    // Read frameTick so Compose redraws on every incoming RFB update.
                    frameTick
                    val dst = fitRect(size.width.roundToInt(), size.height.roundToInt(), bmp.width, bmp.height)
                    drawIntoCanvas { canvas ->
                        canvas.nativeCanvas.drawBitmap(bmp, null, dst, paint)
                    }
                }
            } else {
                Column(
                    Modifier.padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    BasicText(error ?: status, style = Tokyo.mono.copy(color = if (error != null) Tokyo.red else Tokyo.fg))
                    if (error == null) {
                        BasicText("Tap = left click · Long-press = right click · Two-finger drag = scroll", style = TextStyle(color = Tokyo.dim, fontSize = 12.sp))
                    }
                }
            }
        }

        // Extra-keys row for dwm control (Super/Mod, Ctrl, Alt, Esc, Tab, arrows, dmenu, st)
        Row(
            Modifier
                .fillMaxWidth()
                .background(Tokyo.panel)
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 6.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            KeyCap("Super", active = modSuper) { modSuper = !modSuper }
            KeyCap("Ctrl", active = modCtrl) { modCtrl = !modCtrl }
            KeyCap("Alt", active = modAlt) { modAlt = !modAlt }
            KeyCap("Esc") { sendKey(X11Keysym.ESC) }
            KeyCap("Tab") { sendKey(X11Keysym.TAB) }
            KeyCap("Enter") { sendKey(X11Keysym.RETURN) }
            KeyCap("←") { sendKey(X11Keysym.LEFT) }
            KeyCap("↓") { sendKey(X11Keysym.DOWN) }
            KeyCap("↑") { sendKey(X11Keysym.UP) }
            KeyCap("→") { sendKey(X11Keysym.RIGHT) }
            KeyCap("Menu", tint = Tokyo.blue) {
                client?.sendKeyPress('p'.code, listOf(X11Keysym.SUPER_L))
            }
            KeyCap("Term", tint = Tokyo.green) {
                client?.sendKeyPress(X11Keysym.RETURN, listOf(X11Keysym.SUPER_L, X11Keysym.SHIFT_L))
            }
        }
    }
}

@Composable
private fun SmallChip(label: String, color: Color, onClick: () -> Unit) {
    BasicText(
        label,
        style = TextStyle(color = Tokyo.bg, fontSize = 13.sp, fontWeight = FontWeight.Bold),
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(color)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 5.dp),
    )
}

@Composable
private fun KeyCap(label: String, active: Boolean = false, tint: Color? = null, onClick: () -> Unit) {
    val bg = when {
        active -> Tokyo.purple
        tint != null -> tint
        else -> Tokyo.line
    }
    val fg = if (active || tint != null) Tokyo.bg else Tokyo.fg
    BasicText(
        label,
        style = TextStyle(color = fg, fontSize = 13.sp, fontWeight = FontWeight.Bold),
        modifier = Modifier
            .clip(RoundedCornerShape(6.dp))
            .background(bg)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 8.dp),
    )
}
