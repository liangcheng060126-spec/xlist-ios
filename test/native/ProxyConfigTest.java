import io.xlist.proxy.ProxyConfig;
import org.json.JSONArray;
import org.json.JSONObject;

/** Regression contract for the exact native config class compiled into the APK. */
public class ProxyConfigTest {
    private static int checks;
    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
        checks++;
    }
    private static JSONObject node() {
        return new JSONObject().put("id", "local-test").put("name", "Config regression")
            .put("address", "node.example").put("port", 443)
            .put("uuid", "d953b7fd-9fc3-4e19-8a27-00c577a7ef10")
            .put("alterId", 0).put("transport", "tcp").put("security", "aes-128-gcm")
            .put("headerType", "http").put("host", "front.example, other.example")
            .put("path", "/first, /second").put("dns", "1.1.1.1").put("tls", false);
    }
    public static void main(String[] args) {
        JSONObject root = new JSONObject(ProxyConfig.INSTANCE.build(node(), "198.51.100.7", 12345, "owned-test-secret"));
        JSONObject outbound = root.getJSONArray("outbounds").getJSONObject(0);
        JSONObject stream = outbound.getJSONObject("streamSettings");
        JSONObject request = stream.getJSONObject("tcpSettings").getJSONObject("header").getJSONObject("request");
        JSONObject headers = request.getJSONObject("headers");
        check(headers.getJSONArray("User-Agent").getString(0).contains("Mozilla"), "custom Host must retain browser User-Agent");
        check(headers.getJSONArray("Connection").getString(0).equals("keep-alive"), "custom Host must retain connection policy");
        check(headers.getJSONArray("Accept-Encoding").length() > 0, "complete HTTP request headers");
        check(headers.getJSONArray("Pragma").getString(0).equals("no-cache"), "complete cache policy");
        check(request.getString("method").equals("GET") && request.getString("version").equals("1.1"), "valid request line");
        check(headers.getJSONArray("Host").length() == 2 && headers.getJSONArray("Host").getString(1).equals("other.example"), "multiple host alternatives");
        check(request.getJSONArray("path").length() == 2 && request.getJSONArray("path").getString(1).equals("/second"), "multiple path alternatives");
        check(stream.getJSONObject("sockopt").getString("dialerProxy").equals("transport"), "protected transport preserved");
        check(outbound.getJSONObject("settings").getJSONArray("vnext").getJSONObject(0).getString("address").equals("198.51.100.7"), "resolved endpoint preserved");
        check(root.getJSONArray("outbounds").length() == 2, "no direct bypass outbound added");
        check(root.getJSONObject("routing").getJSONArray("rules").getJSONObject(0).getString("outboundTag").equals("proxy"), "all app destinations still routed to VMess");
        JSONObject plain = new JSONObject(ProxyConfig.INSTANCE.build(node().put("headerType", "none"), "198.51.100.7", 12345, "owned-test-secret"));
        check(!plain.getJSONArray("outbounds").getJSONObject(0).getJSONObject("streamSettings").has("tcpSettings"), "plain TCP unaffected");
        JSONObject tls = new JSONObject(ProxyConfig.INSTANCE.build(node().put("transport", "ws").put("tls", true).put("sni", "certificate.example"), "198.51.100.7", 12345, "owned-test-secret"))
            .getJSONArray("outbounds").getJSONObject(0).getJSONObject("streamSettings");
        check(!tls.has("tcpSettings") && tls.has("wsSettings"), "WebSocket unaffected");
        check(!tls.getJSONObject("tlsSettings").getBoolean("allowInsecure"), "certificate verification retained");
        System.out.println("Native proxy config checks passed: " + checks);
    }
}
