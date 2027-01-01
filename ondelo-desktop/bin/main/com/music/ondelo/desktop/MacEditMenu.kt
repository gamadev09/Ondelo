package com.music.ondelo.desktop

import com.sun.jna.Callback
import com.sun.jna.Function
import com.sun.jna.NativeLibrary
import com.sun.jna.Pointer
import java.util.concurrent.ConcurrentHashMap

/**
 * The Edit menu a Mac app has and a Java one lacks. Cut, copy and paste in a web page are that menu's shortcuts, so
 * without it ⌘V does nothing there.
 */
object MacEditMenu {
    private const val TITLE = "Edit"

    /** Puts the menu in the menu bar. To be called again now and then: Java sets up a new bar when its window is returned to. */
    fun show() = onMainThread {
        val bar = menuBar() ?: return@onMainThread
        if (find(bar) != null) return@onMainThread
        val menu = send(send(type("NSMenu"), "alloc"), "initWithTitle:", text(TITLE))
        for ((title, action, key) in listOf(
            Triple("Undo", "undo:", "z"), Triple("Redo", "redo:", "Z"), Triple("Cut", "cut:", "x"), Triple("Copy", "copy:", "c"),
            Triple("Paste", "paste:", "v"), Triple("Select All", "selectAll:", "a"),
        )) {
            send(menu, "addItemWithTitle:action:keyEquivalent:", text(title), selector(action), text(key))
        }
        val item = send(send(type("NSMenuItem"), "alloc"), "initWithTitle:action:keyEquivalent:", text(TITLE), null, text(""))
        send(item, "setSubmenu:", menu)
        send(bar, "addItem:", item)
        // The bar holds them from here.
        send(menu, "release")
        send(item, "release")
    }

    fun hide() = onMainThread {
        val bar = menuBar() ?: return@onMainThread
        find(bar)?.let { send(bar, "removeItem:", it) }
    }

    private fun menuBar(): Pointer? = send(send(type("NSApplication"), "sharedApplication"), "mainMenu")

    private fun find(bar: Pointer): Pointer? = send(bar, "itemWithTitle:", text(TITLE))

    private val objc by lazy { NativeLibrary.getInstance("objc") }
    private val system by lazy { NativeLibrary.getInstance("System") }
    private val message: Function by lazy { objc.getFunction("objc_msgSend") }

    private fun type(name: String): Pointer? = objc.getFunction("objc_getClass").invokePointer(arrayOf(name))
    private fun selector(name: String): Pointer? = objc.getFunction("sel_registerName").invokePointer(arrayOf(name))
    private fun send(to: Pointer?, what: String, vararg with: Any?): Pointer? = message.invokePointer(arrayOf(to, selector(what), *with))
    private fun text(value: String): Pointer? = send(type("NSString"), "stringWithUTF8String:", value)

    private fun interface Work : Callback {
        fun invoke(context: Pointer?)
    }

    /** Kept until they've run, as the system calls them after [onMainThread] returns. */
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
