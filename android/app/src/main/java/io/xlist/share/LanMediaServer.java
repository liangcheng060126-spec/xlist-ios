package io.xlist.share;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicLong;

/** A single-episode, token scoped, bounded streaming server. No arbitrary URL endpoint. */
public final class LanMediaServer implements Closeable {
    public interface Source {
        Reply open(String resource, String range, boolean head) throws IOException;
        default void setBasePath(String path) {}
        default void setServerPort(int port) {}
        default String status() { return "{\"stage\":\"ready\",\"mode\":\"original\",\"generation\":\"original\"}"; }
        default boolean seek(double seconds) { return false; }
        default boolean forceVideo(double seconds) { return false; }
        default boolean control(String resource,double seconds,boolean force) {
            return force?resource.equals("force")&&forceVideo(seconds):resource.equals("seek")&&seek(seconds);
        }
        default void close() {}
    }
    public interface Assets { byte[] read(String name) throws IOException; }
    public interface SocketPolicy { boolean allow(Socket socket); }
    public interface Reporter { void failed(String kind); }
    public static final class Reply implements Closeable {
        public final int status;
        public final String type, contentRange, disposition;
        public final long length;
        public final boolean seekable;
        public final InputStream body;
        private final Closeable cleanup;
        private final InputStream rawBody;
        private final Object ioLock=new Object();
        private boolean released;
        public Reply(int status, String type, long length, String contentRange,
                     boolean seekable, InputStream body, Closeable cleanup) {
            this(status,type,length,contentRange,seekable,body,cleanup,null);
        }
        public Reply(int status, String type, long length, String contentRange,
                     boolean seekable, InputStream body, Closeable cleanup,String disposition) {
            this.status=status; this.type=type; this.length=length; this.contentRange=contentRange;
            this.seekable=seekable; this.rawBody=body; this.cleanup=cleanup; this.disposition=disposition;
            // Android's HttpURLConnection/Okio stream must not be closed while
            // read() is in progress. Wrappers share this ownership boundary.
            this.body=body==null?null:new FilterInputStream(body) {
                public int read() throws IOException { synchronized(ioLock) { ensureOpen();return in.read(); } }
                public int read(byte[] b) throws IOException { return read(b,0,b.length); }
                public int read(byte[] b,int off,int count) throws IOException { synchronized(ioLock) { ensureOpen();return in.read(b,off,count); } }
                public long skip(long count) throws IOException { synchronized(ioLock) { ensureOpen();return in.skip(count); } }
                public int available() throws IOException { synchronized(ioLock) { ensureOpen();return in.available(); } }
                public void mark(int limit) { synchronized(ioLock) { if(!released) in.mark(limit); } }
                public void reset() throws IOException { synchronized(ioLock) { ensureOpen();in.reset(); } }
                public boolean markSupported() { return in.markSupported(); }
                public void close() throws IOException { Reply.this.close(); }
            };
        }
        private void ensureOpen() throws IOException {
            if(released) throw new IOException("Response closed");
        }
        public void close() throws IOException {
            synchronized(ioLock) {
                if(released) return;
                released=true;
                IOException failure=null;
                try { if(cleanup!=null) cleanup.close(); }
                catch(Exception error) { failure=new IOException("Response cleanup failed",error); }
                try { if(rawBody!=null) rawBody.close(); }
                catch(Exception error) {
                    if(failure==null) failure=new IOException("Response close failed",error);
                    else failure.addSuppressed(error);
                }
                if(failure!=null) throw failure;
            }
        }
    }
    private final ServerSocket listener;
    private final Source source;
    private final Assets assets;
    private final SocketPolicy policy;
    private final Reporter reporter;
    private final String prefix;
    private final Set<Socket> sockets=ConcurrentHashMap.newKeySet();
    private final Set<Reply> replies=ConcurrentHashMap.newKeySet();
    private final ExecutorService workers=new ThreadPoolExecutor(0, 16, 30, TimeUnit.SECONDS,
            new SynchronousQueue<Runnable>(), r -> { Thread t=new Thread(r,"Xlist-LAN-client"); t.setDaemon(true); return t; });
    private volatile boolean closed;
    public final AtomicLong sent=new AtomicLong();

