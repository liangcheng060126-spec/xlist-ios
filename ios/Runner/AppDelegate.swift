import UIKit
import Flutter
import flutter_downloader

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var thumbnails: VideoThumbnailBridge?
  private var pictureInPicture: PictureInPictureBridge?
  private var localFiles: LocalFilesBridge?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    FlutterDownloaderPlugin.setPluginRegistrantCallback(registerPlugins)
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    if let controller = window?.rootViewController as? FlutterViewController {
      // Main engine only. The downloader's background registrant stays unchanged.
      localFiles = try? LocalFilesBridge(controller: controller)
      thumbnails = VideoThumbnailBridge(messenger: controller.binaryMessenger)
      pictureInPicture = PictureInPictureBridge(controller: controller)
    }
    return launched
  }
}

private func registerPlugins(registry: FlutterPluginRegistry) {
    if (!registry.hasPlugin("FlutterDownloaderPlugin")) {
       FlutterDownloaderPlugin.register(with: registry.registrar(forPlugin: "FlutterDownloaderPlugin")!)
    }
}
