package io.xlist.share;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.regex.*;

/** Read-only DVD main-title view. Metadata and movie bytes use bounded HTTP ranges;
 * no filesystem mount, full download, disc VM or decryption is involved. */
public final class DvdIsoSource implements LanMediaServer.Source {
    private static final int BLOCK=2048, MAX_META=32*1024*1024;
    private final LanMediaServer.Source raw;
    private final boolean allowPartial;
    private long missingBytes;
    public static final class IncompleteException extends IOException {
        IncompleteException(long needed,long available){super("DVD ISO 主影片内容不完整：需要读取到 "+needed+" 字节，当前来源仅提供 "+available+" 字节。可选择播放已存在部分，缺失的末尾无法恢复。");}
    }
    private volatile boolean closed;
    private List<Extent> movie;
    private long length, imageLength=-1;
    private int metadataBytes, requests;
    private final Set<LanMediaServer.Reply> active=java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final class Extent {
        final long offset,length;
        Extent(long offset,long length){this.offset=offset;this.length=length;}
    }
    private static final class Entry {
        final String name; final boolean directory; final List<Extent> extents; final long length;
        Entry(String name,boolean directory,List<Extent> extents,long length){this.name=name;this.directory=directory;this.extents=extents;this.length=length;}
    }
    public DvdIsoSource(LanMediaServer.Source raw){this(raw,false);}
    public DvdIsoSource(LanMediaServer.Source raw,boolean allowPartial){this.raw=raw;this.allowPartial=allowPartial;}
    public long missingBytes(){return missingBytes;}
    private static IOException invalid(){return new IOException("DVD ISO 结构无效、损坏或暂不支持此镜像");}
    private static void check(boolean ok)throws IOException{if(!ok)throw invalid();}
    private static long number(byte[] b,int at,int size,boolean little)throws IOException{
        check(at>=0 && size>0 && at<=b.length-size);long n=0;
        for(int i=0;i<size;i++) n=(n<<8)|(b[at+(little?size-1-i:i)]&255L);
        check(n>=0);return n;
    }
    private static int u16(byte[] b,int at)throws IOException{return (int)number(b,at,2,true);}
    private static long u32(byte[] b,int at)throws IOException{return number(b,at,4,true);}
    private static int be16(byte[] b,int at)throws IOException{return (int)number(b,at,2,false);}
    private static long be32(byte[] b,int at)throws IOException{return number(b,at,4,false);}
    private static String ascii(byte[] b,int at,int n)throws IOException{check(at>=0&&n>=0&&at<=b.length-n);return new String(b,at,n,StandardCharsets.US_ASCII);}
    private void bounds(long offset,long count)throws IOException{
        check(offset>=0&&count>=0&&offset<=Long.MAX_VALUE-count);
        if(imageLength>=0)check(offset+count<=imageLength);
        if(closed)throw new IOException("DVD ISO 播放已关闭");
    }
    private LanMediaServer.Reply range(long offset,long count)throws IOException{
        bounds(offset,count);check(count>0);
        LanMediaServer.Reply reply=raw.open("media","bytes="+offset+"-"+(offset+count-1),false);
        Matcher m=Pattern.compile("bytes ([0-9]+)-([0-9]+)/([0-9]+)").matcher(reply.contentRange==null?"":reply.contentRange);
        boolean valid=reply.status==206&&reply.body!=null&&m.matches();
        if(valid){
            try {
                long start=Long.parseLong(m.group(1)),end=Long.parseLong(m.group(2)),total=Long.parseLong(m.group(3));
                valid=start==offset&&end==offset+count-1&&total>end&&(imageLength<0||imageLength==total);
                if(valid)imageLength=total;
            }catch(NumberFormatException e){valid=false;}
        }
        if(!valid){reply.close();throw new IOException("ISO 播放需要服务器支持完整的 HTTP Range 分段读取，请检查源链接或代理");}
        active.add(reply);if(closed){release(reply);throw new IOException("DVD ISO 播放已关闭");}return reply;
    }
    private void release(LanMediaServer.Reply reply)throws IOException{active.remove(reply);reply.close();}
    private byte[] read(long offset,int count)throws IOException{
        check(count>=0&&count<=8*1024*1024&&metadataBytes<=MAX_META-count&&++requests<=4096);
        metadataBytes+=count;if(count==0)return new byte[0];
        LanMediaServer.Reply reply=range(offset,count);
        try {byte[] b=new byte[count];int done=0;while(done<count){int n=reply.body.read(b,done,count-done);if(n<0)throw new EOFException("ISO 元数据读取中断");done+=n;}return b;}
        finally {release(reply);}
    }
    private byte[] data(Entry e,int max)throws IOException{
        check(e.length<=max&&e.length<=Integer.MAX_VALUE);ByteArrayOutputStream out=new ByteArrayOutputStream((int)e.length);
        for(Extent part:e.extents)out.write(read(part.offset,(int)part.length));
        check(out.size()==e.length);return out.toByteArray();
    }
    private Entry isoEntry(byte[] bytes,int at)throws IOException{
        int n=bytes[at]&255;check(n>=34&&at<=bytes.length-n);int chars=bytes[at+32]&255;check(chars<=n-33);
        check(bytes[at+26]==0&&bytes[at+27]==0&&(bytes[at+25]&0x80)==0);
        // Directory metadata may describe unused backup files beyond a truncated
        // source. Validate actual extents only when reading/selecting a title.
        long start=u32(bytes,at+2)*BLOCK,size=u32(bytes,at+10);
        check(start>=0&&size>=0&&start<=Long.MAX_VALUE-size);
        String name=ascii(bytes,at+33,chars).replaceFirst(";[0-9]+$","").toUpperCase(Locale.US);
        return new Entry(name,(bytes[at+25]&2)!=0,Collections.singletonList(new Extent(start,size)),size);
    }
    private List<Entry> isoList(Entry entry)throws IOException{
        check(entry.directory);byte[] bytes=data(entry,4*1024*1024);List<Entry> result=new ArrayList<>();
        for(int at=0;at<bytes.length;){int n=bytes[at]&255;if(n==0){at=(at/BLOCK+1)*BLOCK;continue;}check(at+n<=bytes.length&&n>=34);Entry child=isoEntry(bytes,at);if(!child.name.equals("\0")&&!child.name.equals("\1"))result.add(child);check(result.size()<=20000);at+=n;}
        return result;
    }
    private List<Entry> isoFiles()throws IOException{
        for(int sector=16;sector<48;sector++){
            byte[] pvd=read((long)sector*BLOCK,BLOCK);
            if(!ascii(pvd,1,5).equals("CD001"))return null;
            if((pvd[0]&255)==255)return null;
            if(pvd[0]==1){check(u16(pvd,128)==BLOCK);List<Entry> root=isoList(isoEntry(pvd,156));
                Entry video=find(root,"VIDEO_TS");if(video!=null&&video.directory)return isoList(video);
                return null;}
        }return null;
    }
    private static Entry find(List<Entry> rows,String name){for(Entry e:rows)if(e.name.equals(name))return e;return null;}

