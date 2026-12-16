import io.xlist.share.*;
import java.io.*;
import java.util.*;
public class ThumbnailSourceTest {
 static int checks;
 static void check(boolean ok,String message){if(!ok)throw new AssertionError(message);checks++;}
 static class Raw implements LanMediaServer.Source {
  int opens,bytes,closes;boolean closed;String range,base;
  byte[] payload=new byte[64];Raw(){for(int i=0;i<payload.length;i++)payload[i]=(byte)i;}
  public void setBasePath(String path){base=path;}
  public LanMediaServer.Reply open(String resource,String range,boolean head)throws IOException {
   this.range=range;opens++;long[] part=LanMediaServer.range(range,payload.length);
   InputStream body=head?null:new ByteArrayInputStream(payload,(int)part[0],(int)part[1]){
    public synchronized int read(byte[] b,int off,int n){int got=super.read(b,off,n);if(got>0)bytes+=got;return got;}};
   return new LanMediaServer.Reply(range==null?200:206,"video/x-msvideo",part[1],range==null?null:"bytes "+part[0]+"-"+(part[0]+part[1]-1)+"/64",true,body,()->closes++);
  }
  public void close(){closed=true;}
 }
 public static void main(String[] args)throws Exception {
  Raw raw=new Raw();ThumbnailSource limited=new ThumbnailSource(raw,10);
  limited.setBasePath("/s/thumbnail/");check(raw.base.equals("/s/thumbnail/"),"playlist paths stay scoped");
  try(LanMediaServer.Reply head=limited.open("media",null,true)){check(head.body==null&&head.length==64,"HEAD uses metadata without spending frame budget");}
  byte[] buffer=new byte[64];
  try(LanMediaServer.Reply first=limited.open("media","bytes=8-11",false)){
   check(first.status==206&&first.length==4&&first.contentRange.equals("bytes 8-11/64"),"range and MIME metadata preserved");
   check(first.body.read(buffer)==4&&buffer[0]==8&&buffer[3]==11,"original frame bytes preserved");
   check(first.body.read(buffer)==-1,"normal source EOF is clean");
  }
  try(LanMediaServer.Reply second=limited.open("media",null,false)){
   check(second.body.read(buffer)==6,"all requests share remaining budget");
   try{second.body.read(buffer);throw new AssertionError("budget bypassed");}catch(IOException expected){checks++;}
  }
  check(raw.bytes==10,"upstream bytes never exceed budget");int opens=raw.opens;
  try{limited.open("media",null,false);throw new AssertionError("exhausted source reopened");}catch(IOException expected){checks++;}
  check(raw.opens==opens,"exhausted frame does not open another network request");
  check(raw.closes==3,"every underlying reply closed");limited.close();check(raw.closed,"cancel closes underlying source");
  Raw skipped=new Raw();ThumbnailSource skip=new ThumbnailSource(skipped,8);
  try(LanMediaServer.Reply reply=skip.open("media",null,false)){
   check(reply.body.skip(5)==5,"skip consumes source budget");
   check(reply.body.read(buffer)==3&&buffer[0]==5,"remaining bytes after skip correct");
   try{reply.body.read();throw new AssertionError("skip bypassed cap");}catch(IOException expected){checks++;}
  }finally{skip.close();}
  System.out.println("Thumbnail source: "+checks+" checks passed");
 }
}
