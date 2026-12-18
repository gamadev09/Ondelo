package com.music.ondelo.desktop

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.window.WindowDraggableArea
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.FrameWindowScope
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import com.jetbrains.JBR
import com.jetbrains.WindowDecorations
import com.music.ondelo.desktop.ui.Chrome
import com.music.ondelo.desktop.ui.LocalChrome
import com.music.ondelo.desktop.ui.SonoraApp
import com.music.ondelo.desktop.ui.SonoraTheme
import com.music.ondelo.desktop.ui.ToolbarHeight
import com.music.ondelo.ui.AppUi
import java.awt.BasicStroke
import java.awt.Dimension
import java.awt.LinearGradientPaint
import java.awt.RenderingHints
import java.awt.Taskbar
import java.awt.event.ComponentAdapter
import java.awt.event.ComponentEvent
import java.awt.geom.RoundRectangle2D
import java.awt.image.BufferedImage
import javax.imageio.ImageIO
import java.awt.Color as AwtColor

private val osName = System.getProperty("os.name").orEmpty().lowercase()
private val isWindows = "win" in osName && "darwin" !in osName
private val isMacOs = "mac" in osName

/**
 * Whether the page can run up under a Windows title bar. Only the JetBrains Runtime can do that;
 * on any other Java the window keeps the ordinary title bar, which still snaps and maximizes like any other.
 */
private val windowsTitleBar = isWindows && runCatching { JBR.isWindowDecorationsSupported() }.getOrDefault(false)

/** Minimize, maximize and close at the Windows 11 width, until the system has measured its own. */
private val WindowsCaptionWidth = (46 * 3).dp

fun main() {
    // TEMP DEBUG: print the animated artwork lookups; remove after the tests.
    com.music.ondelo.data.DebugLog.sink = com.music.ondelo.data.DebugLog.Sink { level, tag, message, _ ->
        if (tag == "AppleMusicCanvas") System.err.println("[artwork] $level $message")
    }
    AppUi.install(DesktopAppUiHost)
    // Before anything asks YouTube Music for something.
    DesktopAuthManager.restoreSavedSession()
    if (isMacOs) prepareMacOs()
    application {
        val state = rememberWindowState(size = DpSize(1280.dp, 800.dp))
        // On Windows the title bar is swapped for the toolbar before the window first shows, so it never flickers.
        var shown by remember { mutableStateOf(!windowsTitleBar) }
        Window(
            onCloseRequest = ::exitApplication,
            state = state,
            visible = shown,
            title = "Ondelo",
            // Windows shows the icon as it is, so its own copy has no dark square around the rounded tile.
            icon = painterResource(if (isWindows) "icon-windows.png" else "icon.png"),
        ) {
            var titleBar by remember { mutableStateOf<WindowDecorations.CustomTitleBar?>(null) }
            LaunchedEffect(window) {
                window.minimumSize = Dimension(940, 640)
                if (isMacOs) runUnderTitleBar()
                if (windowsTitleBar) {
                    titleBar = runUnderWindowsTitleBar()
                    shown = true
                }
            }
            val app = rememberAppState()
            LaunchedEffect(window, shown) {
                if (isWindows && shown) WindowsMediaControls.attach(window.windowHandle, app.player)
            }
            val chrome = rememberChrome(titleBar)
            CompositionLocalProvider(LocalChrome provides chrome) {
                Box(if (titleBar != null) Modifier.titleBarHitTest(titleBar!!) else Modifier) {
                    SonoraTheme { SonoraApp(app) }
                }
            }
        }
    }
}

@Composable
private fun rememberAppState(): AppState {
    val scope = rememberCoroutineScope()
    val app = remember { AppState(scope, DesktopAudioPlayer()).apply { start() } }
    DisposableEffect(app) { onDispose { app.player.release() } }
    return app
}

@Composable
private fun FrameWindowScope.rememberChrome(titleBar: WindowDecorations.CustomTitleBar?): Chrome {
    // The system's buttons are only measured once the window is on screen, and again when it changes size.
    var captionInset by remember { mutableStateOf(if (titleBar != null) WindowsCaptionWidth else 0.dp) }
    if (titleBar != null) {
        DisposableEffect(window, titleBar) {
            fun measure() {
                val inset = titleBar.rightInset
                captionInset = if (inset > 0f) inset.dp else WindowsCaptionWidth
            }
            measure()
            val listener = object : ComponentAdapter() {
                override fun componentResized(e: ComponentEvent?) = measure()
                override fun componentShown(e: ComponentEvent?) = measure()
            }
            window.addComponentListener(listener)
            onDispose { window.removeComponentListener(listener) }
        }
    }
    return remember(captionInset) {
        Chrome(macOs = isMacOs, captionInset = captionInset) { modifier, content ->
            // On Windows the system moves the window itself, which is what lets it snap and maximize;
            // Linux keeps its own title bar, and dragging the page as well would only surprise.
            if (isMacOs) WindowDraggableArea(modifier) { Box(modifier, content = content) } else Box(modifier, content = content)
        }
    }
}

