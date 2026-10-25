import Flutter
import UIKit
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var originalBrightness: CGFloat?
  private var exportResult: FlutterResult?

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let reply = exportResult; exportResult = nil; reply?(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let reply = exportResult; exportResult = nil; reply?(urls.first?.absoluteString)
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ImageFindThumbnails")!
    let display = FlutterMethodChannel(name: "imagefind/display", binaryMessenger: registrar.messenger())
    display.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(FlutterMethodNotImplemented); return }
      let screen = self.window?.windowScene?.screen ?? UIScreen.main
      switch call.method {
      case "brightness":
        result(Double(screen.brightness))
      case "setBrightness":
        guard let value = call.arguments as? Double, value.isFinite else {
          result(FlutterError(code: "invalid-brightness", message: "亮度值无效", details: nil)); return
        }
        if self.originalBrightness == nil { self.originalBrightness = screen.brightness }
        screen.brightness = CGFloat(min(1, max(0.01, value)))
        result(nil)
      case "restoreBrightness":
        if let value = self.originalBrightness { screen.brightness = value }
        self.originalBrightness = nil
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    let channel = FlutterMethodChannel(name: "imagefind/thumbnails", binaryMessenger: registrar.messenger())
    let exports = FlutterMethodChannel(name: "imagefind/saf", binaryMessenger: registrar.messenger())
    exports.setMethodCallHandler { [weak self] call, result in
      guard call.method == "saveDocument" else { result(FlutterMethodNotImplemented); return }
      guard let self = self, let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "bad-file", message: "备份临时文件不可用", details: nil)); return
      }
      guard self.exportResult == nil else {
        result(FlutterError(code: "busy", message: "已有文件选择正在进行", details: nil)); return
      }
      let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
      let sceneHost = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        .first(where: { $0.isKeyWindow })?.rootViewController
      let roots = [URL(fileURLWithPath: NSTemporaryDirectory())] + FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
      guard roots.contains(where: { url.path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }),
            FileManager.default.fileExists(atPath: url.path), var host = sceneHost ?? self.window?.rootViewController else {
        result(FlutterError(code: "bad-file", message: "备份临时文件不可用", details: nil)); return
      }
      while let presented = host.presentedViewController { host = presented }
      self.exportResult = result
      let picker: UIDocumentPickerViewController
      if #available(iOS 14.0, *) { picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true) }
      else { picker = UIDocumentPickerViewController(url: url, in: .exportToService) }
      picker.delegate = self
      host.present(picker, animated: true)
    }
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