    // UDF 1.02 physical partitions used by DVD-Video (also accepts bridge discs).
    private final Map<Integer,Long> partitions=new HashMap<>();
    private final List<Integer> partitionMaps=new ArrayList<>();
    private long udfOffset(int partition,long block)throws IOException{
        check(partition>=0&&partition<partitionMaps.size());Long start=partitions.get(partitionMaps.get(partition));check(start!=null);
        long offset=(start+block)*BLOCK;bounds(offset,BLOCK);return offset;
    }
    private Entry udfEntry(byte[] ad,int at,String name)throws IOException{
        long offset=udfOffset(u16(ad,at+8),u32(ad,at+4));byte[] fe=read(offset,BLOCK);
        check(u16(fe,0)==261);int allocation=u16(fe,34)&7;long size=number(fe,56,8,true);
        long ea=u32(fe,168),adLength=u32(fe,172);check(ea<=BLOCK-176&&adLength<=BLOCK-176-ea);
        int p=176+(int)ea,end=p+(int)adLength;List<Extent> extents=new ArrayList<>();
        check(allocation==0||allocation==1||allocation==3);
        if(allocation==3){check(size<=adLength);extents.add(new Extent(offset+p,size));}
        else {
            int step=allocation==0?8:16;check(adLength%step==0);long remaining=size;
            for(;p<end&&remaining>0;p+=step){long count=u32(fe,p);check((count>>>30)==0);count=Math.min(count,remaining);
                long start=udfOffset(allocation==0?u16(ad,at+8):u16(fe,p+8),u32(fe,p+4));
                extents.add(new Extent(start,count));remaining-=count;}
            check(remaining==0);
        }
        return new Entry(name,(fe[27]&255)==4,extents,size);
    }
    private List<Entry> udfList(Entry entry)throws IOException{
        check(entry.directory);byte[] bytes=data(entry,4*1024*1024);List<Entry> rows=new ArrayList<>();
        for(int p=0;p<bytes.length;){
            check(p<=bytes.length-38&&u16(bytes,p)==257);int chars=bytes[p+19]&255,impl=u16(bytes,p+36),n=(38+impl+chars+3)&~3;check(n>0&&p<=bytes.length-n);
            if((bytes[p+18]&12)==0&&chars>0){
                int nameAt=p+38+impl,compression=bytes[nameAt]&255;check(compression==8||compression==16);
                String name=new String(bytes,nameAt+1,chars-1,compression==8?StandardCharsets.ISO_8859_1:StandardCharsets.UTF_16BE).toUpperCase(Locale.US);
                rows.add(udfEntry(bytes,p+20,name));check(rows.size()<=20000);
            }p+=n;
        }return rows;
    }
    private List<Entry> udfFiles()throws IOException{
        byte[] anchor=read(256L*BLOCK,BLOCK);check(u16(anchor,0)==2);
        long seqLength=u32(anchor,16),seq=u32(anchor,20);check(seqLength<=1024*1024&&seqLength>=BLOCK);
        byte[] logical=null;
        for(int i=0;i<seqLength/BLOCK;i++){
            byte[] descriptor=read((seq+i)*BLOCK,BLOCK);int type=u16(descriptor,0);
            if(type==8)break;
            if(type==5)partitions.put(u16(descriptor,22),u32(descriptor,188));
            if(type==6)logical=descriptor;
        }
        check(logical!=null&&u32(logical,212)==BLOCK);
        long mapSize=u32(logical,264),maps=u32(logical,268);check(maps>0&&maps<=16&&mapSize<=BLOCK-440);
        int p=440;for(int i=0;i<maps;i++){check(p<=BLOCK-6&&logical[p]==1&&logical[p+1]==6);partitionMaps.add(u16(logical,p+4));p+=6;}
        byte[] fsd=read(udfOffset(u16(logical,256),u32(logical,252)),BLOCK);check(u16(fsd,0)==256);
        Entry root=udfEntry(fsd,400,"ROOT");Entry video=find(udfList(root),"VIDEO_TS");
        check(video!=null&&video.directory);return udfList(video);
    }
    private static int bcd(int n)throws IOException{check((n&15)<10&&(n>>4)<10);return(n>>4)*10+(n&15);}
    public synchronized void prepare()throws IOException{
        check(!closed);if(movie!=null)return;
        List<Entry> files=isoFiles();if(files==null)files=udfFiles();
        List<Extent> selected=null;long best=-1;
        for(Entry ifo:files){
            if(!ifo.name.matches("VTS_[0-9]{2}_0\\.IFO")||ifo.directory)continue;
            byte[] bytes=data(ifo,8*1024*1024);check(ascii(bytes,0,12).equals("DVDVIDEO-VTS"));
            long tableSector=be32(bytes,204);check(tableSector>0&&tableSector<=bytes.length/BLOCK);
            int table=(int)tableSector*BLOCK,count=be16(bytes,table);long last=be32(bytes,table+4);check(count>0&&count<=1000&&last<bytes.length-table&&8L+count*8<=last+1);
            List<Extent> vobs=new ArrayList<>();long vobLength=0;
            for(int part=1;part<=9;part++){Entry vob=find(files,ifo.name.substring(0,7)+part+".VOB");if(vob==null)break;check(!vob.directory);vobs.addAll(vob.extents);vobLength+=vob.length;}
            if(vobs.isEmpty())continue;
            for(int pgc=0;pgc<count;pgc++){
                long relative=be32(bytes,table+8+pgc*8+4);check(relative>=8L+count*8&&relative<=last-235);
                int start=table+(int)relative,cells=bytes[start+3]&255,cellTable=be16(bytes,start+232);if(cells==0)continue;
                check(cellTable>=236&&(long)start+cellTable+cells*24<=table+last+1);
                long duration=bcd(bytes[start+4]&255)*3600L+bcd(bytes[start+5]&255)*60L+bcd(bytes[start+6]&255);
                List<Extent> parts=new ArrayList<>();
                for(int cell=0;cell<cells;cell++){
                    int at=start+cellTable+cell*24,flags=bytes[at]&255;
                    // Angle blocks with interleaved sectors need a disc navigation engine.
                    if((flags&0x30)!=0||(flags&4)!=0)throw new IOException("此 DVD ISO 使用多角度交错结构，暂不支持直接播放");
                    long first=be32(bytes,at+8)*BLOCK,end=(be32(bytes,at+20)+1)*BLOCK;
                    check(first<end&&end<=vobLength);slice(vobs,first,end-first,parts);
                }
                if(duration>best){best=duration;selected=parts;}
            }
        }
        if(selected==null||selected.isEmpty())throw new IOException("未找到标准 DVD 主影片；数据 ISO、蓝光及加密镜像暂不支持");
        long selectedLength=0,expectedLength=0;
        for(Extent e:selected)expectedLength+=e.length;
        List<Extent> readable=new ArrayList<>();
        for(Extent e:selected){
            if(imageLength>=0&&e.offset+e.length>imageLength){
                if(!allowPartial)throw new IncompleteException(e.offset+e.length,imageLength);
                // Expose only a continuous prefix in PGC order. Do not jump over
                // missing cells, synthesize bytes or read incomplete DVD sectors.
                long count=Math.max(0,imageLength-e.offset)/BLOCK*BLOCK;
                if(count>0){readable.add(new Extent(e.offset,count));selectedLength+=count;}
                break;
            }
            bounds(e.offset,e.length);readable.add(e);selectedLength+=e.length;
        }
        if(selectedLength==0)throw new IOException("DVD ISO 主影片开头没有可读取的完整片段，无法播放");
        missingBytes=expectedLength-selectedLength;length=selectedLength;movie=readable;
    }
    private static void slice(List<Extent> input,long start,long count,List<Extent> output)throws IOException{
        for(Extent e:input){if(start>=e.length){start-=e.length;continue;}long n=Math.min(count,e.length-start);if(n>0)output.add(new Extent(e.offset+start,n));count-=n;start=0;if(count==0)return;}
        check(count==0);
    }
    public LanMediaServer.Reply open(String resource,String requested,boolean head)throws IOException{
        if(!resource.equals("media"))return new LanMediaServer.Reply(404,"text/plain",0,null,false,null,null);
        prepare();long[] range;
        try{range=LanMediaServer.range(requested,length);}catch(IOException invalid){return new LanMediaServer.Reply(416,"video/mpeg",0,"bytes */"+length,true,null,null);}
        List<Extent> parts=new ArrayList<>();slice(movie,range[0],range[1],parts);
        InputStream stream=head?null:new InputStream(){
            int index=0;long remaining=0;LanMediaServer.Reply reply;boolean done;
            public int read()throws IOException{byte[] one=new byte[1];return read(one,0,1)<0?-1:one[0]&255;}
            public int read(byte[] b,int off,int n)throws IOException{
                if(n==0)return 0;if(done||closed)throw new IOException("DVD ISO 播放已关闭");
                while(remaining==0){if(reply!=null){release(reply);reply=null;}if(index>=parts.size())return -1;Extent part=parts.get(index++);reply=range(part.offset,part.length);remaining=part.length;}
                int got=reply.body.read(b,off,(int)Math.min(n,remaining));if(got<0)throw new EOFException("DVD 影片读取中断");remaining-=got;return got;
            }
            public void close()throws IOException{done=true;if(reply!=null){release(reply);reply=null;}}
        };
        return new LanMediaServer.Reply(requested==null?200:206,"video/mpeg",range[1],requested==null?null:"bytes "+range[0]+"-"+(range[0]+range[1]-1)+"/"+length,true,stream,null);
    }
    public void close(){closed=true;for(LanMediaServer.Reply r:active)try{release(r);}catch(IOException ignored){}raw.close();}
}
