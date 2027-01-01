package com.music.ondelo.desktop

import com.sun.jna.Callback
import com.sun.jna.Function
import com.sun.jna.NativeLibrary
import com.sun.jna.Pointer
import java.util.concurrent.ConcurrentHashMap

/**
 * Configures the macOS AppKit NSWindow with a unified transparent toolbar
 * (`NSWindowToolbarStyleUnified`) so the red/yellow/green traffic-light buttons
 * sit comfortably inset and vertically aligned with the floating sidebar header
 * and main toolbar—even on standard OpenJDK/Temurin without JetBrains Runtime.
 */
object MacWindowChrome {
    private const val TOOLBAR_ID = "OndeloUnifiedToolbar"
    private const val NS_WINDOW_TITLE_HIDDEN = 1L
    private const val NS_WINDOW_TOOLBAR_STYLE_UNIFIED = 3L
    private const val NS_EVENT_TYPE_LEFT_MOUSE_DOWN = 1L

    /** Retained on the AppKit main thread between mouseDown and drag past touch slop. */
    private var savedMouseDown: Pointer? = null

    fun install(windowTitle: String = "Ondelo") = onMainThread {
        val app = send(type("NSApplication"), "sharedApplication") ?: return@onMainThread
        val win = findWindow(app, windowTitle) ?: return@onMainThread

        if (send(win, "toolbar") == null) {
            val tbAlloc = send(type("NSToolbar"), "alloc") ?: return@onMainThread
            val toolbar = send(tbAlloc, "initWithIdentifier:", text(TOOLBAR_ID)) ?: return@onMainThread
            val sepSel = selector("setShowsBaselineSeparator:")
            if (sepSel != null && sendLong(toolbar, "respondsToSelector:", sepSel) != 0L) {
                sendVoid(toolbar, "setShowsBaselineSeparator:", 0.toByte())
            }
            sendVoid(win, "setToolbar:", toolbar)
            sendVoid(toolbar, "release")
        }

        val setStyleSel = selector("setToolbarStyle:")
        if (setStyleSel != null && sendLong(win, "respondsToSelector:", setStyleSel) != 0L) {
            sendVoid(win, "setToolbarStyle:", NS_WINDOW_TOOLBAR_STYLE_UNIFIED)
        }
        sendVoid(win, "setTitleVisibility:", NS_WINDOW_TITLE_HIDDEN)
        sendVoid(win, "setTitlebarAppearsTransparent:", 1.toByte())
        sendVoid(win, "setMovable:", 1.toByte())
        sendVoid(win, "setMovableByWindowBackground:", 0.toByte())
    }

    /** Captures and retains the real NSLeftMouseDown event for later handoff to performWindowDragWithEvent:. */
    fun captureMouseDown() = onMainThread {
        releaseSavedMouseDown()
        val app = send(type("NSApplication"), "sharedApplication") ?: return@onMainThread
        val event = send(app, "currentEvent") ?: return@onMainThread
        if (sendLong(event, "type") == NS_EVENT_TYPE_LEFT_MOUSE_DOWN) {
            savedMouseDown = send(event, "retain")
        }
    }

    /** Releases any captured mouseDown event when a press ends or is consumed by a child control. */
    fun clearMouseDown() = onMainThread {
        releaseSavedMouseDown()
    }

    /** Hands window dragging directly to AppKit / WindowServer using a genuine NSLeftMouseDown event. */
    fun performDrag(windowTitle: String = "Ondelo") = onMainThread {
        val pressed = sendLong(type("NSEvent"), "pressedMouseButtons")
        if ((pressed and 1L) == 0L) {
            releaseSavedMouseDown()
            return@onMainThread
        }
        val app = send(type("NSApplication"), "sharedApplication") ?: run {
            releaseSavedMouseDown()
            return@onMainThread
        }
        val dragEvent = savedMouseDown ?: send(app, "currentEvent")?.takeIf {
            sendLong(it, "type") == NS_EVENT_TYPE_LEFT_MOUSE_DOWN
        }
        if (dragEvent == null) return@onMainThread

        val win = send(dragEvent, "window") ?: findWindow(app, windowTitle)
        if (win != null) {
            sendVoid(win, "performWindowDragWithEvent:", dragEvent)
        }
        releaseSavedMouseDown()
    }

    /** Matches native macOS titlebar double-click zoom behavior. */
    fun zoomIfDoubleClick(windowTitle: String = "Ondelo") = onMainThread {
        releaseSavedMouseDown()
        val app = send(type("NSApplication"), "sharedApplication") ?: return@onMainThread
        val event = send(app, "currentEvent") ?: return@onMainThread
        if (sendLong(event, "clickCount") != 2L) return@onMainThread
        val win = send(event, "window") ?: findWindow(app, windowTitle) ?: return@onMainThread
        sendVoid(win, "performZoom:", null)
    }

    private fun releaseSavedMouseDown() {
        savedMouseDown?.let { sendVoid(it, "release") }
        savedMouseDown = null
    }

    private fun findWindow(app: Pointer, windowTitle: String): Pointer? {
        val windows = send(app, "windows") ?: return null
        val count = sendLong(windows, "count")
        for (i in 0L until count) {
            val win = send(windows, "objectAtIndex:", i) ?: continue
            val nsTitle = send(win, "title") ?: continue
            val utf8Ptr = send(nsTitle, "UTF8String") ?: continue
            if (utf8Ptr.getString(0, "UTF-8") == windowTitle) return win
        }
        return null
    }

    private val objc by lazy { NativeLibrary.getInstance("objc") }
    private val system by lazy { NativeLibrary.getInstance("System") }
    private val message: Function by lazy { objc.getFunction("objc_msgSend") }

    private fun type(name: String): Pointer? = objc.getFunction("objc_getClass").invokePointer(arrayOf(name))
    private fun selector(name: String): Pointer? = objc.getFunction("sel_registerName").invokePointer(arrayOf(name))
    private fun send(to: Pointer?, what: String, vararg with: Any?): Pointer? {
        if (to == null) return null
        val sel = selector(what) ?: return null
        return message.invokePointer(arrayOf(to, sel, *with))
    }

    private fun sendLong(to: Pointer?, what: String, vararg with: Any?): Long {
        if (to == null) return 0L
        val sel = selector(what) ?: return 0L
        return message.invokeLong(arrayOf(to, sel, *with))
    }

    private fun sendVoid(to: Pointer?, what: String, vararg with: Any?) {
        if (to == null) return
        val sel = selector(what) ?: return
        message.invokeVoid(arrayOf(to, sel, *with))
    }

    private fun text(value: String): Pointer? = send(type("NSString"), "stringWithUTF8String:", value)

    private fun interface Work : Callback {
        fun invoke(context: Pointer?)
    }

    private val waiting = ConcurrentHashMap.newKeySet<Work>()

    private fun onMainThread(action: () -> Unit) {
        runCatching {
            lateinit var next: Work
            next = Work {
                runCatching(action)
                waiting -= next
            }
            waiting += next
            system.getFunction("dispatch_async_f").invokeVoid(arrayOf(system.getGlobalVariableAddress("_dispatch_main_q"), null, next))
        }
    }
}
