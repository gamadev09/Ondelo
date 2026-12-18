package com.music.ondelo.data.webdav

/**
 * The saved WebDAV server and its Authorization header, kept in memory so the
 * HTTP client can add the header without reading preferences. Settings call
 * [update] at start-up and whenever the server changes.
 */
object WebDavAuth {
    @Volatile var host: String? = null
    @Volatile var authHeader: String? = null

    fun update(host: String?, header: String?) {
        this.host = host
        this.authHeader = header
    }

    /** True only for requests to the saved host, and only when a header is set. */
    fun shouldAuthorize(requestHost: String): Boolean {
        val savedHost = host
        val header = authHeader
        if (savedHost == null || header.isNullOrBlank()) return false
        return savedHost.equals(requestHost, ignoreCase = true)
    }
}
