package com.music.ondelo.desktop

import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface

/**
 * The host name JmDNS announces for us. Giving one spares a reverse DNS lookup of the
 * adapter's address, which can take seconds on Windows; JmDNS renames it on a clash.
 */
internal const val MDNS_HOST_NAME = "sonora-desktop"

/**
 * This computer's address as a device on the network sees it, for the URLs and
 * announcements a speaker or TV has to reach back to.
 *
 * Taking the first address found goes wrong as soon as there is more than one:
 * Windows keeps Wi-Fi Direct, Hyper-V, WSL and VPN adapters up beside the real
 * one, often with link-local (169.254.x.x) addresses nothing else can reach.
 */
internal object LocalAddress {
    /**
     * The address the system would send from to reach [peerHost]. Connecting a UDP
     * socket sends nothing; it only asks the routing table which adapter to use.
     */
    fun forPeer(peerHost: String?): Inet4Address? {
        if (!peerHost.isNullOrBlank()) {
            routedTo(peerHost)?.let { return it }
            sameSubnetAs(peerHost)?.let { return it }
        }
        return firstUsable()
    }

    private fun routedTo(peerHost: String): Inet4Address? = runCatching {
        DatagramSocket().use { socket ->
            socket.connect(InetSocketAddress(InetAddress.getByName(peerHost), 9))
            (socket.localAddress as? Inet4Address)?.takeIf { usable(it) }
        }
    }.getOrNull()

    private fun sameSubnetAs(peerHost: String): Inet4Address? {
        val peer = runCatching { InetAddress.getByName(peerHost) as? Inet4Address }.getOrNull() ?: return null
        val peerBits = peer.toInt()
        return interfaceAddresses().firstOrNull { (address, prefix) ->
            val mask = if (prefix <= 0) 0 else -1 shl (32 - prefix)
            (address.toInt() and mask) == (peerBits and mask)
        }?.first
    }

    /** A private LAN address in preference to anything else, link-local last. */
    private fun firstUsable(): Inet4Address? {
        val all = interfaceAddresses().map { it.first }
        return all.firstOrNull { it.isSiteLocalAddress } ?: all.firstOrNull()
    }

    private fun interfaceAddresses(): List<Pair<Inet4Address, Int>> = runCatching {
        NetworkInterface.networkInterfaces().toList()
            .filter { it.isUp && !it.isLoopback && !it.isPointToPoint }
            .flatMap { iface ->
                iface.interfaceAddresses.mapNotNull { ia ->
                    (ia.address as? Inet4Address)?.takeIf { usable(it) }?.let { it to ia.networkPrefixLength.toInt() }
                }
            }
    }.getOrDefault(emptyList())

    private fun usable(address: Inet4Address) =
        !address.isLoopbackAddress && !address.isLinkLocalAddress && !address.isAnyLocalAddress

    private fun Inet4Address.toInt(): Int =
        address.fold(0) { acc, byte -> (acc shl 8) or (byte.toInt() and 0xFF) }
}
