import io.xlist.share.LanMediaServer;
import java.io.*;
import java.net.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

/** Reproduces the read/close race without depending on the host HTTP stack. */
public class LanCloseTest {
    static int checks;
    static void check(boolean ok,String message) { if(!ok) throw new AssertionError(message);checks++; }
    static class BlockingBody extends InputStream {
        final CountDownLatch reading=new CountDownLatch(1), proceed=new CountDownLatch(1);
        final AtomicInteger closes=new AtomicInteger();
        volatile boolean active, overlap;
        public int read() throws IOException {
            active=true;reading.countDown();
            try { if(!proceed.await(3,TimeUnit.SECONDS)) throw new IOException("Test read timeout");return 7; }
            catch(InterruptedException error) { Thread.currentThread().interrupt();throw new IOException(error); }
            finally { active=false; }
        }
        public int read(byte[] b,int off,int length) throws IOException { b[off]=(byte)read();return 1; }
        public void close() {
            closes.incrementAndGet();
            if(active) { overlap=true;throw new IllegalStateException("Unbalanced enter/exit"); }
        }
    }
    public static void main(String[] args) throws Exception {
        ExecutorService pool=Executors.newCachedThreadPool();
        try {
            BlockingBody body=new BlockingBody();AtomicInteger cleanups=new AtomicInteger();
            LanMediaServer.Reply reply=new LanMediaServer.Reply(200,"video/mp4",1,null,true,body,()->cleanups.incrementAndGet());
            Future<Integer> read=pool.submit(()->reply.body.read());
            check(body.reading.await(2,TimeUnit.SECONDS),"read started");
            CountDownLatch closeStarted=new CountDownLatch(1);
            Future<?> close=pool.submit(()->{closeStarted.countDown();try { reply.close(); } catch(IOException e) { throw new RuntimeException(e); }});
            check(closeStarted.await(2,TimeUnit.SECONDS),"close requested during read");
            Thread.sleep(80);
            check(body.closes.get()==0&&!close.isDone(),"close waits for active provider read");
            body.proceed.countDown();check(read.get(2,TimeUnit.SECONDS)==7,"pending read completes");close.get(2,TimeUnit.SECONDS);
            reply.close();reply.body.close();
            check(!body.overlap&&body.closes.get()==1&&cleanups.get()==1,"provider closes exactly once, never while reading");
            boolean rejected=false;try { reply.body.read(); } catch(IOException expected) { rejected=true; }
            check(rejected,"closed reply rejects further reads");

            AtomicInteger nestedCloses=new AtomicInteger();
            LanMediaServer.Reply inner=new LanMediaServer.Reply(200,"video/mp4",1,null,true,new ByteArrayInputStream(new byte[]{1}) {
                public void close() { nestedCloses.incrementAndGet(); }
            },null);
            LanMediaServer.Reply outer=new LanMediaServer.Reply(200,"video/mp4",1,null,true,inner.body,inner);
            outer.close();outer.close();inner.close();
            check(nestedCloses.get()==1,"nested replies do not close the same provider twice");

            AtomicInteger finalClose=new AtomicInteger();
            LanMediaServer.Reply broken=new LanMediaServer.Reply(200,"video/mp4",1,null,true,new ByteArrayInputStream(new byte[]{1}) {
                public void close() { finalClose.incrementAndGet();throw new IllegalStateException("bad close"); }
            },()->{throw new IllegalStateException("bad disconnect");});
            IOException failure=null;try { broken.close(); } catch(IOException expected) { failure=expected; }
            broken.close();
            check(failure!=null&&failure.getSuppressed().length==1&&finalClose.get()==1,"close errors become checked failures without skipping body cleanup");

            BlockingBody streaming=new BlockingBody();
            CountDownLatch sourceClosing=new CountDownLatch(1), allowSourceClose=new CountDownLatch(1);
            AtomicInteger sourceCloses=new AtomicInteger(), providerCloses=new AtomicInteger();
            LanMediaServer.Source source=new LanMediaServer.Source() {
                public LanMediaServer.Reply open(String resource,String range,boolean head) {
                    return new LanMediaServer.Reply(200,"video/mp4",1,null,true,streaming,()->providerCloses.incrementAndGet());
                }
                public void close() {
                    sourceCloses.incrementAndGet();sourceClosing.countDown();
                    try { allowSourceClose.await(3,TimeUnit.SECONDS); } catch(InterruptedException e) { Thread.currentThread().interrupt(); }
                    throw new IllegalStateException("Provider close failure");
                }
            };
            AtomicInteger reports=new AtomicInteger();
            LanMediaServer server=new LanMediaServer(source,n->new byte[0],s->true,k->reports.incrementAndGet(),"127.0.0.1",0,false);
            server.start();
            Socket client=new Socket("127.0.0.1",server.port());
            client.getOutputStream().write(("GET "+server.path()+"media HTTP/1.1\r\nHost: localhost\r\n\r\n").getBytes("US-ASCII"));
            check(streaming.reading.await(2,TimeUnit.SECONDS),"server worker started reading");
            long started=System.nanoTime();server.close();server.close();
            check(TimeUnit.NANOSECONDS.toMillis(System.nanoTime()-started)<500,"stop returns without waiting for slow source/read");
            check(sourceClosing.await(2,TimeUnit.SECONDS),"provider cleanup runs in background");
            allowSourceClose.countDown();streaming.proceed.countDown();
            long deadline=System.nanoTime()+TimeUnit.SECONDS.toNanos(2);
            while((streaming.closes.get()!=1||providerCloses.get()!=1||reports.get()!=1)&&System.nanoTime()<deadline) Thread.sleep(5);
            check(sourceCloses.get()==1&&providerCloses.get()==1&&streaming.closes.get()==1,"repeated stop and worker cleanup each release once");
            check(!streaming.overlap&&reports.get()==1,"background runtime cleanup failure is contained");
            client.close();
            System.out.println("LAN close checks passed: "+checks);
        } finally { pool.shutdownNow(); }
    }
}
