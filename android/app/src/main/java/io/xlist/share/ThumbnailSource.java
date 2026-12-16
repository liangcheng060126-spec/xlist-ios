package io.xlist.share;

import java.io.*;
import java.util.concurrent.atomic.AtomicLong;

/** Bound total bytes pulled for one cover, including repeated index/seek reads. */
public final class ThumbnailSource implements LanMediaServer.Source {
    private final LanMediaServer.Source raw;
    private final AtomicLong remaining;
    private volatile boolean closed;
    public ThumbnailSource(LanMediaServer.Source raw,long budget){this.raw=raw;remaining=new AtomicLong(budget);}
    public void setBasePath(String path){raw.setBasePath(path);}
    public LanMediaServer.Reply open(String resource,String range,boolean head)throws IOException {
        if(closed||(!head&&remaining.get()<=0))throw new IOException("Thumbnail request closed or budget reached");
        LanMediaServer.Reply original=raw.open(resource,range,head);
        InputStream limited=original.body==null?null:new FilterInputStream(original.body){
            long contentLeft=original.length;
            public int read()throws IOException{byte[] b=new byte[1];return read(b,0,1)<0?-1:b[0]&255;}
            public int read(byte[] b,int off,int count)throws IOException{
                if(count==0)return 0;
                if(contentLeft==0)return -1;
                if(contentLeft>0)count=(int)Math.min(count,contentLeft);
                long reserve;
                while(true){long left=remaining.get();if(closed||left<=0)throw new IOException("Thumbnail byte budget reached");reserve=Math.min(count,left);if(remaining.compareAndSet(left,left-reserve))break;}
                int read=0;
                try{read=in.read(b,off,(int)reserve);if(read<0)contentLeft=0;else if(contentLeft>0)contentLeft-=read;return read;}
                finally{remaining.addAndGet(reserve-Math.max(0,read));}
            }
            public long skip(long count)throws IOException{long done=0;byte[] b=new byte[8192];while(done<count){int n=read(b,0,(int)Math.min(b.length,count-done));if(n<0)break;done+=n;}return done;}
        };
        return new LanMediaServer.Reply(original.status,original.type,original.length,original.contentRange,original.seekable,limited,original);
    }
    public void close(){closed=true;raw.close();}
}
