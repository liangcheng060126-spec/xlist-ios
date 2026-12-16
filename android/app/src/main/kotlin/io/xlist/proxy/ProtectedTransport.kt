package io.xlist.proxy

import android.net.VpnService
import android.util.Base64
import android.util.Log
import java.io.DataInputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore

/** Only the core's authenticated TCP transport to this node can bypass our TUN.
 * No destination IP is excluded from Android's app routes, including the node IP.
 */
class ProtectedTransport(private val vpn: VpnService, private val endpoint: InetAddress,
                         private val endpointPort: Int, private val onFailure: () -> Unit) : AutoCloseable {
    val password: String = Base64.encodeToString(ByteArray(24).apply { SecureRandom().nextBytes(this) }, Base64.NO_WRAP)
    private val server = ServerSocket().apply { bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0)) }
    val port: Int get() = server.localPort
    private val sockets = Collections.newSetFromMap(ConcurrentHashMap<Socket, Boolean>())
    private val permits = Semaphore(32)
    private val workers = Executors.newCachedThreadPool()
    @Volatile private var closed = false

    init {
        Thread({
            while (!closed) {
                val client = try { server.accept() } catch (_: Exception) { break }
                if (!permits.tryAcquire()) { client.close(); continue }
                sockets.add(client)
                try { workers.execute { handle(client) } } catch (_: Exception) { client.close(); permits.release() }
            }
        }, "XlistProxyTransport").start()
    }

    private fun handle(client: Socket) {
        var remote: Socket? = null
        var authenticated = false
        var connected = false
        var phase = "greeting"
        try {
            client.soTimeout = 5000
            val input = DataInputStream(client.getInputStream())
            val output = client.getOutputStream()
            require(input.readUnsignedByte() == 5)
            val methods = ByteArray(input.readUnsignedByte()).also { input.readFully(it) }
            require(methods.contains(2.toByte()))
            output.write(byteArrayOf(5, 2)); output.flush()
            phase = "authentication"
            require(input.readUnsignedByte() == 1)
            val user = ByteArray(input.readUnsignedByte()).also { input.readFully(it) }
            val secret = ByteArray(input.readUnsignedByte()).also { input.readFully(it) }
            require(String(user, Charsets.UTF_8) == "xlist" && MessageDigest.isEqual(secret, password.toByteArray(Charsets.UTF_8)))
            output.write(byteArrayOf(1, 0)); output.flush()
            authenticated = true
            phase = "address"
            require(input.readUnsignedByte() == 5 && input.readUnsignedByte() == 1)
            input.readUnsignedByte()
            val address = when (input.readUnsignedByte()) {
                1 -> InetAddress.getByAddress(ByteArray(4).also { input.readFully(it) })
                4 -> InetAddress.getByAddress(ByteArray(16).also { input.readFully(it) })
                3 -> {
                    val host = String(ByteArray(input.readUnsignedByte()).also { input.readFully(it) }, Charsets.UTF_8)
                    require(host == endpoint.hostAddress)
                    endpoint
                }
                else -> error("Unsupported address")
            }
            val port = input.readUnsignedShort()
            require(address == endpoint && port == endpointPort)
            val connection = Socket()
            phase = "connect"
            remote = connection
            sockets.add(connection)
            // Socket() can have no kernel descriptor yet. Binding a local port
            // materialises it before VpnService.protect passes the fd to netd.
            connection.bind(InetSocketAddress(0))
            phase = "protect"
            check(vpn.protect(connection))
            phase = "connect"
            connection.tcpNoDelay = true
            connection.connect(InetSocketAddress(endpoint, endpointPort), 10000)
            connected = true
            phase = "relay"
            output.write(byteArrayOf(5, 0, 0, 1, 0, 0, 0, 0, 0, 0)); output.flush()
            client.soTimeout = 0
            val finished = CountDownLatch(1)
            workers.execute {
                try { connection.getInputStream().copyTo(output, 32768) }
                catch (_: Exception) { try { client.close() } catch (_: Exception) {} }
                finally { try { client.shutdownOutput() } catch (_: Exception) {}; finished.countDown() }
            }
            try { input.copyTo(connection.getOutputStream(), 32768) }
            finally { try { connection.shutdownOutput() } catch (_: Exception) {} }
            finished.await()
        } catch (error: Exception) {
            if (!closed && !connected) Log.w("XlistProxy", "Transport failure at $phase: ${error.javaClass.simpleName}")
            if (!closed && authenticated && !connected) onFailure()
        } finally {
            try { client.close() } catch (_: Exception) {}
            sockets.remove(client)
            remote?.let { try { it.close() } catch (_: Exception) {}; sockets.remove(it) }
            permits.release()
        }
    }

    override fun close() {
        closed = true
        try { server.close() } catch (_: Exception) {}
        for (socket in sockets) try { socket.close() } catch (_: Exception) {}
        sockets.clear()
        workers.shutdownNow()
    }
}
