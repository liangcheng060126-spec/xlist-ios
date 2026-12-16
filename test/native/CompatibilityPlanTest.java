import io.xlist.share.CompatibilityPlan;
import io.xlist.share.ProbeOutput;
import io.xlist.share.BrowserMediaSource;
import io.xlist.share.CompatibilityPlan.Mode;
import io.xlist.share.LanMediaServer;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicBoolean;
public class CompatibilityPlanTest {
  static int count;
  static void check(boolean value){if(!value)throw new AssertionError("Compatibility check "+count);count++;}
  static String request(LanMediaServer server,String path,String origin)throws Exception {
    try(Socket socket=new Socket("127.0.0.1",server.port())) {
      socket.setSoTimeout(2000);
      String host="127.0.0.1:"+server.port();
      String message="POST "+server.path()+path+" HTTP/1.1\r\nHost: "+host+"\r\n"+(origin==null?"":"Origin: "+origin+"\r\n")+"Content-Length: 0\r\n\r\n";
      socket.getOutputStream().write(message.getBytes(StandardCharsets.US_ASCII));
      return new String(socket.getInputStream().readAllBytes(),StandardCharsets.UTF_8);
    }
  }
  public static void main(String[] args)throws Exception {
    String json="{\n\"streams\":[{\"codec_name\":\"h264\",\"tag\":\"brace } and \\\" quote\"}]}";
    check(ProbeOutput.json("[matroska] File ended prematurely\n"+json+"\nwarning after JSON").equals(json));
    check(ProbeOutput.json(json).equals(json));
    check(ProbeOutput.failure("File ended prematurely").equals("source_eof"));
    check(ProbeOutput.failure("Connection timed out").equals("source_timeout"));
    boolean incomplete=false;try{ProbeOutput.json("warning\n{\"streams\":");}catch(IllegalArgumentException e){incomplete=true;}check(incomplete);
    check(CompatibilityPlan.choose("mov,mp4","h264","aac","yuv420p",1280,720,3000000)==Mode.ORIGINAL);
    check(CompatibilityPlan.choose("avi","h264","aac","yuv420p",1280,720,3000000)==Mode.REMUX);
    check(CompatibilityPlan.choose("matroska","h264","ac3","yuv420p",1280,720,3000000)==Mode.AUDIO);
    check(CompatibilityPlan.choose("asf","wmv3","wmav2","yuv420p",1280,720,3000000)==Mode.VIDEO);
    check(CompatibilityPlan.choose("mp4","h264","aac","yuv420p10le",1280,720,3000000)==Mode.VIDEO);
    check(CompatibilityPlan.choose("mp4","h264","aac","yuv420p",3840,2160,20000000)==Mode.VIDEO);
    String cmd=String.join(" ",CompatibilityPlan.arguments("http://127.0.0.1/token/original","/cache/own",Mode.VIDEO,123.5));
    check(cmd.contains("-ss 123.500 -i http://127.0.0.1/token/original"));
    check(cmd.contains("libx264")&&cmd.contains("-c:a aac")&&cmd.contains("-threads 2"));
    check(cmd.contains("-hls_list_size 24")&&cmd.contains("delete_segments"));
    String sequential=String.join(" ",CompatibilityPlan.arguments("input","cache",Mode.REMUX,55,true));
    check(sequential.contains("-seekable 0"));
    check(sequential.indexOf("-ss 55.000")<sequential.indexOf("-i input"));
    check(sequential.indexOf("-ss 0")>sequential.indexOf("-i input"));
    check(Arrays.asList(CompatibilityPlan.arguments("input","cache",Mode.REMUX,0)).contains("copy"));
    AtomicBoolean closed=new AtomicBoolean(),seeked=new AtomicBoolean();
    LanMediaServer.Source source=new LanMediaServer.Source(){
      public LanMediaServer.Reply open(String r,String range,boolean head){return new LanMediaServer.Reply(404,"text/plain",0,null,false,null,null);}
      public boolean seek(double s){seeked.set(true);return Double.isFinite(s)&&s<100;}
      public boolean forceVideo(double s){return s==20;}
      public void close(){closed.set(true);}
    };
    try(LanMediaServer server=new LanMediaServer(source,n->new byte[0],s->true,k->{})) {
      server.start();String origin="http://127.0.0.1:"+server.port();
      check(request(server,"seek?time=20",null).startsWith("HTTP/1.1 403"));check(!seeked.get());
      check(request(server,"seek?time=20","http://unrelated.example").startsWith("HTTP/1.1 403"));
      check(request(server,"seek?time=20",origin).startsWith("HTTP/1.1 200"));check(seeked.get());
      check(request(server,"seek?time=100",origin).startsWith("HTTP/1.1 409"));
      check(request(server,"seek?time=-1",origin).startsWith("HTTP/1.1 400"));
      check(request(server,"force?time=20",null).startsWith("HTTP/1.1 403"));
      check(request(server,"force?time=20",origin).startsWith("HTTP/1.1 200"));
      check(request(server,"force?time=25",origin).startsWith("HTTP/1.1 409"));
    }
    long closeDeadline=System.nanoTime()+java.util.concurrent.TimeUnit.SECONDS.toNanos(2);
    while(!closed.get()&&System.nanoTime()<closeDeadline) Thread.sleep(5);
    check(closed.get());
    AtomicBoolean forwarded=new AtomicBoolean(),rawClosed=new AtomicBoolean();
    BrowserMediaSource direct=new BrowserMediaSource(new LanMediaServer.Source(){
      public LanMediaServer.Reply open(String resource,String range,boolean head){forwarded.set(resource.equals("media")&&"bytes=10-20".equals(range)&&head);return new LanMediaServer.Reply(206,"video/x-matroska",11,"bytes 10-20/100",true,null,null);}
      public void close(){rawClosed.set(true);}
    });
    check(direct.status().contains("\"mode\":\"browser\""));
    check(!direct.forceVideo(0));check(!direct.seek(10));
    check(direct.open("original","bytes=10-20",true).length==11);check(forwarded.get());
    direct.close();check(rawClosed.get());
    byte[] wasm=new byte[]{0,97,115,109,1,0,0,0};
    try(LanMediaServer server=new LanMediaServer(source,n->{if(n.equals("player/decoder.wasm"))return wasm;throw new java.io.FileNotFoundException();},s->true,k->{})){
      server.start();String root="http://127.0.0.1:"+server.port()+server.path();
      java.net.HttpURLConnection c=(java.net.HttpURLConnection)new java.net.URL(root+"player/decoder.wasm").openConnection();
      check(c.getResponseCode()==200);check(c.getContentType().equals("application/wasm"));
      check(c.getHeaderField("Cache-Control").contains("max-age"));
      check(Arrays.equals(c.getInputStream().readAllBytes(),wasm));c.disconnect();
      c=(java.net.HttpURLConnection)new java.net.URL(root+"player/../secret").openConnection();check(c.getResponseCode()==404);c.disconnect();
      c=(java.net.HttpURLConnection)new java.net.URL(root+"player/missing.js").openConnection();check(c.getResponseCode()==404);c.disconnect();
    }
    System.out.println("Compatibility checks passed: "+count);
  }
}
