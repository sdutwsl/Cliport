import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CliportShare") else { return }
    let channel = FlutterMethodChannel(name: "dev.sdutwsl.cliport/share", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "takeText" else { result(FlutterMethodNotImplemented); return }
      guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.sdutwsl.cliport")
      else { result(nil); return }
      let file = dir.appendingPathComponent("draft.txt")
      guard FileManager.default.fileExists(atPath: file.path) else { result(nil); return }
      defer { try? FileManager.default.removeItem(at: file) }
      if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
         Date().timeIntervalSince(modified) < 120 {
        result(try? String(contentsOf: file, encoding: .utf8))
      } else {
        result(nil)
      }
    }
  }
}
