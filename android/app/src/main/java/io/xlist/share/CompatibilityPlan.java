package io.xlist.share;

/** Conservative browser profile: H.264 8-bit + AAC, with bounded HLS output. */
public final class CompatibilityPlan {
    public enum Mode { ORIGINAL, REMUX, AUDIO, VIDEO }
    public static Mode choose(String format,String video,String audio,String pixels,int width,int height,long bitrate) {
        boolean avc=video.equals("h264") && (pixels.equals("yuv420p") || pixels.equals("yuvj420p"));
        boolean safeSize=width>0 && height>0 && width<=1920 && height<=1920 && bitrate<=12000000;
        boolean aac=audio.isEmpty() || audio.equals("aac");
        if(avc && safeSize) {
            if(aac && (format.contains("mp4") || format.equals("hls"))) return Mode.ORIGINAL;
            return aac?Mode.REMUX:Mode.AUDIO;
        }
        return Mode.VIDEO;
    }
    public static String[] arguments(String input,String outputDir,Mode mode,double offset) {
        return arguments(input,outputDir,mode,offset,false);
    }
    public static String[] arguments(String input,String outputDir,Mode mode,double offset,boolean sequential) {
        java.util.List<String> a=new java.util.ArrayList<>();
        java.util.Collections.addAll(a,"-hide_banner","-nostdin","-loglevel","error","-y","-rw_timeout","15000000","-re");
        if(sequential) {
            java.util.Collections.addAll(a,"-seekable","0");
        }
        if(offset>0) java.util.Collections.addAll(a,"-ss",String.format(java.util.Locale.US,"%.3f",offset));
        java.util.Collections.addAll(a,"-i",input,"-map","0:v:0","-map","0:a:0?","-sn","-dn","-map_metadata","-1");
        // A non-seekable input scans to the target without real-time waiting.
        // Explicit output trim discards copied packets before the target.
        if(offset>0 && sequential) java.util.Collections.addAll(a,"-ss","0");
        if(mode==Mode.VIDEO) java.util.Collections.addAll(a,"-c:v","libx264","-preset","ultrafast","-crf","23","-pix_fmt","yuv420p","-vf","scale=w='min(1280,iw)':h='min(1280,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2","-r","30","-g","120","-keyint_min","120","-sc_threshold","0","-maxrate","3000k","-bufsize","6000k","-threads","2");
        else java.util.Collections.addAll(a,"-c:v","copy");
        if(mode==Mode.VIDEO || mode==Mode.AUDIO) java.util.Collections.addAll(a,"-c:a","aac","-b:a","128k","-ac","2");
        else java.util.Collections.addAll(a,"-c:a","copy");
        java.util.Collections.addAll(a,"-max_muxing_queue_size","1024","-f","hls","-hls_time","2","-hls_list_size","24","-hls_delete_threshold","2","-hls_flags","delete_segments+independent_segments+temp_file","-hls_segment_filename",outputDir+"/seg-%06d.ts",outputDir+"/index.m3u8");
        return a.toArray(new String[0]);
    }
}
