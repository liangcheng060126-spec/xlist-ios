import io.xlist.share.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;

public class LibraryShareTest {
    static int checks;
    static void check(boolean ok,String name) { if(!ok)throw new AssertionError(name);checks++; }
    static String text(LanMediaServer.Reply r) throws Exception { return FolderShareTest.body(r); }
    public static void main(String[] args) throws Exception {
        AtomicInteger opened=new AtomicInteger(),closed=new AtomicInteger();
        LibraryFolderProvider.Factory factory=()-> {
            opened.incrementAndGet();
            return new FolderShareSource.Provider() {
                public FolderShareSource.Listing list(FolderShareSource.Entry dir,int page) {
                    return new FolderShareSource.Listing(page==1?Arrays.asList(
                        new FolderShareSource.Entry(dir.key+"/1.png","1.png",false,4),
                        new FolderShareSource.Entry(dir.key+"/2.txt","2.txt",false,6),
                        new FolderShareSource.Entry(dir.key+"/3.mp4","3.mp4",false,6)):Collections.emptyList(),false);
                }
                public LanMediaServer.Source file(FolderShareSource.Entry file) {
                    byte[] payload="test-media".getBytes(StandardCharsets.UTF_8);
                    return (resource,range,head)->new LanMediaServer.Reply(200,"text/plain",payload.length,null,false,head?null:new ByteArrayInputStream(payload),null);
                }
                public void close() { closed.incrementAndGet(); }
            };
        };
        LibraryFolderProvider provider=new LibraryFolderProvider(Arrays.asList(
            new LibraryFolderProvider.Mount("servers",new FolderShareSource.Entry("https://private/","Server 1",true,0),factory),
            new LibraryFolderProvider.Mount("local",new FolderShareSource.Entry("content://private/","Local",true,0),factory),
            new LibraryFolderProvider.Mount("favorites",new FolderShareSource.Entry("https://private/","Favorite",true,0),factory)));
        FolderShareSource library=new FolderShareSource(new FolderShareSource.Entry("home","Xlist",true,0),provider,"<head></head><h1>__TITLE__</h1><div data-ext=\"__EXT__\"></div>");
        int port;try(ServerSocket reserved=new ServerSocket(0)){port=reserved.getLocalPort();}
        LanMediaServer server=new LanMediaServer(library,n->"library-shell".getBytes(StandardCharsets.UTF_8),s->true,k->{},"127.0.0.1",port,true);
        String base="http://127.0.0.1:"+port+"/";server.start();
        try {
            check(server.port()==port && server.path().equals("/"),"fixed port with bookmarkable home address");
            check(LanMediaServerTest.get(base,"GET",null).text().equals("library-shell"),"root opens library shell");
            for(String path:Arrays.asList("library.js","seek-bar.js?v=2","browser-ui.css","browser-player.js")) {
                HttpURLConnection asset=(HttpURLConnection)new URL(base+path).openConnection();
                try {
                    check(asset.getResponseCode()==200 && "no-store".equals(asset.getHeaderField("Cache-Control")),
                        "fixed URL loads current app asset: "+path);
                } finally { asset.disconnect(); }
            }
            String home=LanMediaServerTest.get(base+"browse/root/1","GET",null).text();
            String servers=FolderShareTest.id(home,"服务器"),local=FolderShareTest.id(home,"本地文件"),favorites=FolderShareTest.id(home,"收藏");
            check(opened.get()==0,"home requires no upstream login or filesystem scan");
            String remote=text(library.open("browse/"+servers+"/1",null,false));
            String serverId=FolderShareTest.id(remote,"Server 1");
            check(opened.get()==0,"mounts are not eagerly opened");
            String listing=text(library.open("browse/"+serverId+"/1",null,false));
            check(opened.get()==1,"opening a server creates only its provider");
            check(!listing.contains("https:")&&!listing.contains("private"),"provider URLs stay on phone");
            String image=FolderShareTest.id(listing,"1.png"),txt=FolderShareTest.id(listing,"2.txt"),video=FolderShareTest.id(listing,"3.mp4");
            check(listing.contains("\"kind\":\"image\"")&&listing.contains("\"kind\":\"text\""),"image and text previews classified");
            String preview=LanMediaServerTest.get(base+"watch/"+image,"GET",null).text();
            check(preview.contains("data-kind=\"image\"")&&preview.contains("preview.js"),"image preview uses registered file capability");
            check(LanMediaServerTest.get(base+"watch/"+txt,"GET",null).text().contains("data-kind=\"text\""),"text preview uses inert reader");
            check(LanMediaServerTest.get(base+"watch/"+video,"GET",null).text().contains("<base href=\"/\">"),"library player uses root assets");
            check(LanMediaServerTest.get(base+"files/"+video+"/media","GET",null).text().equals("test-media"),"media routes to selected mount");
            List<FolderShareSource.SavedNode> saved=library.snapshot();
            LibraryFolderProvider rebuilt=new LibraryFolderProvider(Arrays.asList(
                new LibraryFolderProvider.Mount("servers",new FolderShareSource.Entry("https://private/","Server 1",true,0),factory),
                new LibraryFolderProvider.Mount("local",new FolderShareSource.Entry("content://private/","Local",true,0),factory),
                new LibraryFolderProvider.Mount("favorites",new FolderShareSource.Entry("https://private/","Favorite",true,0),factory)));
            FolderShareSource restored=new FolderShareSource(new FolderShareSource.Entry("home","Xlist",true,0),rebuilt,"<head></head><h1>__TITLE__</h1>");
            for(FolderShareSource.SavedNode n:saved) {rebuilt.restoreEntry(n.entry);restored.restoreNode(n);}
            check(text(restored.open("files/"+video+"/media",null,false)).equals("test-media"),"restored service accepts original file capability without browsing again");
            check(text(restored.open("watch/"+image,null,false)).contains("preview.js"),"restored image page retains original URL");
            check(text(restored.open("browse/"+serverId+"/1",null,false)).contains("3.mp4"),"restored directory keeps original parent and mount");
            restored.close();
            String locals=text(library.open("browse/"+local+"/1",null,false));
            String localId=FolderShareTest.id(locals,"Local");
            check(text(library.open("browse/"+localId+"/1",null,false)).contains("1.png")&&opened.get()==3,"independent local provider");
            String f=text(library.open("browse/"+favorites+"/1",null,false));
            String favoriteId=FolderShareTest.id(f,"Favorite");
            check(!favoriteId.equals(serverId),"same provider key in favorites has independent capability namespace");
            check(text(library.open("browse/"+favoriteId+"/1",null,false)).contains("1.png"),"favorite mounts open");
            check(LanMediaServerTest.get(base+"browse/"+"a".repeat(32)+"/1","GET",null).status==404,"unknown mount denied");
            check(LanMediaServerTest.get(base+"files/../../private","GET",null).status==404,"path traversal denied");
            boolean occupied=false;
            try { new LanMediaServer(library,n->new byte[0],s->true,k->{},"127.0.0.1",port,true); }
            catch(BindException expected) {occupied=true;}
            check(occupied,"occupied custom port fails instead of silently changing address");
            check(LanMediaServerTest.get(base+"browse/root/1","HEAD",null).body.length==0,"HEAD does not send directory body");
        } finally { server.close(); }
        long closeDeadline=System.nanoTime()+java.util.concurrent.TimeUnit.SECONDS.toNanos(2);
        while(closed.get()!=4&&System.nanoTime()<closeDeadline) Thread.sleep(5);
        check(closed.get()==4,"stop closes every initialized provider");
        boolean stopped=false;try{LanMediaServerTest.get(base,"GET",null);}catch(IOException expected){stopped=true;}
        check(stopped,"stop closes fixed listener");
        LanMediaServer rebound=new LanMediaServer((r,g,h)->new LanMediaServer.Reply(404,"text/plain",0,null,false,null,null),n->new byte[0],s->true,k->{},"127.0.0.1",port,true);
        check(rebound.port()==port,"fixed address can restart on same port");rebound.close();
        System.out.println("Library sharing: "+checks+" checks passed");
    }
}
