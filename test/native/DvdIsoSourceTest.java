import io.xlist.share.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

public class DvdIsoSourceTest {
    static int checks;
    static void check(boolean ok,String text){if(!ok)throw new AssertionError(text);checks++;}
    static void put(byte[] b,int at,long n,int size,boolean le){for(int i=0;i<size;i++){b[at+(le?i:size-1-i)]=(byte)n;n>>>=8;}}
    static void text(byte[] b,int at,String s){byte[] a=s.getBytes(StandardCharsets.US_ASCII);System.arraycopy(a,0,b,at,a.length);}
    static int record(byte[] b,int at,int sector,int size,boolean dir,String name){int n=33+name.length();if((n&1)!=0)n++;b[at]=(byte)n;put(b,at+2,sector,4,true);put(b,at+6,sector,4,false);put(b,at+10,size,4,true);put(b,at+14,size,4,false);b[at+25]=(byte)(dir?2:0);b[at+32]=(byte)name.length();text(b,at+33,name);return n;}
    static byte[] ifo(){
        byte[] b=new byte[4096];text(b,0,"DVDVIDEO-VTS");put(b,204,1,4,false);
        put(b,2048,2,2,false);put(b,2052,2047,4,false);
        put(b,2060,24,4,false);put(b,2068,320,4,false);
        pgc(b,2072,1,new int[][]{{0,0}});pgc(b,2368,120,new int[][]{{2,2},{0,1}});return b;
    }
    static void pgc(byte[] b,int at,int seconds,int[][] cells){b[at+2]=1;b[at+3]=(byte)cells.length;b[at+5]=(byte)((seconds/60/10)*16+seconds/60%10);b[at+6]=(byte)((seconds%60/10)*16+seconds%10);put(b,at+232,236,2,false);
        for(int i=0;i<cells.length;i++){int p=at+236+i*24;put(b,p+8,cells[i][0],4,false);put(b,p+20,cells[i][1],4,false);}}
    static byte[] iso(){byte[] b=new byte[512*2048];int p=16*2048;b[p]=1;text(b,p+1,"CD001");b[p+6]=1;put(b,p+128,2048,2,true);record(b,p+156,20,2048,true,"\0");record(b,20*2048,21,2048,true,"VIDEO_TS");
        p=21*2048;p+=record(b,p,22,4096,false,"VTS_01_0.IFO;1");p+=record(b,p,30,4096,false,"VTS_01_1.VOB;1");record(b,p,40,2048,false,"VTS_01_2.VOB;1");System.arraycopy(ifo(),0,b,22*2048,4096);
        Arrays.fill(b,30*2048,31*2048,(byte)11);Arrays.fill(b,31*2048,32*2048,(byte)22);Arrays.fill(b,40*2048,41*2048,(byte)33);return b;}
    static void fe(byte[] b,int sector,int type,int data,int size){int p=sector*2048;put(b,p,261,2,true);b[p+27]=(byte)type;put(b,p+56,size,8,true);put(b,p+172,8,4,true);put(b,p+176,size,4,true);put(b,p+180,data-300,4,true);}
    static int fid(byte[] b,int p,String name,int fe){int n=(39+name.length()+3)&~3;put(b,p,257,2,true);b[p+19]=(byte)(name.length()+1);put(b,p+20,2048,4,true);put(b,p+24,fe-300,4,true);b[p+38]=8;text(b,p+39,name);return n;}
    static byte[] udf(){byte[] b=new byte[512*2048];int a=256*2048;put(b,a,2,2,true);put(b,a+16,3*2048,4,true);put(b,a+20,257,4,true);
        int p=257*2048;put(b,p,5,2,true);put(b,p+188,300,4,true);
        p=258*2048;put(b,p,6,2,true);put(b,p+212,2048,4,true);put(b,p+248,2048,4,true);put(b,p+264,6,4,true);put(b,p+268,1,4,true);b[p+440]=1;b[p+441]=6;
        put(b,259*2048,8,2,true);p=300*2048;put(b,p,256,2,true);put(b,p+400,2048,4,true);put(b,p+404,1,4,true);
        int rootSize=fid(b,302*2048,"VIDEO_TS",303);fe(b,301,4,302,rootSize);
        p=304*2048;p+=fid(b,p,"VTS_01_0.IFO",305);p+=fid(b,p,"VTS_01_1.VOB",308);fe(b,303,4,304,p-304*2048);fe(b,305,5,306,4096);fe(b,308,5,309,3*2048);
        System.arraycopy(ifo(),0,b,306*2048,4096);Arrays.fill(b,309*2048,310*2048,(byte)11);Arrays.fill(b,310*2048,311*2048,(byte)22);Arrays.fill(b,311*2048,312*2048,(byte)33);return b;}
    static final class Raw implements LanMediaServer.Source {
        byte[] b;int bytes,opens;boolean ignoresRange,closed;Raw(byte[] b){this.b=b;}
        public LanMediaServer.Reply open(String resource,String range,boolean head)throws IOException{opens++;long[] part=LanMediaServer.range(range,b.length);int start=(int)part[0],count=(int)part[1];bytes+=count;
            return new LanMediaServer.Reply(ignoresRange?200:206,"application/octet-stream",count,"bytes "+start+"-"+(start+count-1)+"/"+b.length,true,new ByteArrayInputStream(b,start,count),null);}
        public void close(){closed=true;}
    }
    static byte[] body(LanMediaServer.Reply r)throws Exception{try(LanMediaServer.Reply owned=r){return r.body==null?new byte[0]:r.body.readAllBytes();}}
    static void scenario(byte[] image,String format)throws Exception{
        Raw raw=new Raw(image);DvdIsoSource dvd=new DvdIsoSource(raw);dvd.prepare();int meta=raw.bytes;
        check(meta<64*1024,format+" reads metadata without downloading ISO");
        LanMediaServer.Reply head=dvd.open("media",null,true);check(head.length==6144&&head.body==null,format+" main-title HEAD length");check(raw.bytes==meta,format+" cached metadata");head.close();
        byte[] b=body(dvd.open("media",null,false));check(b.length==6144&&b[0]==33&&b[2048]==11&&b[4096]==22,format+" longest PGC, cell order and split VOBs");
        LanMediaServer.Reply part=dvd.open("media","bytes=2040-2055",false);check(part.status==206&&part.contentRange.equals("bytes 2040-2055/6144"),format+" logical byte range");
        b=body(part);check(b.length==16&&b[0]==33&&b[15]==11,format+" range crosses physical extent");
        b=body(dvd.open("media","bytes=-16",false));check(b.length==16&&b[0]==22,format+" suffix seek");
        check(dvd.open("media","bytes=6144-",false).status==416,format+" out-of-bounds range");
        check(dvd.open("private",null,false).status==404,format+" no arbitrary image path");
        dvd.close();check(raw.closed,format+" closes underlying source");
        boolean denied=false;try{dvd.open("media",null,false);}catch(IOException e){denied=true;}check(denied,format+" stopped source denies reads");
    }
    public static void main(String[] args)throws Exception{
        scenario(iso(),"ISO9660");scenario(udf(),"UDF102");
        Raw unsupported=new Raw(iso());unsupported.ignoresRange=true;
        try{new DvdIsoSource(unsupported).prepare();throw new AssertionError("ignored Range accepted");}catch(IOException e){check(e.getMessage().contains("Range"),"non-seekable server explained");}
        byte[] bad=iso();put(bad,22*2048+204,0xffffffffL,4,false);
        try{new DvdIsoSource(new Raw(bad)).prepare();throw new AssertionError("bad table accepted");}catch(IOException e){check(true,"bounded malformed IFO");}
        bad=iso();put(bad,22*2048+2368+236+20,100000,4,false);
        try{new DvdIsoSource(new Raw(bad)).prepare();throw new AssertionError("outside VOB accepted");}catch(IOException e){check(true,"cell range cannot escape VOB");}
        try{new DvdIsoSource(new Raw(new byte[512*2048])).prepare();throw new AssertionError("data ISO accepted");}catch(IOException e){check(true,"non-DVD rejected");}
        bad=iso();int extra=21*2048;while(bad[extra]!=0)extra+=bad[extra]&255;record(bad,extra,800,4096,false,"VTS_01_0.BUP;1");
        DvdIsoSource backup=new DvdIsoSource(new Raw(bad));try{backup.prepare();check(backup.open("media",null,true).length==6144,"unread out-of-bounds backup does not block an intact movie");}finally{backup.close();}
        bad=Arrays.copyOf(iso(),40*2048+1024);
        DvdIsoSource truncated=new DvdIsoSource(new Raw(bad));
        try{truncated.prepare();throw new AssertionError("truncated movie accepted");}catch(IOException e){check(e.getMessage().contains("主影片内容不完整"),"missing movie tail explains truncated source");}
        try{truncated.prepare();throw new AssertionError("failed title cached as playable");}catch(IOException e){check(e.getMessage().contains("主影片内容不完整"),"failed title never cached as valid");}finally{truncated.close();}
        byte[] linear=iso();pgc(linear,22*2048+2368,120,new int[][]{{0,1},{2,2}});
        Raw partialRaw=new Raw(Arrays.copyOf(linear,40*2048+1024));
        DvdIsoSource partial=new DvdIsoSource(partialRaw,true);partial.prepare();
        check(partial.missingBytes()==2048,"partial mode accounts for missing data and discards incomplete sector");
        LanMediaServer.Reply partialHead=partial.open("media",null,true);
        check(partialHead.length==4096,"only continuous available prefix exposed to player");partialHead.close();
        byte[] partialBytes=body(partial.open("media",null,false));
        check(partialBytes.length==4096&&partialBytes[0]==11&&partialBytes[4095]==22,"partial bytes are original, no padding or skipped cells");
        int requests=partialRaw.opens;
        LanMediaServer.Reply tail=partial.open("media","bytes=4090-4200",false);
        check(tail.status==206&&tail.length==6&&tail.contentRange.equals("bytes 4090-4095/4096"),"range clips against actual playable end");
        check(body(tail).length==6,"readable tail terminates cleanly");
        check(partial.open("media","bytes=4096-",false).status==416,"seeking missing tail is rejected without source I/O");
        check(partialRaw.opens==requests+1,"out-of-range seek does not reopen raw image");partial.close();
        DvdIsoSource missingStart=new DvdIsoSource(new Raw(Arrays.copyOf(iso(),40*2048+1024)),true);
        try{missingStart.prepare();throw new AssertionError("skipped unavailable first cell");}catch(IOException e){check(e.getMessage().contains("开头"),"unavailable first cell cannot be skipped to later data");}finally{missingStart.close();}
        DvdIsoSource complete=new DvdIsoSource(new Raw(iso()),true);complete.prepare();check(complete.missingBytes()==0&&complete.open("media",null,true).length==6144,"partial permission does not truncate a complete disc");complete.close();
        if(args.length>=2){byte[] image=java.nio.file.Files.readAllBytes(java.nio.file.Path.of(args[0]));DvdIsoSource dvd=new DvdIsoSource(new Raw(image),args.length>=3&&args[2].equals("partial"));try{java.nio.file.Files.write(java.nio.file.Path.of(args[1]),body(dvd.open("media",null,false)));System.out.println("Missing movie bytes: "+dvd.missingBytes());}finally{dvd.close();}}
        System.out.println("DVD ISO: "+checks+" checks passed");
    }
}
