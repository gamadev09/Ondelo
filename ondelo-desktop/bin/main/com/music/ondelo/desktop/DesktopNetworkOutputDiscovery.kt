package com.music.ondelo.desktop

import com.music.ondelo.data.Http
import com.music.ondelo.desktop.playback.airplay.AirPlayDevice
import com.music.ondelo.desktop.playback.airplay.AirPlayTxt
import com.music.ondelo.desktop.playback.cast.CastDevice
import com.music.ondelo.desktop.playback.dlna.DlnaDevice
import com.music.ondelo.desktop.playback.dlna.DlnaProtocol
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import okhttp3.Request
import java.io.File
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.URI
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import javax.jmdns.JmDNS
import javax.jmdns.ServiceInfo

data class NetworkOutputDevice(
    val id: String,
    val name: String,
    val protocol: String, // "DLNA", "AirPlay", "Cast"
    val host: String,
    val port: Int,
    val controlUrl: String? = null,
    val airPlayDevice: AirPlayDevice? = null,
    val dlnaDevice: DlnaDevice? = null,
    val castDevice: CastDevice? = null,
)

/**
 * Discovers DLNA MediaRenderers (SSDP M-SEARCH + UPnP XML via DlnaProtocol),
 * AirPlay 1/2 (_airplay._tcp + _raop._tcp), and Google Cast (_googlecast._tcp)
 * devices on the local network.
 *
 * On Linux with Avahi, queries `avahi-browse` first (fast, shares UDP 5353 cleanly
 * with `avahi-daemon`), falling back to JmDNS on macOS/Windows or when Avahi is absent.
 */
object DesktopNetworkOutputDiscovery {
    private val ssdpClient by lazy {
        Http.client.newBuilder()
            .connectTimeout(2000, TimeUnit.MILLISECONDS)
            .readTimeout(2000, TimeUnit.MILLISECONDS)
            .build()
    }

    suspend fun discoverDevices(): List<NetworkOutputDevice> = coroutineScope {
        val dlnaDeferred = async(Dispatchers.IO) { discoverDlna() }
        val mdnsDeferred = async(Dispatchers.IO) { discoverMdns() }
        (dlnaDeferred.await() + mdnsDeferred.await()).distinctBy { it.id }
    }

    private suspend fun discoverDlna(): List<NetworkOutputDevice> = coroutineScope {
        val locations = ConcurrentHashMap<String, String>() // location -> sourceHost
        val targets = listOf(
            "urn:schemas-upnp-org:device:MediaRenderer:1",
            "ssdp:all",
            "upnp:rootdevice",
        )
        val group = InetAddress.getByName("239.255.255.250")
        val ifaces = activeIpv4Interfaces()

        ifaces.map { iface ->
            async(Dispatchers.IO) {
                runCatching {
                    val localAddr = iface.inetAddresses.toList().filterIsInstance<Inet4Address>()
                        .firstOrNull { !it.isLinkLocalAddress }
                        ?: return@runCatching
                    DatagramSocket(InetSocketAddress(localAddr, 0)).use { socket ->
                        socket.soTimeout = 600
                        for (st in targets) {
                            val msg = DlnaProtocol.buildSsdpQuery(st, mxSeconds = 2).toByteArray(Charsets.UTF_8)
                            socket.send(DatagramPacket(msg, msg.size, group, 1900))
                        }
                        val buf = ByteArray(4096)
                        val deadline = System.currentTimeMillis() + 1800L
                        while (System.currentTimeMillis() < deadline) {
                            val pkt = DatagramPacket(buf, buf.size)
                            try {
                                socket.receive(pkt)
                                val resp = String(pkt.data, 0, pkt.length, Charsets.UTF_8)
                                val location = DlnaProtocol.extractSsdpLocation(resp) ?: continue
                                val srcHost = pkt.address?.hostAddress ?: continue
                                locations.putIfAbsent(location, srcHost)
                            } catch (_: Throwable) {
                                break
                            }
                        }
                    }
                }
            }
        }.awaitAll()

        val devices = mutableListOf<NetworkOutputDevice>()
        val seenUdn = mutableSetOf<String>()
        for ((location, srcHost) in locations) {
            val renderer = fetchDlnaDescription(location, srcHost) ?: continue
            val udn = renderer.udn ?: location
            if (!seenUdn.add(udn)) continue
            val uri = runCatching { URI(location) }.getOrNull() ?: continue
            val host = uri.host ?: srcHost
            val port = uri.port.takeIf { it > 0 } ?: 80
            val avUrl = DlnaProtocol.resolveTrustedControlUrl(renderer.avControl, uri, host) ?: continue
            val rcUrl = renderer.rcControl?.let { DlnaProtocol.resolveTrustedControlUrl(it, uri, host) }
            val dlnaDev = DlnaDevice(
                udn = udn,
                name = renderer.friendlyName,
                host = host,
                avControlUrl = avUrl,
                rcControlUrl = rcUrl,
                location = location,
            )
            devices.add(
                NetworkOutputDevice(
                    id = "dlna:$udn",
                    name = renderer.friendlyName,
                    protocol = "DLNA",
                    host = host,
                    port = port,
                    controlUrl = avUrl,
                    dlnaDevice = dlnaDev,
                ),
            )
        }
        devices
    }

