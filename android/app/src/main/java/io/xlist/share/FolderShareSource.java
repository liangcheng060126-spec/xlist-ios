package io.xlist.share;

import java.io.*;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.*;

/** Read-only directory capabilities. Browser requests never contain provider paths or URLs. */
public final class FolderShareSource implements LanMediaServer.Source {
    public static final int PAGE_SIZE=100;
    public static final class Entry {
        public final String key,name; public final boolean directory; public final long size;
        public Entry(String key,String name,boolean directory,long size) { this.key=key;this.name=name;this.directory=directory;this.size=size; }
    }
    public static final class Listing {
        public final List<Entry> entries; public final boolean more;
        public Listing(List<Entry> entries,boolean more) { this.entries=entries;this.more=more; }
    }
    public interface Provider {
        Listing list(Entry directory,int page) throws IOException;
        LanMediaServer.Source file(Entry entry) throws IOException;
        default void close() {}
    }
    private static final class Node {
        final String id,parent; final Entry entry;
        Node(String id,String parent,Entry entry) { this.id=id;this.parent=parent;this.entry=entry; }
    }
    private final Provider provider;
    private final Map<String,Node> nodes=new LinkedHashMap<>();
    private final Map<String,String> keys=new HashMap<>();
    private final Map<String,LanMediaServer.Source> files=new LinkedHashMap<>(16,.75f,true);
    private final String playerTemplate;
    private final boolean subdirectories;
    private String base="";
    private int serverPort;
    private String compatibilityTemplate;
    public static boolean needsCompatibility(String name) {
        String lower=name.toLowerCase(Locale.US);return lower.endsWith(".wmv")||lower.endsWith(".asf")||lower.endsWith(".iso");
    }
    public void setCompatibilityTemplate(String value) { compatibilityTemplate=value; }
    public synchronized void setServerPort(int value) { serverPort=value; }
    private volatile boolean closed;
    public static final class SavedNode {
        public final String id,parent;public final Entry entry;
        public SavedNode(String id,String parent,Entry entry) { this.id=id;this.parent=parent;this.entry=entry; }
    }
    public interface SnapshotListener { void saved(List<SavedNode> nodes); }
    private volatile SnapshotListener snapshotListener;
    public void setSnapshotListener(SnapshotListener value) { snapshotListener=value; }
    public synchronized List<SavedNode> snapshot() {
        List<SavedNode> result=new ArrayList<>();
        for(Node node:nodes.values()) if(!node.id.equals("root")) result.add(new SavedNode(node.id,node.parent,node.entry));
        return result;
    }
    public synchronized void restoreNode(SavedNode saved) throws IOException {
        if(closed || nodes.size()>=20000 || !saved.id.matches("[a-f0-9]{32}") || !nodes.containsKey(saved.parent) || nodes.containsKey(saved.id) || keys.containsKey(saved.entry.key)) throw new IOException("Invalid saved directory");
        Entry e=saved.entry;
        if(e.name.isEmpty() || e.name.equals(".") || e.name.equals("..") || e.name.contains("/") || e.name.contains("\\") || e.name.indexOf(0)>=0) throw new IOException("Invalid saved name");
        nodes.put(saved.id,new Node(saved.id,saved.parent,e));keys.put(e.key,saved.id);
    }
    public FolderShareSource(Entry root,Provider provider,String playerTemplate) {
        this(root,provider,playerTemplate,true);
    }
    public FolderShareSource(Entry root,Provider provider,String playerTemplate,boolean subdirectories) {
        this.provider=provider;this.playerTemplate=playerTemplate;
        this.subdirectories=subdirectories;
        nodes.put("root",new Node("root",null,root));keys.put(root.key,"root");
    }
    public synchronized void setBasePath(String path) { base=path; }
    public String status() { return "{\"stage\":\"ready\",\"mode\":\"folder\",\"canConvert\":false}"; }
    private synchronized Node node(String id) { return closed?null:nodes.get(id); }
    private synchronized String register(Node parent,Entry entry) throws IOException {
        if(closed) throw new IOException("Share stopped");
        if(entry.name.isEmpty() || entry.name.equals(".") || entry.name.equals("..") || entry.name.indexOf('/')>=0 || entry.name.indexOf('\\')>=0 || entry.name.indexOf(0)>=0) throw new IOException("Invalid child name");
        String id=keys.get(entry.key);
        if(id!=null) {
            Node previous=nodes.get(id);
            if(!parent.id.equals(previous.parent)) throw new IOException("Entry outside directory");
            return id;
        }
        if(nodes.size()>=20000) throw new IOException("Directory session limit reached; share again");
        id=UUID.randomUUID().toString().replace("-","");
        nodes.put(id,new Node(id,parent.id,entry));keys.put(entry.key,id);return id;
    }
    public static String json(String value) {
        StringBuilder s=new StringBuilder("\"");
        for(char c:value.toCharArray()) {
            if(c=='"' || c=='\\') s.append('\\').append(c);
            else if(c<32) s.append(String.format(Locale.US,"\\u%04x",(int)c));
            else s.append(c);
        }
        return s.append('"').toString();
    }
    private static String html(String s) { return s.replace("&","&amp;").replace("<","&lt;").replace(">","&gt;").replace("\"","&quot;").replace("'","&#39;"); }
    private static String kind(String name) {
        String ext=name.substring(name.lastIndexOf('.')+1).toLowerCase(Locale.US);
        if(Arrays.asList("mp4","mkv","avi","mov","webm","m4v","ts","m2ts","3gp","flv","wmv","asf","rmvb","m3u8","mpg","mpeg","iso").contains(ext)) return "video";
        if(Arrays.asList("mp3","flac","wav","aac","m4a","ogg","opus","ape","wma").contains(ext)) return "audio";
        if(Arrays.asList("jpg","jpeg","png","gif","webp","bmp","svg","avif").contains(ext)) return "image";
        if(Arrays.asList("txt","md","json","csv","log","srt","ass","yaml","yml","xml").contains(ext)) return "text";
        return "file";
    }
    private static LanMediaServer.Reply bytes(int status,String type,byte[] body,boolean head) {
        return new LanMediaServer.Reply(status,type,body.length,null,false,head?null:new ByteArrayInputStream(body),null);
    }
    private static LanMediaServer.Reply missing(boolean head) { return bytes(404,"text/plain",new byte[0],head); }
    public LanMediaServer.Reply open(String resource,String range,boolean head) throws IOException {
        if(closed) return missing(head);
        String[] parts=resource.split("/",-1);
        if(parts.length==3 && parts[0].equals("browse") && parts[2].matches("[1-9][0-9]{0,4}")) {
            Node parent=node(parts[1]);if(parent==null || !parent.entry.directory) return missing(head);
            if(!subdirectories && !parent.id.equals("root")) return missing(head);
            Listing listing=provider.list(parent.entry,Integer.parseInt(parts[2]));
            if(listing.entries.size()>PAGE_SIZE) throw new IOException("Page too large");
            StringBuilder body=new StringBuilder("{\"name\":").append(json(parent.entry.name)).append(",\"parent\":").append(parent.parent==null?"null":json(parent.parent)).append(",\"more\":").append(listing.more).append(",\"items\":[");
            boolean first=true;
            for(Entry entry:listing.entries) {
                if(!subdirectories && entry.directory) continue;
                String id=register(parent,entry);if(!first) body.append(',');first=false;
                body.append("{\"id\":").append(json(id)).append(",\"name\":").append(json(entry.name)).append(",\"directory\":").append(entry.directory).append(",\"size\":").append(Math.max(0,entry.size)).append(",\"kind\":").append(json(entry.directory?"folder":kind(entry.name))).append('}');
            }
            body.append("]}");
            SnapshotListener listener=snapshotListener;if(listener!=null)listener.saved(snapshot());
            return bytes(200,"application/json; charset=utf-8",body.toString().getBytes(StandardCharsets.UTF_8),head);
        }
        if(parts.length==2 && parts[0].equals("watch")) {
            Node file=node(parts[1]);if(file==null || file.entry.directory || kind(file.entry.name).equals("file")) return missing(head);
            String category=kind(file.entry.name);
            if(category.equals("image") || category.equals("text")) {
                String body="<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><base href=\""+base+"\"><title>"+html(file.entry.name)+"</title><link rel=\"stylesheet\" href=\"browser-ui.css\"></head><body><main id=\"preview\" data-kind=\""+category+"\" data-media=\"files/"+file.id+"/media\" data-directory=\""+file.parent+"\" data-current=\""+file.id+"\"><a class=\"back-link\" href=\""+base+"#"+file.parent+"\">← 返回列表</a><h1>"+html(file.entry.name)+"</h1><div class=\"controls\"><button id=\"prev\">上一张</button><button id=\"fit\">适宽</button><button id=\"next\">下一张</button></div><p id=\"message\" role=\"status\"></p><div id=\"canvas\"></div></main><script src=\"preview.js\"></script></body></html>";
                return bytes(200,"text/html; charset=utf-8",body.getBytes(StandardCharsets.UTF_8),head);
            }
            String name=file.entry.name,ext=name.substring(name.lastIndexOf('.')+1).toLowerCase(Locale.US);
            if(!ext.matches("[a-z0-9]{1,8}")) ext="";
            if(needsCompatibility(name) && compatibilityTemplate!=null) {
                String body=compatibilityTemplate.replace("__TITLE__",html(name)).replace("__DIRECTORY__",file.parent).replace("__CURRENT__",file.id)
                    .replace("<head>","<head><base href=\""+base+"\">")
                    .replace("id=\"video\"", "id=\"video\" data-scope=\"files/"+file.id+"/\"")
                    .replace("<!--DIRECTORY_LINK-->","<a class=\"back-link\" href=\""+base+"#"+file.parent+"\">← 返回列表</a>");
                return bytes(200,"text/html; charset=utf-8",body.getBytes(StandardCharsets.UTF_8),head);
            }
            String body=playerTemplate.replace("__TITLE__",html(name)).replace("__EXT__",ext)
                .replace("__DIRECTORY__",file.parent).replace("__CURRENT__",file.id)
                .replace("<head>","<head><base href=\""+base+"\">")
                .replace("data-ext=", "data-media=\"files/"+file.id+"/media\" data-ext=")
                .replace("<!--DIRECTORY_LINK-->","<a class=\"back-link\" href=\""+base+"#"+file.parent+"\">← 返回列表</a>")
                .replace("若当前浏览器无法解码，可在手机关闭“浏览器直接解码”后重新分享，使用手机兼容模式。","文件夹分享使用浏览器直接解码；不支持的格式可返回目录下载后播放。");
            return bytes(200,"text/html; charset=utf-8",body.getBytes(StandardCharsets.UTF_8),head);
        }
        if(parts.length>=3 && parts[0].equals("files")) {
            Node file=node(parts[1]);if(file==null || file.entry.directory) return missing(head);
            String sub=resource.substring(("files/"+file.id+"/").length());
            LanMediaServer.Source stream;
            synchronized(this) { stream=files.get(file.id); }
            if(stream==null) {
                LanMediaServer.Source opened=provider.file(file.entry);
                synchronized(this) {
                    if(closed) { opened.close();return missing(head); }
                    stream=files.get(file.id);
                    if(stream!=null) opened.close();
                    else { stream=opened;stream.setBasePath(base+"files/"+file.id+"/");stream.setServerPort(serverPort);files.put(file.id,stream); }
                    if(files.size()>32) { String oldest=files.keySet().iterator().next();files.remove(oldest).close(); }
                }
            }
            LanMediaServer.Reply reply=stream.open(sub,range,head);
            String disposition=sub.equals("media")?"attachment; filename*=UTF-8''"+URLEncoder.encode(file.entry.name,"UTF-8").replace("+","%20"):null;
            return new LanMediaServer.Reply(reply.status,reply.type,reply.length,reply.contentRange,reply.seekable,reply.body,reply,disposition);
        }
        return missing(head);
    }
    public boolean control(String resource,double seconds,boolean force) {
        String[] parts=resource.split("/",-1);
        if(parts.length!=3 || !parts[0].equals("files") || !Arrays.asList("seek","force").contains(parts[2]) || !Double.isFinite(seconds) || seconds<0)return false;
        Node file=node(parts[1]);if(file==null||file.entry.directory||!needsCompatibility(file.entry.name))return false;
        LanMediaServer.Source stream;synchronized(this){stream=files.get(file.id);}
        return stream!=null && stream.control(parts[2],seconds,force);
    }
    public synchronized void close() { closed=true;snapshotListener=null;provider.close();for(LanMediaServer.Source source:files.values())source.close();files.clear();nodes.clear();keys.clear(); }
}
