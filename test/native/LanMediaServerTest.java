import io.xlist.share.LanMediaServer;
import io.xlist.share.RemoteMediaSource;
import com.sun.net.httpserver.HttpServer;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.regex.*;

public class LanMediaServerTest {
    static int checks=0;
    static void check(boolean ok,String label) { if(!ok) throw new AssertionError(label); checks++; }
    static class Result {
        int status; byte[] body; Map<String,List<String>> headers;
        String text() { return new String(body,StandardCharsets.UTF_8); }
    }
    static Result get(String url,String method,String range) throws Exception {
        HttpURLConnection c=(HttpURLConnection)new URL(url).openConnection(); c.setReadTimeout(2000); c.setConnectTimeout(2000);
        c.setRequestMethod(method); if(range!=null)c.setRequestProperty("Range",range);
        Result r=new Result(); r.status=c.getResponseCode(); r.headers=c.getHeaderFields();
        InputStream input=r.status>=400?c.getErrorStream():c.getInputStream();
        ByteArrayOutputStream out=new ByteArrayOutputStream();
        if(input!=null) { byte[] b=new byte[4096]; int n; while((n=input.read(b))!=-1)out.write(b,0,n); input.close(); }
        r.body=out.toByteArray(); c.disconnect(); return r;
    }
    static String path(String text) { Matcher m=Pattern.compile("/s/[0-9a-f]+/r/[0-9a-f]+").matcher(text); if(!m.find())throw new AssertionError("No rewritten resource"); return m.group(); }
    public static void main(String[] args) throws Exception {
        byte[] video=new byte[10000]; for(int i=0;i<video.length;i++)video[i]=(byte)(i%251);
        AtomicReference<String> auth=new AtomicReference<>(), otherAuth=new AtomicReference<>();
        HttpServer upstream=HttpServer.create(new InetSocketAddress("127.0.0.1",0),0);
        HttpServer other=HttpServer.create(new InetSocketAddress("127.0.0.1",0),0);
        other.createContext("/other.mp4",e->{otherAuth.set(e.getRequestHeaders().getFirst("Authorization"));e.sendResponseHeaders(200,video.length);e.getResponseBody().write(video);e.close();}); other.start();
        upstream.createContext("/",e->{
            auth.set(e.getRequestHeaders().getFirst("Authorization")); String p=e.getRequestURI().getPath();
            if(p.equals("/redirect")){e.getResponseHeaders().set("Location","http://127.0.0.1:"+other.getAddress().getPort()+"/other.mp4");e.sendResponseHeaders(302,-1);e.close();return;}
            byte[] bytes=video; String type="video/mp4";
            if(p.endsWith(".m3u8")){
                type="application/vnd.apple.mpegurl";
                bytes=(p.contains("child")?"#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"../key\"\n#EXTINF:5,\n../seg.ts\n#EXT-X-ENDLIST\n":"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=10000\nfolder/child.m3u8\n").getBytes(StandardCharsets.UTF_8);
            }
            e.getResponseHeaders().set("Content-Type",type); e.getResponseHeaders().set("Accept-Ranges","bytes");
            e.getResponseHeaders().set("Set-Cookie","secret=not-for-browser");
            if(e.getRequestMethod().equals("HEAD")){e.getResponseHeaders().set("Content-Length",""+bytes.length);e.sendResponseHeaders(200,-1);e.close();return;}
            String range=e.getRequestHeaders().getFirst("Range"); int status=200,start=0,end=bytes.length;
            if(range!=null){try{long[] part=LanMediaServer.range(range,bytes.length);start=(int)part[0];end=start+(int)part[1];status=206;e.getResponseHeaders().set("Content-Range","bytes "+start+"-"+(end-1)+"/"+bytes.length);}catch(IOException err){e.getResponseHeaders().set("Content-Range","bytes */"+bytes.length);e.sendResponseHeaders(416,-1);e.close();return;}}
            e.sendResponseHeaders(status,end-start);e.getResponseBody().write(bytes,start,end-start);e.close();
        }); upstream.start();
        String root="http://127.0.0.1:"+upstream.getAddress().getPort();
        LanMediaServer server=null;
        try {
            Map<String,String> headers=new HashMap<>();headers.put("Authorization","private-test-token");headers.put("Referer",root+"/");
            server=new LanMediaServer(new RemoteMediaSource(root+"/video.mp4",headers,"video/mp4"),n->"<video controls></video>".getBytes(StandardCharsets.UTF_8),s->true,k->{}); server.start();
            String host="http://127.0.0.1:"+server.port(), base=host+server.path();
            check(get(host+"/s/wrong/","GET",null).status==404,"wrong token");
            check(get(base,"GET",null).text().contains("<video"),"browser page");
            Result head=get(base+"media","HEAD",null);check(head.status==200&&head.body.length==0,"HEAD no body");
            Result range=get(base+"media","GET","bytes=10-19");check(range.status==206&&Arrays.equals(range.body,Arrays.copyOfRange(video,10,20)),"byte-range seek");
            check("private-test-token".equals(auth.get()),"upstream auth retained");
            check(!range.headers.containsKey("Set-cookie")&&!range.headers.containsKey("Authorization"),"private headers not forwarded");
            check(Arrays.equals(get(base+"media","GET","bytes=-5").body,Arrays.copyOfRange(video,9995,10000)),"suffix range");
            check(get(base+"media","GET","bytes=99999-").status==416,"unsatisfiable range");
            check(get(base+"media","GET","bytes=0-1,4-5").status==416,"multiple ranges rejected");
            check(get(base+"../../etc/passwd","GET",null).status==404,"no file traversal");
            check(get(base+"r/00000000000000000000000000000000","GET",null).status==404,"unregistered resources rejected");
            check(server.sent.get()>0,"stream byte counters");
            server.close(); boolean refused=false;try{get(base+"media","GET",null);}catch(IOException stopped){refused=true;}check(refused,"stop closes listener");
            server=new LanMediaServer(new RemoteMediaSource(root+"/master.m3u8",headers,"video/mp4"),n->new byte[0],s->true,k->{});server.start();host="http://127.0.0.1:"+server.port();base=host+server.path();
            String manifest=get(base+"media","GET",null).text();check(!manifest.contains(root)&&!manifest.contains("private-test-token"),"manifest hides upstream");
            String child=get(host+path(manifest),"GET",null).text();check(child.contains("URI=\"/s/")&&!child.contains("../"),"nested playlist and key rewrite");
            check(get(host+path(child),"GET",null).status==200,"rewritten resource resolves");server.close();
            server=new LanMediaServer(new RemoteMediaSource(root+"/redirect",headers,"video/mp4"),n->new byte[0],s->true,k->{});server.start();base="http://127.0.0.1:"+server.port()+server.path();
            check(get(base+"media","GET",null).status==200,"upstream redirect streaming");check(otherAuth.get()==null,"cross-origin redirect drops auth");
            check(Arrays.equals(LanMediaServer.range("bytes=5-100",10),new long[]{5,5}),"local end clamped");
            check(Arrays.equals(LanMediaServer.range("bytes=4-",10),new long[]{4,6}),"local open range");
            boolean invalid=false;try{LanMediaServer.range("bytes=-0",10);}catch(IOException bad){invalid=true;}check(invalid,"invalid suffix rejected");
            System.out.println("LAN native checks passed: "+checks);
        } finally { if(server!=null)server.close();upstream.stop(0);other.stop(0); }
    }
}
