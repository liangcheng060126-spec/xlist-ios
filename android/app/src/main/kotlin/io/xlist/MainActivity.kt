package io.xlist

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity: AudioServiceActivity() {
    private var pictureInPicture: PictureInPictureChannel? = null
    private var cacheStorage: CacheStorageChannel? = null
    private var thumbnails: VideoThumbnailChannel? = null
    private var serverBackup: ServerBackupChannel? = null
    private var localFiles: LocalFilesChannel? = null
    private var readerDisplay: ReaderDisplayChannel? = null
    private var proxy: io.xlist.proxy.ProxyChannel? = null
    private var lanShare: io.xlist.share.LanShareChannel? = null
    private var discMedia: io.xlist.share.DiscMediaChannel? = null
    private var diagnostics: DiagnosticChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        diagnostics = DiagnosticChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        pictureInPicture = PictureInPictureChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        cacheStorage = CacheStorageChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        thumbnails = VideoThumbnailChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        serverBackup = ServerBackupChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        localFiles = LocalFilesChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        readerDisplay = ReaderDisplayChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        proxy = io.xlist.proxy.ProxyChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        lanShare = io.xlist.share.LanShareChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        discMedia = io.xlist.share.DiscMediaChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (proxy?.onResult(requestCode, resultCode, data) == true) return
        if (cacheStorage?.onResult(requestCode, resultCode, data) == true) return
        if (serverBackup?.onResult(requestCode, resultCode, data) == true) return
        if (localFiles?.onResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        diagnostics?.close()
        diagnostics = null
        discMedia?.close()
        discMedia = null
        pictureInPicture?.close()
        pictureInPicture = null
        lanShare?.close()
        lanShare = null
        proxy?.close()
        proxy = null
        readerDisplay?.close()
        readerDisplay = null
        cacheStorage?.close()
        cacheStorage = null
        thumbnails?.close()
        thumbnails = null
        serverBackup?.close()
        serverBackup = null
        localFiles?.close()
        localFiles = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onPictureInPictureModeChanged(active: Boolean, config: android.content.res.Configuration) {
        super.onPictureInPictureModeChanged(active, config)
        pictureInPicture?.modeChanged(active)
    }

    override fun onStop() {
        pictureInPicture?.stopped()
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        pictureInPicture?.resumed()
    }
}
