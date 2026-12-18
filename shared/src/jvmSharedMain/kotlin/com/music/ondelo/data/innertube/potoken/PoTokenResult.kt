package com.music.ondelo.data.innertube.potoken

/** The two tokens a playback request needs: one for the player call, one for the stream URLs. */
class PoTokenResult(
    val playerRequestPoToken: String,
    val streamingDataPoToken: String,
)
