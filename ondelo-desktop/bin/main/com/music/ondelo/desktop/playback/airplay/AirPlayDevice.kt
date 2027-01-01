package com.music.ondelo.desktop.playback.airplay

data class AirPlayDevice(
    val id: String,
    val name: String,
    val host: String,
    val airplay2Port: Int,
    val raopPort: Int,
    val mac: String? = null,
    val model: String? = null,
    val airplay2Txt: Map<String, String> = emptyMap(),
    val raopTxt: Map<String, String> = emptyMap(),
) {
    val supportsAirPlay2: Boolean get() = airplay2Port > 0
    val supportsRaop: Boolean get() = raopPort > 0 || airplay2Port > 0

    val requiresPassword: Boolean
        get() {
            if (airplay2Txt["pw"] == "true" || raopTxt["pw"] == "true") return true
            val flags = AirPlayTxt.flags(airplay2Txt["flags"] ?: airplay2Txt["sf"] ?: raopTxt["sf"])
            return (flags and AirPlayTxt.STATUS_PASSWORD_REQUIRED) != 0L
        }
}
