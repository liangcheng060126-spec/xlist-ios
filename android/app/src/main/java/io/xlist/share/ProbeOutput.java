package io.xlist.share;

/** FFmpegKit merges diagnostic stderr and JSON stdout into one session log. */
public final class ProbeOutput {
    public static String json(String output) {
        if(output==null || output.length()>1024*1024) throw new IllegalArgumentException("probe_output_size");
        int start=-1, depth=0; boolean quoted=false, escaped=false;
        for(int i=0;i<output.length();i++) {
            char ch=output.charAt(i);
            if(start<0) {
                if(ch!='{') continue;
                int line=output.lastIndexOf('\n',i)+1;
                if(!output.substring(line,i).trim().isEmpty()) continue;
                start=i; depth=1; continue;
            }
            if(quoted) {
                if(escaped) escaped=false;
                else if(ch=='\\') escaped=true;
                else if(ch=='"') quoted=false;
            } else if(ch=='"') quoted=true;
            else if(ch=='{') depth++;
            else if(ch=='}' && --depth==0) return output.substring(start,i+1);
        }
        throw new IllegalArgumentException("probe_json_incomplete");
    }
    public static String failure(String output) {
        String text=output==null?"":output.toLowerCase(java.util.Locale.US);
        if(text.contains("timed out") || text.contains("timeout")) return "source_timeout";
        if(text.contains("premature") || text.contains("end of file")) return "source_eof";
        if(text.contains("server returned") || text.contains("http error") || text.contains("connection refused")) return "source_unavailable";
        if(text.contains("invalid data") || text.contains("ebml header parsing failed")) return "invalid_media";
        return "probe_failed";
    }
}
