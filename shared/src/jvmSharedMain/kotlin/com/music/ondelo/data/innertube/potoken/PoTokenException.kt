package com.music.ondelo.data.innertube.potoken

/** Token generation failed inside the JavaScript. */
class PoTokenException(message: String) : Exception(message)

/** The system WebView could not even parse the script, so it is unusable. */
class BadWebViewException(message: String) : Exception(message)

/** A syntax error means a broken WebView; anything else is an ordinary failure. */
fun buildExceptionForJsError(error: String): Exception =
    if ("SyntaxError" in error) BadWebViewException(error) else PoTokenException(error)
