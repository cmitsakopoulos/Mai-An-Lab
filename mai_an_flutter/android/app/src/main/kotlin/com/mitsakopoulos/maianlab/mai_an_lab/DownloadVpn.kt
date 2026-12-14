package com.mitsakopoulos.maianlab.mai_an_lab

import android.content.Context
import android.net.*
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.net.*
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/** One authenticated loopback connection per Dart HTTP connection. The
 * provider hostname is resolved on the selected Android Network and only
 * its SocketFactory ever connects to the internet. TLS stays inside Dart. */
internal object DownloadVpn {
    private val io = Executors.newCachedThreadPool()
    private val main = Handler(Looper.getMainLooper())
    private val leases = ConcurrentHashMap<String, Lease>()

    fun attach(messenger: BinaryMessenger, context: Context) {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        MethodChannel(messenger, "mai_an/download_vpn").setMethodCallHandler { call, reply ->
            val id = call.argument<String>("id") ?: ""
            when (call.method) {
                "start" -> try {
                    val lease = Lease(cm, id)
                    leases[id] = lease
                    try {
                        lease.check()
                        cm.registerDefaultNetworkCallback(lease)
                        lease.check()
                        reply.success(null)
                    } catch (e: Exception) {
                        lease.close()
                        throw e
                    }
                } catch (_: Exception) {
                    reply.error("vpn", "Turn on a full VPN with protected DNS before downloading.", null)
                }
                "stop" -> {
                    leases[id]?.close()
                    reply.success(null)
                }
                "connect" -> {
                    val host = call.argument<String>("host") ?: ""
                    val port = call.argument<Int>("port") ?: 0
                    io.execute {
                        try {
                            val lease = leases[id] ?: error("VPN stopped")
                            val address = lease.connect(host, port)
                            main.post { reply.success(address) }
                        } catch (_: Exception) {
                            main.post { reply.error("vpn", "Could not connect through the VPN.", null) }
                        }
                    }
                }
                else -> reply.notImplemented()
            }
        }
    }

    private class Lease(val cm: ConnectivityManager, val id: String) : ConnectivityManager.NetworkCallback() {
        val network = cm.activeNetwork ?: error("No network")
        private val sockets = ConcurrentHashMap.newKeySet<java.io.Closeable>()
        @Volatile private var closed = false

        private fun <T: java.io.Closeable> own(s: T): T {
            sockets.add(s)
            if (closed) { s.close(); error("VPN stopped") }
            return s
        }

        fun close() {
            closed = true
            leases.remove(id, this)
            runCatching { cm.unregisterNetworkCallback(this) }
            sockets.forEach { runCatching { it.close() } }
            sockets.clear()
        }

        fun check() {
            require(!closed && cm.activeNetwork == network)
            val caps = cm.getNetworkCapabilities(network) ?: error("No network")
            require(caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET))
            val routes = cm.getLinkProperties(network) ?: error("No routes")
            require(covered(routes))
        }

        private fun recheck() { runCatching { check() }.onFailure { close() } }
        override fun onLost(n: Network) { if (n == network) close() }
        override fun onAvailable(n: Network) { if (n != network) close() else recheck() }
        override fun onCapabilitiesChanged(n: Network, c: NetworkCapabilities) = recheck()
        override fun onLinkPropertiesChanged(n: Network, p: LinkProperties) = recheck()

        fun connect(host: String, port: Int): Map<String,Any> {
            check()
            val address = network.getAllByName(host).filterIsInstance<Inet4Address>().first()
            check()
            val external = own(network.socketFactory.createSocket())
            try {
                external.connect(InetSocketAddress(address, port), 15000)
                check()
                val listener = own(ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")))
                val token = UUID.randomUUID().toString()
                io.execute {
                    var local: Socket? = null
                    try {
                        listener.soTimeout = 10000
                        val phone = own(listener.accept())
                        local = phone
                        listener.close()
                        phone.soTimeout = 5000
                        val input = phone.getInputStream()
                        for (byte in token.toByteArray()) require(input.read() == byte.toInt())
                        phone.soTimeout = 0
                        check()
                        io.execute {
                            try { external.getInputStream().copyTo(phone.getOutputStream()) }
                            catch (_: Exception) {} finally { phone.close() }
                        }
                        input.copyTo(external.getOutputStream())
                    } catch (_: Exception) {
                        // Closing both ends reports the interruption to the HTTP client.
                    } finally {
                        listOfNotNull(listener, local, external).forEach {
                            runCatching { it.close() }
                            sockets.remove(it)
                        }
                    }
                }
                return mapOf("port" to listener.localPort, "token" to token)
            } catch (e: Exception) {
                external.close()
                sockets.remove(external)
                throw e
            }
        }
    }

    // Same longest-prefix boundaries and private exceptions as RouteCoverage.cs.
    private fun covered(link: LinkProperties): Boolean {
        val routes = link.routes
        fun safe(ip: InetAddress): Boolean {
            val matches = routes.filter { it.matches(ip) }
            val prefix = matches.maxOfOrNull { it.destination.prefixLength } ?: return false
            return matches.filter { it.destination.prefixLength == prefix }.all {
                Build.VERSION.SDK_INT < 33 || it.type == RouteInfo.RTN_UNICAST || it.type == RouteInfo.RTN_UNREACHABLE
            }
        }
        if (link.dnsServers.isEmpty() || !link.dnsServers.all(::safe)) return false
        val privateRanges = listOf(0L to 8, 0x0a000000L to 8, 0x64400000L to 10,
            0x7f000000L to 8, 0xa9fe0000L to 16, 0xac100000L to 12, 0xc0000000L to 24,
            0xc0a80000L to 16, 0xc6120000L to 15, 0xe0000000L to 3)
        val points = mutableSetOf(0L)
        val excluded = privateRanges.map { (start, bits) ->
            val end = start + (1L shl (32-bits))
            points.add(end)
            start until end
        }
        for (r in routes) {
            val dest = r.destination
            if (dest.address !is Inet4Address) continue
            val start = dest.address.address.fold(0L) { n,b -> n*256 + (b.toInt() and 255) }
            points.add(start)
            points.add(start + (1L shl (32-dest.prefixLength)))
        }
        return points.all { n ->
            n >= (1L shl 32) || excluded.any { n in it } ||
                safe(InetAddress.getByAddress(ByteArray(4) { (n shr (24-it*8)).toByte() }))
        }
    }
}
