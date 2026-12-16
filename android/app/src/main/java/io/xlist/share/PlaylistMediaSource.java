package io.xlist.share;
import java.io.IOException;

/** Keep the initial stream/compatibility mode while exposing scoped sibling capabilities. */
public final class PlaylistMediaSource implements LanMediaServer.Source {
    private final LanMediaServer.Source media,directory;
    public PlaylistMediaSource(LanMediaServer.Source media,LanMediaServer.Source directory) { this.media=media;this.directory=directory; }
    public void setBasePath(String path) { media.setBasePath(path);directory.setBasePath(path); }
    public void setServerPort(int port) { media.setServerPort(port);directory.setServerPort(port); }
    public boolean control(String resource,double seconds,boolean force) { return (resource.startsWith("files/")?directory:media).control(resource,seconds,force); }
    public LanMediaServer.Reply open(String resource,String range,boolean head) throws IOException {
        return (resource.startsWith("browse/") || resource.startsWith("watch/") || resource.startsWith("files/")?directory:media).open(resource,range,head);
    }
    public String status() { return media.status(); }
    public boolean seek(double seconds) { return media.seek(seconds); }
    public boolean forceVideo(double seconds) { return media.forceVideo(seconds); }
    public void close() { try { media.close(); } finally { directory.close(); } }
}