    private fun fetchDlnaDescription(locationUrl: String, expectedHost: String): DlnaProtocol.RemoteRenderer? {
        return runCatching {
            val uri = URI(locationUrl)
            if (!uri.host.equals(expectedHost, ignoreCase = true)) return null
            val req = Request.Builder().url(locationUrl).build()
            ssdpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                val xml = resp.body.string()
                DlnaProtocol.parseRemoteDescription(xml)
            }
        }.getOrNull()
    }

    private data class AirPlayEntry(
        val host: String,
        var ap2Name: String? = null,
        var raopName: String? = null,
        var airplay2Port: Int = 0,
        var raopPort: Int = 0,
        var mac: String? = null,
        var model: String? = null,
        var airplay2Txt: Map<String, String> = emptyMap(),
        var raopTxt: Map<String, String> = emptyMap(),
    )

    private suspend fun discoverMdns(): List<NetworkOutputDevice> {
        val airPlayByHost = ConcurrentHashMap<String, AirPlayEntry>()
        val castById = ConcurrentHashMap<String, CastDevice>()

        val hasAvahi = File("/usr/bin/avahi-browse").exists() || File("/bin/avahi-browse").exists()
        val avahiOk = if (hasAvahi) {
            discoverViaAvahi(airPlayByHost, castById)
        } else {
            false
        }

        if (!avahiOk) {
            discoverViaJmDns(airPlayByHost, castById)
        }

        val out = mutableListOf<NetworkOutputDevice>()
        airPlayByHost.values.forEach { entry ->
            val name = entry.ap2Name ?: entry.raopName ?: entry.host
            val apDev = AirPlayDevice(
                id = "airplay:${entry.host}",
                name = name,
                host = entry.host,
                airplay2Port = entry.airplay2Port,
                raopPort = entry.raopPort,
                mac = entry.mac,
                model = entry.model,
                airplay2Txt = entry.airplay2Txt,
                raopTxt = entry.raopTxt,
            )
            out.add(
                NetworkOutputDevice(
                    id = apDev.id,
                    name = apDev.name,
                    protocol = "AirPlay",
                    host = apDev.host,
                    port = apDev.airplay2Port.takeIf { it > 0 } ?: apDev.raopPort,
                    airPlayDevice = apDev,
                ),
            )
        }
        castById.values.forEach { cast ->
            out.add(
                NetworkOutputDevice(
                    id = "cast:${cast.id}",
                    name = cast.name,
                    protocol = "Cast",
                    host = cast.host,
                    port = cast.port,
                    castDevice = cast,
                ),
            )
        }
        return out
    }

    private suspend fun discoverViaAvahi(
        airPlayByHost: ConcurrentHashMap<String, AirPlayEntry>,
        castById: ConcurrentHashMap<String, CastDevice>,
    ): Boolean = coroutineScope {
        val types = listOf("_airplay._tcp", "_raop._tcp", "_googlecast._tcp")
        val results = types.map { type ->
            async(Dispatchers.IO) {
                runCatching {
                    val proc = ProcessBuilder("avahi-browse", "-p", "-t", "-r", type)
                        .redirectErrorStream(true)
                        .start()
                    val output = proc.inputStream.bufferedReader().readText()
                    proc.waitFor(3, TimeUnit.SECONDS)
                    proc.destroyForcibly()
                    type to output
                }.getOrNull()
            }
        }.awaitAll()

        if (results.all { it == null }) return@coroutineScope false

        for ((type, output) in results.filterNotNull()) {
            output.lineSequence().forEach { line ->
                if (!line.startsWith("=")) return@forEach
                val cols = line.split(';')
                if (cols.size < 10) return@forEach
                val proto = cols[2]
                if (proto != "IPv4") return@forEach
                val rawServiceName = unescapeAvahi(cols[3])
                val host = cols[7].trim()
                if (host.isBlank() || host == "127.0.0.1" || host.startsWith("100.")) return@forEach
                val port = cols[8].trim().toIntOrNull() ?: return@forEach
                val txt = parseAvahiTxt(cols.subList(9, cols.size).joinToString(";"))

                when (type) {
                    "_airplay._tcp" -> {
                        val entry = airPlayByHost.computeIfAbsent(host) { AirPlayEntry(host) }
                        synchronized(entry) {
                            entry.ap2Name = rawServiceName
                            entry.airplay2Port = port
                            entry.airplay2Txt = txt
                            txt["deviceid"]?.let { entry.mac = it }
                            txt["model"]?.let { entry.model = it }
                        }
                    }
                    "_raop._tcp" -> {
                        val encTypes = AirPlayTxt.intList(txt["et"])
                        if (encTypes.isNotEmpty() && 0 !in encTypes && 1 !in encTypes) return@forEach
                        val atIdx = rawServiceName.indexOf('@')
                        val mac = if (atIdx > 0) formatMac(rawServiceName.substring(0, atIdx)) else null
                        val displayName = if (atIdx > 0) rawServiceName.substring(atIdx + 1) else rawServiceName
                        val entry = airPlayByHost.computeIfAbsent(host) { AirPlayEntry(host) }
                        synchronized(entry) {
                            entry.raopName = displayName
                            entry.raopPort = port
                            entry.raopTxt = txt
                            if (entry.mac == null && mac != null) entry.mac = mac
                            if (entry.model == null) entry.model = txt["am"]
                        }
                    }
                    "_googlecast._tcp" -> {
                        val id = txt["id"]?.takeIf { it.isNotBlank() } ?: "cast:$host:$port"
                        val friendly = txt["fn"]?.takeIf { it.isNotBlank() } ?: rawServiceName
                        castById[id] = CastDevice(
                            id = id,
                            name = friendly,
                            host = host,
                            port = port,
                            model = txt["md"],
                        )
                    }
                }
            }
        }
        true
    }

    private suspend fun discoverViaJmDns(
        airPlayByHost: ConcurrentHashMap<String, AirPlayEntry>,
        castById: ConcurrentHashMap<String, CastDevice>,
    ) = coroutineScope {
        val localAddrs = activeIpv4Interfaces()
            .flatMap { it.inetAddresses.toList().filterIsInstance<Inet4Address>() }
            // Link-local (169.254.x.x) adapters, such as Windows' Wi-Fi Direct ones, have no speakers on them.
            .filterNot { it.isLinkLocalAddress || it.isLoopbackAddress }
            .distinctBy { it.hostAddress }
        if (localAddrs.isEmpty()) return@coroutineScope

        localAddrs.map { addr ->
            async(Dispatchers.IO) {
                var dns: JmDNS? = null
                try {
                    // Named, so JmDNS skips a reverse DNS lookup that can take seconds per adapter on Windows.
                    val jmdns = JmDNS.create(addr, MDNS_HOST_NAME)
                    dns = jmdns
                    // The three kinds are asked for at once rather than one after another (2.2 s each).
                    val apAsync = async(Dispatchers.IO) { jmdns.list("_airplay._tcp.local.", 2200) }
                    val raopAsync = async(Dispatchers.IO) { jmdns.list("_raop._tcp.local.", 2200) }
                    val castAsync = async(Dispatchers.IO) { jmdns.list("_googlecast._tcp.local.", 2200) }
                    val apInfos = apAsync.await()
                    val raopInfos = raopAsync.await()
                    val castInfos = castAsync.await()

                    for (info in apInfos) {
                        val host = info.inet4Addresses.firstOrNull()?.hostAddress
                            ?: info.inetAddresses.firstOrNull()?.hostAddress ?: continue
                        val txt = parseTxtProperties(info)
                        val entry = airPlayByHost.computeIfAbsent(host) { AirPlayEntry(host) }
                        synchronized(entry) {
                            entry.ap2Name = info.name
                            entry.airplay2Port = info.port
                            entry.airplay2Txt = txt
                            txt["deviceid"]?.let { entry.mac = it }
                            txt["model"]?.let { entry.model = it }
                        }
                    }

                    for (info in raopInfos) {
                        val host = info.inet4Addresses.firstOrNull()?.hostAddress
                            ?: info.inetAddresses.firstOrNull()?.hostAddress ?: continue
                        val txt = parseTxtProperties(info)
                        val encTypes = AirPlayTxt.intList(txt["et"])
                        if (encTypes.isNotEmpty() && 0 !in encTypes && 1 !in encTypes) continue
                        val rawName = info.name
                        val atIdx = rawName.indexOf('@')
                        val mac = if (atIdx > 0) formatMac(rawName.substring(0, atIdx)) else null
                        val displayName = if (atIdx > 0) rawName.substring(atIdx + 1) else rawName
                        val entry = airPlayByHost.computeIfAbsent(host) { AirPlayEntry(host) }
                        synchronized(entry) {
                            entry.raopName = displayName
                            entry.raopPort = info.port
                            entry.raopTxt = txt
                            if (entry.mac == null && mac != null) entry.mac = mac
                            if (entry.model == null) entry.model = txt["am"]
                        }
                    }

                    for (info in castInfos) {
                        val host = info.inet4Addresses.firstOrNull()?.hostAddress
                            ?: info.inetAddresses.firstOrNull()?.hostAddress ?: continue
                        val txt = parseTxtProperties(info)
                        val id = txt["id"]?.takeIf { it.isNotBlank() } ?: "cast:$host:${info.port}"
                        val friendly = txt["fn"]?.takeIf { it.isNotBlank() } ?: info.name
                        castById[id] = CastDevice(
                            id = id,
                            name = friendly,
                            host = host,
                            port = info.port.takeIf { it > 0 } ?: 8009,
                            model = txt["md"],
                        )
                    }
                } catch (_: Throwable) {
                } finally {
                    runCatching { dns?.close() }
                }
            }
        }.awaitAll()
    }

    private fun parseAvahiTxt(raw: String): Map<String, String> {
        val map = LinkedHashMap<String, String>()
        val regex = Regex("\"([^\"]*)\"")
        for (match in regex.findAll(raw)) {
            val token = unescapeAvahi(match.groupValues[1])
            val eq = token.indexOf('=')
            if (eq > 0) {
                map[token.substring(0, eq)] = token.substring(eq + 1)
            }
        }
        return map
    }

    private fun unescapeAvahi(s: String): String {
        return Regex("\\\\(\\d{3})").replace(s) { m ->
            val code = m.groupValues[1].toIntOrNull()
            if (code != null && code in 0..255) code.toChar().toString() else m.value
        }
    }

    private fun parseTxtProperties(info: ServiceInfo): Map<String, String> {
        val map = LinkedHashMap<String, String>()
        val names = info.propertyNames
        while (names.hasMoreElements()) {
            val key = names.nextElement()
            val value = info.getPropertyString(key)
            if (key != null && value != null) {
                map[key] = value
            }
        }
        return map
    }

    private fun formatMac(raw: String): String? {
        val clean = raw.replace(":", "").uppercase()
        if (clean.length != 12 || clean.any { it !in '0'..'9' && it !in 'A'..'F' }) return null
        return clean.chunked(2).joinToString(":")
    }

    private fun activeIpv4Interfaces(): List<NetworkInterface> {
        val result = mutableListOf<NetworkInterface>()
        runCatching {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching
            while (ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (!iface.isUp || iface.isLoopback || iface.isPointToPoint || !iface.supportsMulticast()) continue
                val hasIpv4 = iface.inetAddresses.toList().any { it is Inet4Address && !it.isLoopbackAddress }
                if (hasIpv4) result.add(iface)
            }
        }
        return result
    }
}
