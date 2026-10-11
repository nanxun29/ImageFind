import Flutter
import UIKit
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ImageFindThumbnails")!
    let channel = FlutterMethodChannel(name: "imagefind/thumbnails", binaryMessenger: registrar.messenger())
    let queue = DispatchQueue(label: "imagefind.thumbnails", qos: .utility)
    channel.setMethodCallHandler { call, result in
      guard call.method == "extract", let args = call.arguments as? [String: Any],
            let path = args["path"] as? String else { result(FlutterMethodNotImplemented); return }
      queue.async {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        let image = try? generator.copyCGImage(at: .zero, actualTime: nil)
        let data = image.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.75) }
        DispatchQueue.main.async { result(data.map { FlutterStandardTypedData(bytes: $0) }) }
      }
    }
  }
}