/**
 * The page runs up under the title bar, which the toolbar stands in for, while the window keeps its frame:
 * Windows 11 still rounds its corners, draws its shadow and lets it snap, and draws the window's buttons itself.
 */
private fun FrameWindowScope.runUnderWindowsTitleBar(): WindowDecorations.CustomTitleBar? {
    window.background = AwtColor(0x0B, 0x0B, 0x0D)
    val decorations = JBR.getWindowDecorations() ?: return null
    val bar = decorations.createCustomTitleBar()
    bar.height = ToolbarHeight.value
    bar.putProperty("controls.visible", true)
    // Light buttons over the app's dark page.
    bar.putProperty("controls.dark", true)
    decorations.setCustomTitleBar(window, bar)
    return bar
}

/**
 * Tells the system which parts of the title bar are the app's own controls.
 * A press that a button, field or switch takes stays with the app; anywhere else in the
 * title bar is the system's, to drag the window by, double-click to maximize and so on.
 */
private fun Modifier.titleBarHitTest(bar: WindowDecorations.CustomTitleBar): Modifier = pointerInput(bar) {
    awaitPointerEventScope {
        var inControl = false
        while (true) {
            val event = awaitPointerEvent(PointerEventPass.Main)
            event.changes.forEach {
                if (!it.isConsumed && !inControl) {
                    bar.forceHitTest(false)
                } else {
                    if (event.type == PointerEventType.Press) inControl = true
                    if (event.type == PointerEventType.Release) inControl = false
                    bar.forceHitTest(true)
                }
            }
        }
    }
}

private fun prepareMacOs() {
    System.setProperty("apple.awt.application.appearance", "NSAppearanceNameDarkAqua")
    System.setProperty("apple.awt.application.name", "Ondelo")
    // A packaged app has its own icon. This is for `./gradlew run`.
    if (!System.getProperty("compose.application.resources.dir").isNullOrBlank()) return
    runCatching {
        val icon = Thread.currentThread().contextClassLoader.getResourceAsStream("icon.png") ?: return
        if (Taskbar.isTaskbarSupported() && Taskbar.getTaskbar().isSupported(Taskbar.Feature.ICON_IMAGE)) {
            Taskbar.getTaskbar().iconImage = toMacOsSquircleIcon(ImageIO.read(icon))
        }
    }
}

/** The page runs up under the window's buttons, which are centred on the app's own toolbar. */
private fun FrameWindowScope.runUnderTitleBar() {
    window.rootPane.putClientProperty("apple.awt.fullWindowContent", true)
    window.rootPane.putClientProperty("apple.awt.transparentTitleBar", true)
    window.rootPane.putClientProperty("apple.awt.windowTitleVisible", false)
    window.background = AwtColor(0x0B, 0x0B, 0x0D)
    // Null on any Java but the JetBrains Runtime.
    val decorations = JBR.getWindowDecorations() ?: return
    val bar = decorations.createCustomTitleBar()
    bar.height = 64f
    bar.putProperty("controls.visible", true)
    decorations.setCustomTitleBar(window, bar)
}

/**
 * Masks a square app icon into the standard macOS Big Sur+ squircle shape
 * (~10% transparent outer margin + ~22.5% corner radius) so it matches native
 * macOS Dock icons instead of rendering as a full-bleed sharp square.
 */
private fun toMacOsSquircleIcon(src: BufferedImage): BufferedImage {
    val size = 512
    val pad = (size * 0.082f).toInt()
    val inner = size - pad * 2
    val arc = inner * 0.45f
    val out = BufferedImage(size, size, BufferedImage.TYPE_INT_ARGB)
    val g = out.createGraphics()
    g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
    g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC)
    val shape = RoundRectangle2D.Float(
        pad.toFloat(),
        pad.toFloat(),
        inner.toFloat(),
        inner.toFloat(),
        arc,
        arc,
    )
    g.clip = shape
    g.drawImage(src, pad, pad, inner, inner, null)
    // Subtle macOS Liquid Glass rim highlight (matches native dark/glass Dock icons)
    g.clip = null
    val rimPaint = LinearGradientPaint(
        pad.toFloat(),
        pad.toFloat(),
        (pad + inner).toFloat(),
        (pad + inner).toFloat(),
        floatArrayOf(0f, 0.45f, 1f),
        arrayOf(
            AwtColor(255, 255, 255, 115),
            AwtColor(255, 255, 255, 28),
            AwtColor(255, 255, 255, 70),
        ),
    )
    g.paint = rimPaint
    g.stroke = BasicStroke(6f)
    g.draw(
        RoundRectangle2D.Float(
            pad + 3f,
            pad + 3f,
            inner - 6f,
            inner - 6f,
            arc - 3f,
            arc - 3f,
        ),
    )
    g.dispose()
    return out
}
