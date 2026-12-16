package io.xlist.share;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.regex.*;

/** Auth remains on the phone; rewritten HLS resources have opaque, session-only IDs. */
public final class RemoteMediaSource implements LanMediaServer.Source {
    private final URL root;
    private final Map<String,String> headers;
    private final Map<String,URL> resources=new LinkedHashMap<>();
    private final Map<String,String> ids=new LinkedHashMap<>();
    private final String fallbackType;
    private String basePath="";
    public void setBasePath(String path) { basePath=path; }
    public RemoteMediaSource(String value,Map<String,String> headers,String fallbackType) throws IOException {
        root=valid(new URL(value)); this.headers=new LinkedHashMap<>(headers); this.fallbackType=fallbackType;
    }
    private static URL valid(URL url) throws IOException {
        if(!Arrays.asList("http","https").contains(url.getProtocol()) || url.getHost().isEmpty() || url.getUserInfo()!=null) throw new IOException("Invalid source");
        return url;
    }
    private static boolean origin(URL a,URL b) { return a.getProtocol().equals(b.getProtocol()) && a.getHost().equalsIgnoreCase(b.getHost()) && a.getPort()==b.getPort(); }
    private synchronized String register(URL base,String value) throws IOException {
        URL url=valid(new URL(base,value)); String key=url.toString(); String id=ids.get(key);
        if(id==null) {
            if(ids.size()>=4096) throw new IOException("Playlist too large");
            id=UUID.randomUUID().toString().replace("-",""); ids.put(key,id); resources.put(id,url);
        }
        return basePath+"r/"+id;
    }
    private String rewrite(URL base,String text) throws IOException {
        StringBuilder output=new StringBuilder(); Pattern uri=Pattern.compile("URI=\"([^\"]+)\"");
        for(String line:text.split("\r?\n",-1)) {
            String trimmed=line.trim();
            if(!trimmed.isEmpty() && !trimmed.startsWith("#")) output.append(register(base,trimmed));
            else {
                Matcher matcher=uri.matcher(line); StringBuffer rewritten=new StringBuffer();
                while(matcher.find()) matcher.appendReplacement(rewritten,Matcher.quoteReplacement("URI=\""+register(base,matcher.group(1))+"\""));
                matcher.appendTail(rewritten); output.append(rewritten);
            }
            output.append('\n');
        }
        return output.toString();
    }
    public LanMediaServer.Reply open(String resource,String range,boolean head) throws IOException {
        URL url;
        synchronized(this) { url=resource.equals("media")?root:resources.get(resource.substring(2)); }
        if(url==null) return new LanMediaServer.Reply(404,"text/plain",0,null,false,null,null);
        HttpURLConnection connection=null;
        try {
            for(int redirects=0;;redirects++) {
                connection=(HttpURLConnection)url.openConnection(); connection.setInstanceFollowRedirects(false);
                connection.setConnectTimeout(12000); connection.setReadTimeout(20000);
                connection.setRequestMethod(head?"HEAD":"GET"); connection.setRequestProperty("Accept-Encoding","identity");
                for(Map.Entry<String,String> header:headers.entrySet()) {
                    String name=header.getKey();
                    if(name.equalsIgnoreCase("Host") || name.equalsIgnoreCase("Range") || name.equalsIgnoreCase("Connection") || name.equalsIgnoreCase("Accept-Encoding")) continue;
                    if((name.equalsIgnoreCase("Authorization") || name.equalsIgnoreCase("Cookie")) && !origin(root,url)) continue;
                    if(name.contains("\r") || name.contains("\n") || header.getValue().contains("\r") || header.getValue().contains("\n")) throw new IOException("Invalid header");
                    connection.setRequestProperty(name,header.getValue());
                }
                if(range!=null) connection.setRequestProperty("Range",range);
                int status=connection.getResponseCode();
                if(status==301 || status==302 || status==303 || status==307 || status==308) {
                    if(redirects>=5) throw new IOException("Redirect limit");
                    String location=connection.getHeaderField("Location"); if(location==null) throw new IOException("No redirect location");
                    URL next=valid(new URL(url,location)); connection.disconnect(); connection=null; url=next; continue;
                }
                String type=connection.getContentType();
                boolean hls=(type!=null && (type.toLowerCase(Locale.US).contains("mpegurl") || type.contains("m3u8"))) || url.getPath().toLowerCase(Locale.US).endsWith(".m3u8") || (resource.equals("media") && fallbackType.contains("mpegurl"));
                if(status>=400) {
                    String cr=connection.getHeaderField("Content-Range"); connection.disconnect(); connection=null;
                    return new LanMediaServer.Reply(status==416?416:502,"text/plain",0,cr,false,null,null);
                }
                if(status!=200 && status!=206) throw new IOException("Unexpected upstream response");
                if(hls && !head) {
                    ByteArrayOutputStream buffer=new ByteArrayOutputStream();
                    try(InputStream input=connection.getInputStream()) {
                        byte[] block=new byte[8192]; int n;
                        while((n=input.read(block))!=-1) { if(buffer.size()+n>2*1024*1024) throw new IOException("Manifest too large"); buffer.write(block,0,n); }
                    }
                    byte[] body=rewrite(url,new String(buffer.toByteArray(),StandardCharsets.UTF_8)).getBytes(StandardCharsets.UTF_8);
                    connection.disconnect(); connection=null;
                    return new LanMediaServer.Reply(200,"application/vnd.apple.mpegurl",body.length,null,false,new ByteArrayInputStream(body),null);
                }
                long length=connection.getContentLengthLong();
                String contentRange=connection.getHeaderField("Content-Range");
                boolean seeks="bytes".equalsIgnoreCase(connection.getHeaderField("Accept-Ranges")) || status==206;
                InputStream body=head?null:connection.getInputStream();
                final HttpURLConnection owned=connection; connection=null;
                return new LanMediaServer.Reply(status,hls?"application/vnd.apple.mpegurl":(type==null?fallbackType:type),hls?-1:length,contentRange,seeks,body,owned::disconnect);
            }
        } catch(IOException error) {
            if(connection!=null) connection.disconnect();
            return new LanMediaServer.Reply(502,"text/plain",0,null,false,null,null);
        }
    }
}
