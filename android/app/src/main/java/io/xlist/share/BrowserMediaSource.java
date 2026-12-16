package io.xlist.share;

import java.io.IOException;

/** Byte-for-byte relay. No probe, native codec session, segment or disk cache. */
public final class BrowserMediaSource implements LanMediaServer.Source {
    private final LanMediaServer.Source raw;
    public BrowserMediaSource(LanMediaServer.Source raw) { this.raw=raw; }
    public void setBasePath(String path) { raw.setBasePath(path); }
    public String status() { return "{\"stage\":\"ready\",\"mode\":\"browser\",\"generation\":\"browser\",\"canConvert\":false}"; }
    public LanMediaServer.Reply open(String resource,String range,boolean head) throws IOException {
        return raw.open(resource.equals("original")?"media":resource,range,head);
    }
    public void close() { raw.close(); }
}
