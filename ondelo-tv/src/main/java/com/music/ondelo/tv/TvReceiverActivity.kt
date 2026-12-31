package com.music.ondelo.tv

import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue

/**
 * Single entry point for Ondelo TV on Android TV / Google TV.
 */
class TvReceiverActivity : ComponentActivity() {
    private lateinit var controller: ReceiverController

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        controller = ReceiverController(applicationContext)

        setContent {
            val state by controller.state.collectAsState()
            var showSettings by remember { mutableStateOf(false) }

            LaunchedEffect(state.song?.videoId) {
                if (state.song != null) showSettings = false
            }

            BackHandler(enabled = state.song != null) {
                controller.stopByUser()
            }

            BackHandler(enabled = state.song == null && showSettings) {
                showSettings = false
            }

            when {
                state.song != null -> NowPlayingScreen(state = state, controller = controller)
                showSettings -> SettingsScreen(
                    state = state,
                    onUpdateName = controller::updateTvName,
                    onCycleFontScale = controller::cycleFontScale,
                    onCycleLook = controller::cycleLook,
                    onToggleDynamicBlur = controller::toggleDynamicBlur,
                    onBack = { showSettings = false },
                )
                else -> WaitingScreen(
                    state = state,
                    onOpenSettings = { showSettings = true },
                )
            }
        }
    }

    override fun onStart() {
        super.onStart()
        controller.start()
    }

    override fun onStop() {
        super.onStop()
        controller.pause()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (controller.state.value.song != null) {
            when (keyCode) {
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> {
                    controller.sendRemote("toggle")
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_PLAY -> {
                    controller.sendRemote("play")
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_PAUSE -> {
                    controller.sendRemote("pause")
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_STOP -> {
                    controller.stopByUser()
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_NEXT -> {
                    controller.sendRemote("next")
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_PREVIOUS -> {
                    controller.sendRemote("previous")
                    return true
                }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onDestroy() {
        super.onDestroy()
        controller.shutdown()
    }
}