    public LanMediaServer(Source source, Assets assets, SocketPolicy policy, Reporter reporter) throws IOException {
        this(source,assets,policy,reporter,"0.0.0.0",0,false);
    }
    public LanMediaServer(Source source, Assets assets, SocketPolicy policy, Reporter reporter,
                          String bindAddress,int port,boolean library) throws IOException {
        this.source=source; this.assets=assets; this.policy=policy; this.reporter=reporter;
        byte[] secret=new byte[24]; new SecureRandom().nextBytes(secret);
        StringBuilder token=new StringBuilder(); for(byte b:secret) token.append(String.format(Locale.US,"%02x",b&255));
        prefix=library?"/":"/s/"+token+"/";
        source.setBasePath(prefix);
        listener=new ServerSocket(); listener.setReuseAddress(true);
        try { listener.bind(new InetSocketAddress(InetAddress.getByName(bindAddress),port),16); }
        catch(IOException | RuntimeException error) { listener.close();throw error; }
        source.setServerPort(listener.getLocalPort());
    }
    public int port() { return listener.getLocalPort(); }
    public String path() { return prefix; }
    public int connections() { return replies.size(); }
    public void start() {
        Thread thread=new Thread(() -> {
            while(!closed) {
                try {
                    Socket socket=listener.accept();
                    InetAddress peer=socket.getInetAddress();
                    if (!(peer.isLoopbackAddress() || peer.isSiteLocalAddress() || peer.isLinkLocalAddress()) || !policy.allow(socket)) {
                        socket.close(); continue;
                    }
                    socket.setSoTimeout(15000); socket.setTcpNoDelay(true); sockets.add(socket);
                    try { workers.execute(() -> serve(socket)); }
                    catch(RejectedExecutionException busy) { sockets.remove(socket); socket.close(); }
                } catch(IOException error) { if(!closed) reporter.failed("accept"); }
            }
        },"Xlist-LAN-accept"); thread.setDaemon(true); thread.start();
    }
    private static String line(InputStream input, int max) throws IOException {
        ByteArrayOutputStream bytes=new ByteArrayOutputStream(); int value;
        while((value=input.read())!=-1) {
            if(value=='\n') return new String(bytes.toByteArray(),StandardCharsets.US_ASCII).replace("\r","");
            if(bytes.size()>=max) throw new IOException("Header too large");
            bytes.write(value);
        }
        throw new EOFException();
    }
    private void serve(Socket socket) {
        try(Socket client=socket) {
            InputStream input=new BufferedInputStream(client.getInputStream());
            String[] request=line(input,8192).split(" ");
            if(request.length!=3 || !request[2].startsWith("HTTP/1.")) { small(client,400,false,"Invalid request"); return; }
            boolean head=request[0].equals("HEAD"), post=request[0].equals("POST");
            if(!head && !post && !request[0].equals("GET")) { small(client,405,false,"GET, HEAD or POST required"); return; }
            String range=null, origin=null, host=null; int budget=32768;
            for(int i=0;;i++) {
                String row=line(input,8192); budget-=row.length();
                if(i>80 || budget<0) throw new IOException("Headers too large");
                if(row.isEmpty()) break;
                int colon=row.indexOf(':'); if(colon<1) throw new IOException("Invalid header");
                if(row.substring(0,colon).equalsIgnoreCase("Range")) {
                    if(range!=null) { small(client,416,head,"Single range required"); return; }
                    range=row.substring(colon+1).trim();
                }
                if(row.substring(0,colon).equalsIgnoreCase("Origin")) origin=row.substring(colon+1).trim();
                if(row.substring(0,colon).equalsIgnoreCase("Host")) host=row.substring(colon+1).trim();
            }
            String target=request[1].split("\\?",2)[0];
            if(!target.startsWith(prefix)) { small(client,404,head,"Share expired or unavailable"); return; }
            String resource=target.substring(prefix.length());
            if(post) {
                if(!(resource.equals("seek") || resource.equals("force") || resource.matches("files/[0-9a-f]{32}/(?:seek|force)")) || origin==null || !origin.equals("http://"+host)) { small(client,403,false,"Same-origin control required"); return; }
                try {
                    String query=request[1].split("\\?",2)[1];
                    if(!query.matches("time=[0-9]+(?:\\.[0-9]+)?")) throw new IllegalArgumentException();
                    double seconds=Double.parseDouble(query.substring(5));
                    boolean accepted=source.control(resource,seconds,resource.equals("force")||resource.endsWith("/force"));
                    small(client,accepted?200:409,false,"Requested");
                } catch(RuntimeException invalid) { small(client,400,false,"Invalid position"); }
                return;
            }
            if(resource.equals("status")) { smallJson(client,head,source.status()); return; }
            if(resource.isEmpty() || resource.equals("hls.min.js") || resource.equals("browser-player.js") || resource.equals("seek-bar.js") || resource.equals("playback-gestures.js") || resource.equals("player-list.js") || resource.equals("browser-ui.css") || resource.equals("folder.js") || resource.equals("library.js") || resource.equals("preview.js") || resource.matches("player/[a-zA-Z0-9_./-]+")) {
                if(resource.contains("..") || resource.contains("//")) { small(client,404,head,"Not found"); return; }
                byte[] data;
                try { data=assets.read(resource.isEmpty()?"index.html":resource); }
                catch(FileNotFoundException missing) { small(client,404,head,"Not found"); return; }
                String type=resource.isEmpty()?"text/html; charset=utf-8":resource.endsWith(".wasm")?"application/wasm":resource.endsWith(".css")?"text/css; charset=utf-8":resource.endsWith(".txt")?"text/plain; charset=utf-8":resource.endsWith(".json")?"application/json":"application/javascript";
                // The library reuses the same origin across app upgrades. Never
                // let yesterday's UI scripts run against the new page and API.
                boolean cacheable=resource.startsWith("player/") || resource.equals("hls.min.js");
                writeHeaders(client,200,type,data.length,null,false,cacheable);
                if(!head) client.getOutputStream().write(data); return;
            }
            if(!(resource.equals("media") || resource.equals("original") || resource.matches("r/[0-9a-f]{32}") || resource.matches("h/[0-9a-f]{12}/(?:index\\.m3u8|seg-[0-9]+\\.ts)") || resource.matches("browse/(?:root|[0-9a-f]{32})/[1-9][0-9]{0,4}") || resource.matches("watch/[0-9a-f]{32}") || resource.matches("files/[0-9a-f]{32}/(?:media|original|status|r/[0-9a-f]{32}|h/[0-9a-f]{12}/(?:index\\.m3u8|seg-[0-9]+\\.ts))"))) { small(client,404,head,"Not found"); return; }
            if(range!=null && !range.matches("bytes=(?:[0-9]+-[0-9]*|-[0-9]+)")) { small(client,416,head,"Invalid range"); return; }
            Reply reply;
            try { reply=source.open(resource,range,head); }
            catch(IOException unavailable) { small(client,502,head,"Video temporarily unavailable"); reporter.failed("source"); return; }
            replies.add(reply);
            try(Reply owned=reply) {
                if(closed) return;
                writeHeaders(client,reply.status,reply.type,reply.length,reply.contentRange,reply.seekable,false,reply.disposition);
                if(!head && reply.body!=null) {
                    byte[] buffer=new byte[65536]; long remaining=reply.length;
                    while(!closed && remaining!=0) {
                        int count=reply.body.read(buffer,0,(int)(remaining<0?buffer.length:Math.min(buffer.length,remaining)));
                        if(count<0) break;
                        client.getOutputStream().write(buffer,0,count); sent.addAndGet(count);
                        if(remaining>0) remaining-=count;
                    }
                }
            } finally { replies.remove(reply); }
        } catch(Exception error) {
            if(!closed && !(error instanceof SocketException)) reporter.failed("stream");
            // Client may already be closed; never append a second HTTP response to a stream.
        } finally { sockets.remove(socket); }
    }
    private static String safe(String value) { return value==null?"":value.replace("\r","").replace("\n",""); }
    private static void writeHeaders(Socket socket,int status,String type,long size,String range,boolean seekable) throws IOException {
        writeHeaders(socket,status,type,size,range,seekable,false);
    }
    private static void writeHeaders(Socket socket,int status,String type,long size,String range,boolean seekable,boolean staticAsset) throws IOException {
        writeHeaders(socket,status,type,size,range,seekable,staticAsset,null);
    }
    private static void writeHeaders(Socket socket,int status,String type,long size,String range,boolean seekable,boolean staticAsset,String disposition) throws IOException {
        String reason=status==200?"OK":status==206?"Partial Content":status==416?"Range Not Satisfiable":status==404?"Not Found":"Response";
        StringBuilder row=new StringBuilder("HTTP/1.1 "+status+" "+reason+"\r\nConnection: close\r\nCache-Control: "+(staticAsset?"private, max-age=86400":"no-store")+"\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n");
        row.append("Content-Type: ").append(safe(type==null?"application/octet-stream":type)).append("\r\n");
        if(size>=0) row.append("Content-Length: ").append(size).append("\r\n");
        if(range!=null) row.append("Content-Range: ").append(safe(range)).append("\r\n");
        if(seekable) row.append("Accept-Ranges: bytes\r\n");
        if(disposition!=null) row.append("Content-Disposition: ").append(safe(disposition)).append("\r\n");
        row.append("Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; worker-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'\r\n\r\n");
        socket.getOutputStream().write(row.toString().getBytes(StandardCharsets.US_ASCII));
    }
    private static void small(Socket socket,int status,boolean head,String value) throws IOException {
        byte[] data=value.getBytes(StandardCharsets.UTF_8); writeHeaders(socket,status,"text/plain; charset=utf-8",data.length,null,false);
        if(!head) socket.getOutputStream().write(data);
    }
    private static void smallJson(Socket socket,boolean head,String value) throws IOException {
        byte[] data=value.getBytes(StandardCharsets.UTF_8); writeHeaders(socket,200,"application/json; charset=utf-8",data.length,null,false);
        if(!head) socket.getOutputStream().write(data);
    }
    public static long[] range(String header,long size) throws IOException {
        if(header==null) return new long[]{0,size};
        try {
            if(size<=0 || !header.matches("bytes=(?:[0-9]+-[0-9]*|-[0-9]+)")) throw new IllegalArgumentException();
            String[] parts=header.substring(6).split("-",-1); long start,end;
            if(parts[0].isEmpty()) { long suffix=Long.parseLong(parts[1]); if(suffix<=0) throw new IllegalArgumentException(); start=Math.max(0,size-suffix); end=size-1; }
            else { start=Long.parseLong(parts[0]); end=parts[1].isEmpty()?size-1:Math.min(size-1,Long.parseLong(parts[1])); }
            if(start>=size || end<start) throw new IllegalArgumentException();
            return new long[]{start,end-start+1};
        } catch(RuntimeException error) { throw new IOException("Invalid range"); }
    }
    public synchronized void close() {
        if(closed) return;
        closed=true; try { listener.close(); } catch(IOException ignored) {}
        for(Socket socket:sockets) try { socket.close(); } catch(IOException ignored) {}
        List<Reply> closing=new ArrayList<>(replies);
        workers.shutdownNow(); sockets.clear(); replies.clear();
        // A provider close can block on network I/O; never block Android's main
        // thread when a user stops sharing from the foreground notification.
        Thread cleanup=new Thread(() -> {
            try { source.close(); } catch(Exception ignored) { reporter.failed("close"); }
            for(Reply reply:closing) try { reply.close(); } catch(Exception ignored) { reporter.failed("close"); }
        },"Xlist-LAN-close");
        cleanup.setDaemon(true); cleanup.start();
    }
}
