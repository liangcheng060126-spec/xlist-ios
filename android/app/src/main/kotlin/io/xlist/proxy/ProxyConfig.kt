package io.xlist.proxy

import org.json.JSONArray
import org.json.JSONObject
import java.net.InetAddress
import java.util.UUID

object ProxyConfig {
    fun validate(node: JSONObject) {
        require(node.getString("id").length in 1..100)
        val host = node.getString("address")
        require(host.length in 1..253 && !host.any { it.isWhitespace() || it in "/\\@?#" })
        require(node.getInt("port") in 1..65535)
        UUID.fromString(node.getString("uuid"))
        require(node.optInt("alterId") == 0)
        require(node.getString("transport") in listOf("tcp", "ws", "grpc", "httpupgrade"))
        require(node.getString("security") in listOf("auto", "aes-128-gcm", "chacha20-poly1305", "none", "zero"))
        require(node.optString("headerType", "none") in listOf("none", "http"))
        require(node.optString("name").length <= 120)
        val dns = node.optString("dns", "1.1.1.1")
        require(dns.matches(Regex("[0-9a-fA-F:.]+")))
        InetAddress.getByName(dns)
    }

    fun build(node: JSONObject, endpoint: String, bridgePort: Int, bridgePassword: String): String {
        validate(node)
        val transport = node.getString("transport")
        val tls = node.optBoolean("tls")
        val originalHost = node.getString("address")
        val stream = JSONObject().put("network", transport).put("security", if (tls) "tls" else "none")
            .put("sockopt", JSONObject().put("dialerProxy", "transport"))
        if (tls) {
            val settings = JSONObject().put("serverName", node.optString("sni").ifEmpty { originalHost })
                .put("allowInsecure", false)
            val alpn = node.optString("alpn").split(',').map { it.trim() }.filter { it.isNotEmpty() }
            if (alpn.isNotEmpty()) settings.put("alpn", JSONArray(alpn))
            stream.put("tlsSettings", settings)
        }
        val host = node.optString("host").ifEmpty { originalHost }
        val path = node.optString("path").ifEmpty { "/" }
        when (transport) {
            "ws" -> stream.put("wsSettings", JSONObject().put("path", path).put("headers", JSONObject().put("Host", host)))
            "httpupgrade" -> stream.put("httpupgradeSettings", JSONObject().put("path", path).put("host", host))
            "grpc" -> stream.put("grpcSettings", JSONObject().put("serviceName", node.optString("path")).put("authority", node.optString("host")))
            "tcp" -> if (node.optString("headerType") == "http") {
                // Xray replaces ALL default request headers when any header is
                // supplied. Host alone drops User-Agent/Connection and differs
                // from the complete HTTP request used by compatible clients.
                val hosts = host.split(',').map { it.trim() }.filter { it.isNotEmpty() }
                val paths = path.split(',').map { it.trim() }.filter { it.isNotEmpty() }
                val headers = JSONObject().put("Host", JSONArray(hosts))
                    .put("User-Agent", JSONArray().put("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36"))
                    .put("Accept-Encoding", JSONArray().put("gzip, deflate"))
                    .put("Connection", JSONArray().put("keep-alive"))
                    .put("Pragma", JSONArray().put("no-cache"))
                stream.put("tcpSettings", JSONObject().put("header", JSONObject().put("type", "http")
                    .put("request", JSONObject().put("version", "1.1").put("method", "GET")
                        .put("path", JSONArray(paths)).put("headers", headers))))
            }
        }
        val user = JSONObject().put("id", node.getString("uuid")).put("alterId", 0).put("security", node.getString("security"))
        val proxy = JSONObject().put("tag", "proxy").put("protocol", "vmess").put("streamSettings", stream)
            .put("settings", JSONObject().put("vnext", JSONArray().put(JSONObject().put("address", endpoint)
                .put("port", node.getInt("port")).put("users", JSONArray().put(user)))))
        val bridge = JSONObject().put("tag", "transport").put("protocol", "socks").put("settings",
            JSONObject().put("servers", JSONArray().put(JSONObject().put("address", "127.0.0.1").put("port", bridgePort)
                .put("users", JSONArray().put(JSONObject().put("user", "xlist").put("pass", bridgePassword))))))
        return JSONObject().put("log", JSONObject().put("loglevel", "error"))
            .put("stats", JSONObject()).put("policy", JSONObject().put("system", JSONObject()
                .put("statsOutboundUplink", true).put("statsOutboundDownlink", true)))
            .put("inbounds", JSONArray().put(JSONObject().put("tag", "app-tun").put("protocol", "tun")
                .put("settings", JSONObject().put("name", "xlist").put("mtu", 1500).put("autoOutboundsInterface", ""))))
            .put("outbounds", JSONArray().put(proxy).put(bridge))
            // Every application destination, including RFC1918 IPv4 and IPv6, goes to VMess.
            .put("routing", JSONObject().put("domainStrategy", "AsIs").put("rules", JSONArray().put(
                JSONObject().put("type", "field").put("inboundTag", JSONArray().put("app-tun")).put("outboundTag", "proxy"))))
            .toString()
    }
}
