package io.xlist.share;

import java.io.IOException;
import java.util.*;

/** Virtual home with independent providers. Credentials never enter browser responses. */
public final class LibraryFolderProvider implements FolderShareSource.Provider {
    public interface Factory { FolderShareSource.Provider open() throws IOException; }
    public static final class Mount {
        final String group; final FolderShareSource.Entry root; final Factory factory;
        FolderShareSource.Provider provider;
        public Mount(String group, FolderShareSource.Entry root, Factory factory) {
            this.group=group; this.root=root; this.factory=factory;
        }
        synchronized FolderShareSource.Provider provider() throws IOException {
            if(provider==null) provider=factory.open();
            return provider;
        }
        synchronized void close() { if(provider!=null) provider.close(); }
    }
    private final List<Mount> mounts;
    private final Map<String,FolderShareSource.Entry> entries=new java.util.concurrent.ConcurrentHashMap<>();
    private volatile boolean closed;
    public LibraryFolderProvider(List<Mount> mounts) { this.mounts=new ArrayList<>(mounts); }
    private synchronized FolderShareSource.Entry mounted(int index,FolderShareSource.Entry entry) throws IOException {
        if(closed) throw new IOException("Library stopped");
        String key="m"+index+":"+entry.key;
        if(entries.size()>=20000 && !entries.containsKey(key)) throw new IOException("Library session limit");
        entries.put(key,entry);
        return new FolderShareSource.Entry(key,entry.name,entry.directory,entry.size);
    }
    private int index(FolderShareSource.Entry entry) throws IOException {
        try {
            int end=entry.key.indexOf(':');
            if(!entry.key.startsWith("m") || !entries.containsKey(entry.key)) throw new IllegalArgumentException();
            int index=Integer.parseInt(entry.key.substring(1,end));
            if(index<0 || index>=mounts.size()) throw new IllegalArgumentException();
            return index;
        } catch(RuntimeException bad) { throw new IOException("Unknown library entry"); }
    }
    public void restoreEntry(FolderShareSource.Entry saved) throws IOException {
        if(saved.key.startsWith("group:")) return;
        try {
            int split=saved.key.indexOf(':');
            if(!saved.key.startsWith("m") || split<2)throw new IllegalArgumentException();
            int index=Integer.parseInt(saved.key.substring(1,split));
            if(index<0 || index>=mounts.size())throw new IllegalArgumentException();
            entries.put(saved.key,new FolderShareSource.Entry(saved.key.substring(split+1),saved.name,saved.directory,saved.size));
        } catch(RuntimeException invalid) { throw new IOException("Invalid saved mount"); }
    }
    public FolderShareSource.Listing list(FolderShareSource.Entry directory,int page) throws IOException {
        if(closed) throw new IOException("Library stopped");
        if(page<1 || page>99999) throw new IOException("Invalid page");
        if(directory.key.equals("home")) return new FolderShareSource.Listing(page==1?Arrays.asList(
            new FolderShareSource.Entry("group:servers","服务器",true,0),
            new FolderShareSource.Entry("group:local","本地文件",true,0),
            new FolderShareSource.Entry("group:favorites","收藏",true,0)):Collections.emptyList(),false);
        if(directory.key.startsWith("group:")) {
            String group=directory.key.substring(6);
            if(!Arrays.asList("servers","local","favorites").contains(group)) throw new IOException("Unknown group");
            List<FolderShareSource.Entry> result=new ArrayList<>(); int skipped=0; boolean more=false;
            for(int i=0;i<mounts.size();i++) if(mounts.get(i).group.equals(group)) {
                if(skipped++<(page-1)*FolderShareSource.PAGE_SIZE) continue;
                if(result.size()==FolderShareSource.PAGE_SIZE) { more=true;break; }
                result.add(mounted(i,mounts.get(i).root));
            }
            return new FolderShareSource.Listing(result,more);
        }
        int index=index(directory);
        FolderShareSource.Listing listing=mounts.get(index).provider().list(entries.get(directory.key),page);
        List<FolderShareSource.Entry> result=new ArrayList<>();
        for(FolderShareSource.Entry child:listing.entries) result.add(mounted(index,child));
        return new FolderShareSource.Listing(result,listing.more);
    }
    public LanMediaServer.Source file(FolderShareSource.Entry file) throws IOException {
        if(closed) throw new IOException("Library stopped");
        int index=index(file);LanMediaServer.Source source=mounts.get(index).provider().file(entries.get(file.key));
        if(closed) { source.close();throw new IOException("Library stopped"); }
        return source;
    }
    public synchronized void close() { closed=true;for(Mount mount:mounts)mount.close();entries.clear(); }
}
