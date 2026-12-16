import io.xlist.share.*;
import java.io.*;
import java.net.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

/** Run on Android as well as the host: exercises Android's real Okio streams. */
public class LanCloseNetworkCheck {
    public static void main(String[] args) {
        // Android vendor HTTP threads may keep a standalone app_process alive
        // after main returns. Exit only after the assertions and fixture cleanup.
        try { runChecks(); }
        catch(Throwable error) { error.printStackTrace(); System.exit(1); }
        System.exit(0);
    }
    private static void runChecks() throws Exception {
        AtomicReference<Throwable> fatal=new AtomicReference<>();
        Thread.setDefaultUncaughtExceptionHandler((thread,error)->fatal.compareAndSet(null,error));
        AtomicInteger reports=new AtomicInteger(), sent=new AtomicInteger();
        ServerSocket upstream=new ServerSocket(0,16,InetAddress.getByName("127.0.0.1"));
        Thread accept=new Thread(()->{
            while(!upstream.isClosed()) {
                try {
                    Socket socket=upstream.accept();socket.setSoTimeout(2000);
                    Thread writer=new Thread(()->{
                        try(Socket owned=socket) {
                            BufferedReader reader=new BufferedReader(new InputStreamReader(owned.getInputStream(),"US-ASCII"));
                            for(String line;(line=reader.readLine())!=null&&!line.isEmpty();) {}
                            OutputStream out=owned.getOutputStream();
                            out.write("HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 1048576\r\nConnection: close\r\n\r\n".getBytes("US-ASCII"));
                            byte[] block=new byte[4096];
                            for(int i=0;i<256;i++) { out.write(block);out.flush();Thread.sleep(8); }
                        } catch(IOException ignored) {} catch(InterruptedException error) { Thread.currentThread().interrupt(); }
                    },"Fixture-upstream");writer.setDaemon(true);writer.start();
                } catch(IOException ignored) { if(!upstream.isClosed()) fatal.compareAndSet(null,ignored); }
            }
        },"Fixture-accept");accept.setDaemon(true);accept.start();
        long slowestStop=0;
        try {
            for(int round=0;round<24;round++) {
                LanMediaServer server=new LanMediaServer(new RemoteMediaSource("http://127.0.0.1:"+upstream.getLocalPort()+"/video.mp4",java.util.Collections.emptyMap(),"video/mp4"),
                    name->new byte[0],socket->true,kind->reports.incrementAndGet(),"127.0.0.1",0,false);
                server.start();
                HttpURLConnection client=(HttpURLConnection)new URL("http://127.0.0.1:"+server.port()+server.path()+"media").openConnection();
                client.setReadTimeout(2000);client.setConnectTimeout(2000);
                try {
                    if(client.getResponseCode()!=200||client.getInputStream().read(new byte[128])<=0) throw new AssertionError("No forwarded bytes");
                    sent.incrementAndGet();
                    long before=System.nanoTime();server.close();server.close();
                    slowestStop=Math.max(slowestStop,TimeUnit.NANOSECONDS.toMillis(System.nanoTime()-before));
                } finally { server.close();client.disconnect(); }
                Thread.sleep(30);
            }
            Thread.sleep(300);
            if(fatal.get()!=null) throw new AssertionError("Background uncaught failure",fatal.get());
            if(reports.get()!=0) throw new AssertionError("Unexpected close/stream failures: "+reports.get());
            if(slowestStop>1000) throw new AssertionError("Stop blocked: "+slowestStop);
            System.out.println("Android/host network close passed: "+sent.get()+" streaming stops; max stop "+slowestStop+" ms; no uncaught failures");
        } finally { upstream.close(); }
    }
}
