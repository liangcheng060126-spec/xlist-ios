import io.xlist.share.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.*;

public class FolderShareTest {
    static int checks;
    static void check(boolean value,String name) { if(!value) throw new AssertionError(name);checks++; }
    static String id(String body,String name) {
        Matcher matcher=Pattern.compile("\\{\"id\":\"([a-f0-9]{32})\",\"name\":\""+Pattern.quote(name)).matcher(body);
        if(!matcher.find())throw new AssertionError("Missing child "+name);return matcher.group(1);
    }
    static String body(LanMediaServer.Reply reply) throws Exception { try(LanMediaServer.Reply r=reply) { return r.body==null?"":new String(r.body.readAllBytes(),StandardCharsets.UTF_8); } }
    static int control(LanMediaServer server,String resource,String origin) throws Exception {
        try(java.net.Socket socket=new java.net.Socket("127.0.0.1",server.port())) {
            socket.setSoTimeout(2000);
            String request="POST "+server.path()+resource+"?time=12 HTTP/1.1\r\nHost: 127.0.0.1:"+server.port()+"\r\n"+(origin==null?"":"Origin: "+origin+"\r\n")+"Content-Length: 0\r\n\r\n";
            socket.getOutputStream().write(request.getBytes(StandardCharsets.UTF_8));
            return Integer.parseInt(new BufferedReader(new InputStreamReader(socket.getInputStream())).readLine().split(" ")[1]);
        }
    }
    public static void main(String[] args) throws Exception {
        AtomicInteger lists=new AtomicInteger(),opened=new AtomicInteger(),closed=new AtomicInteger();
        FolderShareSource.Entry root=new FolderShareSource.Entry("private:/selected","Shared",true,0);
        byte[] payload="original-media-bytes".getBytes(StandardCharsets.UTF_8);
        FolderShareSource.Provider provider=new FolderShareSource.Provider() {
            public FolderShareSource.Listing list(FolderShareSource.Entry e,int page) throws IOException {
                lists.incrementAndGet();
                if(e.key.equals(root.key)) return new FolderShareSource.Listing(page==1?Arrays.asList(
                    new FolderShareSource.Entry("private:/selected/sub","sub",true,0),
                    new FolderShareSource.Entry("private:/selected/1.mkv","1.mkv",false,payload.length),
                    new FolderShareSource.Entry("private:/selected/<script>.html","<script>.html",false,5)):
                    Collections.singletonList(new FolderShareSource.Entry("private:/selected/2.mp4","2.mp4",false,payload.length)),page==1);
                return new FolderShareSource.Listing(Collections.emptyList(),false);
            }
            public LanMediaServer.Source file(FolderShareSource.Entry e) {
                opened.incrementAndGet();
                return (resource,range,head)-> {
                    if(!resource.equals("media"))return new LanMediaServer.Reply(404,"text/plain",0,null,false,null,null);
                    long[] r=LanMediaServer.range(range,payload.length);
                    return new LanMediaServer.Reply(range==null?200:206,"application/octet-stream",r[1],range==null?null:"bytes "+r[0]+"-"+(r[0]+r[1]-1)+"/"+payload.length,true,head?null:new ByteArrayInputStream(payload,(int)r[0],(int)r[1]),null);
                };
            }
            public void close() { closed.incrementAndGet(); }
        };
        String template="<html><head></head><body><!--DIRECTORY_LINK--><h1>__TITLE__</h1><section data-directory=\"__DIRECTORY__\" data-current=\"__CURRENT__\"></section><div data-ext=\"__EXT__\"></div><script src=\"browser-player.js\"></script></body></html>";
        check(FolderShareSource.needsCompatibility("Movie.WMV") && FolderShareSource.needsCompatibility("Movie.asf"),"ASF family recognized case-insensitively");
        check(FolderShareSource.needsCompatibility("Movie.ISO"),"DVD ISO automatically uses compatible playback");
        check(!FolderShareSource.needsCompatibility("Movie.mkv") && !FolderShareSource.needsCompatibility("Movie.wmv.txt"),"other formats retain original playback");
        FolderShareSource source=new FolderShareSource(root,provider,template);
        check(lists.get()==0 && opened.get()==0,"no eager scan or file resolution");
        LanMediaServer server=new LanMediaServer(source,n->"folder".getBytes(StandardCharsets.UTF_8),socket->true,kind->{});
        String base="http://127.0.0.1:"+server.port()+server.path();server.start();
        try {
            String listing=LanMediaServerTest.get(base+"browse/root/1","GET",null).text();
            check(listing.contains("\"more\":true"),"paginated listing");
            check(!listing.contains("private:") && !listing.contains("selected"),"provider paths never reach browser");
            String sub=id(listing,"sub"),file=id(listing,"1.mkv"),html=id(listing,"<script>.html");
            check(opened.get()==0,"listing does not resolve or fetch file bytes");
            String again=LanMediaServerTest.get(base+"browse/root/1","GET",null).text();
            check(file.equals(id(again,"1.mkv")),"stable capability across page refresh");
            String nested=LanMediaServerTest.get(base+"browse/"+sub+"/1","GET",null).text();
            check(nested.contains("\"parent\":\"root\"") && nested.contains("\"items\":[]"),"child navigation and root-bounded parent");
            String second=LanMediaServerTest.get(base+"browse/root/2","GET",null).text();
            check(second.contains("2.mp4") && second.contains("\"more\":false"),"next page");
            String player=LanMediaServerTest.get(base+"watch/"+file,"GET",null).text();
            check(player.contains("<base href=\""+server.path()+"\">"),"nested player uses same-origin root assets");
            check(player.contains("data-media=\"files/"+file+"/media\"") && player.contains("#root"),"selected file and return directory");
            check(player.contains("data-directory=\"root\"") && player.contains("data-current=\""+file+"\""),"player automatically identifies its sibling directory and selected capability");
            check(LanMediaServerTest.get(base+"watch/"+html,"GET",null).status==404,"HTML is not an executable player page");
            LanMediaServerTest.Result range=LanMediaServerTest.get(base+"files/"+file+"/media","GET","bytes=3-8");
            check(range.status==206 && Arrays.equals(range.body,Arrays.copyOfRange(payload,3,9)),"file byte ranges preserved");
            check(range.headers.get("Content-Disposition").get(0).startsWith("attachment;"),"raw files downloaded instead of executing HTML");
            LanMediaServerTest.Result head=LanMediaServerTest.get(base+"files/"+file+"/media","HEAD",null);
            check(head.status==200 && head.body.length==0,"file HEAD metadata only");
            check(opened.get()==1,"file stream source reused");
            check(LanMediaServerTest.get(base+"browse/"+file+"/1","GET",null).status==404,"cannot list a file");
            check(LanMediaServerTest.get(base+"files/"+sub+"/media","GET",null).status==404,"cannot read directory as a file");
            check(LanMediaServerTest.get(base+"browse/"+"a".repeat(32)+"/1","GET",null).status==404,"unknown child capability denied");
            check(LanMediaServerTest.get(base+"browse/root/0","GET",null).status==404,"invalid page rejected");
            check(LanMediaServerTest.get(base+"files/../../private","GET",null).status==404,"path traversal denied");
            check(LanMediaServerTest.get(base+"files/"+file+"/media?url=http://example.com","GET",null).text().equals(new String(payload,StandardCharsets.UTF_8)),"queries cannot select arbitrary URLs");
            check(source.status().contains("\"mode\":\"folder\"") && source.status().contains("\"canConvert\":false"),"folder sharing never creates a converter");
        } finally { server.close(); }
        long closeDeadline=System.nanoTime()+java.util.concurrent.TimeUnit.SECONDS.toNanos(2);
        while(closed.get()!=1&&System.nanoTime()<closeDeadline) Thread.sleep(5);
        check(closed.get()==1,"stopping releases provider");
        check(source.open("browse/root/1",null,false).status==404,"stopped session rejects directory access");
        FolderShareSource invalid=new FolderShareSource(root,new FolderShareSource.Provider() {
            public FolderShareSource.Listing list(FolderShareSource.Entry e,int page) { return new FolderShareSource.Listing(Collections.singletonList(new FolderShareSource.Entry("outside","../escape",false,0)),false); }
            public LanMediaServer.Source file(FolderShareSource.Entry e) { throw new AssertionError(); }
        },template);
        try { invalid.open("browse/root/1",null,false);throw new AssertionError("Invalid entry accepted"); } catch(IOException expected) { checks++; } finally { invalid.close(); }
        check(FolderShareSource.json("x\n\"\\").equals("\"x\\u000a\\\"\\\\\""),"JSON filenames escape control and quote characters");
        FolderShareSource siblings=new FolderShareSource(root,provider,template,false);
        String siblingPage=body(siblings.open("browse/root/1",null,false));
        check(!siblingPage.contains("\"name\":\"sub\"") && siblingPage.contains("1.mkv"),"single-video playlist excludes subdirectories");
        AtomicInteger routed=new AtomicInteger();
        LanMediaServer.Source initial=new LanMediaServer.Source() {
            public LanMediaServer.Reply open(String resource,String range,boolean head) { routed.incrementAndGet();return new LanMediaServer.Reply(200,"text/plain",0,null,false,null,null); }
            public String status() { return "initial-conversion-state"; }
            public boolean seek(double seconds) { return seconds==12; }
        };
        PlaylistMediaSource combined=new PlaylistMediaSource(initial,siblings);combined.setBasePath("/s/test/");
        check(combined.status().equals("initial-conversion-state") && combined.seek(12),"playlist preserves the selected stream conversion status and seek control");
        combined.open("media","bytes=0-1",true).close();
        check(routed.get()==1,"initial media route preserved");
        check(body(combined.open("browse/root/1",null,false)).contains("1.mkv"),"siblings exposed through combined source");
        combined.close();check(siblings.open("browse/root/1",null,false).status==404,"stopping combined share invalidates playlist");
        FolderShareSource asf=new FolderShareSource(root,new FolderShareSource.Provider(){
            public FolderShareSource.Listing list(FolderShareSource.Entry e,int page){return new FolderShareSource.Listing(Collections.singletonList(new FolderShareSource.Entry("private:/movie","Movie.WMV",false,100)),false);}
            public LanMediaServer.Source file(FolderShareSource.Entry e){return new LanMediaServer.Source(){
                public LanMediaServer.Reply open(String r,String range,boolean head){return new LanMediaServer.Reply(200,"text/plain",0,null,false,null,null);}
                public boolean seek(double value){return value==12;}
            };}
        },template);
        asf.setCompatibilityTemplate("<html><head></head><body><!--DIRECTORY_LINK--><h1>__TITLE__</h1><video id=\"video\"></video><div>__DIRECTORY__/__CURRENT__</div></body></html>");
        asf.setBasePath("/s/scoped/");
        String wmv=id(body(asf.open("browse/root/1",null,false)),"Movie.WMV");
        String asfPage=body(asf.open("watch/"+wmv,null,false));
        check(asfPage.contains("data-scope=\"files/"+wmv+"/\"") && asfPage.contains("<base href=\"/s/scoped/\">"),"WMV player scopes HLS and controls without exposing provider path");
        check(asfPage.contains("#root") && asfPage.contains("root/"+wmv),"WMV retains return navigation and sibling playlist");
        asf.open("files/"+wmv+"/status",null,true).close();
        check(asf.control("files/"+wmv+"/seek",12,false),"WMV seek dispatches only to registered file");
        check(!asf.control("files/"+"a".repeat(32)+"/seek",12,false) && !asf.control("files/"+wmv+"/seek",-1,false),"unknown capability and invalid position cannot control conversion");
        LanMediaServer scopedServer=new LanMediaServer(asf,n->new byte[0],s->true,k->{});
        scopedServer.start();
        try {
            String scopedBase="http://127.0.0.1:"+scopedServer.port()+scopedServer.path(), resource="files/"+wmv+"/";
            check(LanMediaServerTest.get(scopedBase+resource+"status","GET",null).status==200,"HTTP scoped WMV status permitted");
            LanMediaServerTest.Result hls=LanMediaServerTest.get(scopedBase+resource+"h/abcdef012345/index.m3u8","GET",null);
            check(hls.status==200 && !hls.headers.containsKey("Content-Disposition"),"HLS is served inline, not as original WMV attachment");
            check(LanMediaServerTest.get(scopedBase+resource+"h/abcdef012345/seg-2.ts","GET",null).status==200,"HTTP scoped HLS segment permitted");
            check(LanMediaServerTest.get(scopedBase+resource+"h/abcdef012345/../private","GET",null).status==404,"scoped HLS path traversal rejected");
            check(control(scopedServer,resource+"seek",null)==403,"scoped seek requires same origin");
            check(control(scopedServer,resource+"seek","http://other.example")==403,"foreign origin cannot seek WMV");
            check(control(scopedServer,resource+"seek","http://127.0.0.1:"+scopedServer.port())==200,"same-origin scoped seek accepted");
            check(control(scopedServer,"files/"+"a".repeat(32)+"/seek","http://127.0.0.1:"+scopedServer.port())==409,"unknown WMV ID cannot control another stream");
        } finally { scopedServer.close(); }
        System.out.println("Folder sharing: "+checks+" checks passed");
    }
}
