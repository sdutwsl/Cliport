import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var nextSendID = 0
  private var sends: [Int: UIBackgroundTaskIdentifier] = [:]

  private func endSend(_ id: Int) {
    guard let task = sends.removeValue(forKey: id) else { return }
    UIApplication.shared.endBackgroundTask(task)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CliportShare") else { return }
    let channel = FlutterMethodChannel(name: "dev.sdutwsl.cliport/share", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      // Completion can arrive after the scene lost focus, including after
      // expiration. Ending the same token twice is harmless.
      if call.method == "endSend", let id = call.arguments as? Int {
        self.endSend(id)
        result(nil)
        return
      }
      guard UIApplication.shared.applicationState == .active else {
        result(FlutterError(code: "inactive", message: "请切回 Cliport", details: nil))
        return
      }
      switch call.method {
      case "beginSend":
        self.nextSendID += 1
        let id = self.nextSendID
        let task = UIApplication.shared.beginBackgroundTask(withName: "Cliport send") { [weak self] in
          self?.endSend(id)
        }
        guard task != .invalid else { result(nil); return }
        self.sends[id] = task
        result(id)
      case "takeText":
        guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.sdutwsl.cliport")
        else { result(nil); return }
        let file = dir.appendingPathComponent("draft.txt")
        guard FileManager.default.fileExists(atPath: file.path) else { result(nil); return }
        defer { try? FileManager.default.removeItem(at: file) }
        if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           (0..<120).contains(Date().timeIntervalSince(modified)) {
          result(try? String(contentsOf: file, encoding: .utf8))
        } else {
          result(nil)
        }
      case "readSafeText":
        // Only called by the explicit paste action. Leave iOS paste consent intact.
        let board = UIPasteboard.general
        guard let text = board.string, !text.isEmpty else { result(nil); return }
        var data = ["text": text]
        if let bytes = board.data(forPasteboardType: UTType.html.identifier),
           bytes.count <= 1024 * 1024, let html = String(data: bytes, encoding: .utf8), !html.isEmpty {
          data["html"] = html
        }
        result(data)
      case "writePng", "writeText", "writeHtml":
        var item: [String: Any] = [:]
        if call.method == "writePng", let bytes = call.arguments as? FlutterStandardTypedData {
          item[UTType.png.identifier] = bytes.data
        } else if call.method == "writeText", let text = call.arguments as? String {
          item[UTType.utf8PlainText.identifier] = text
        } else if let values = call.arguments as? [String: String],
                  let text = values["text"], let html = values["html"] {
          item[UTType.utf8PlainText.identifier] = text
          item[UTType.html.identifier] = Data(html.utf8)
        } else {
          result(FlutterError(code: "format", message: "无法读取剪贴板格式", details: nil))
          return
        }
        UIPasteboard.general.setItems([item], options: [.localOnly: true])
        result(nil)
      case "saveFile":
        guard let values = call.arguments as? [String: Any],
              let path = values["path"] as? String,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
        else {
          result(FlutterError(code: "picker", message: "无法选择保存位置", details: nil))
          return
        }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let inbox = support.appendingPathComponent("profile/inbox", isDirectory: true).resolvingSymlinksInPath()
        guard file.deletingLastPathComponent().path == inbox.path,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
          result(FlutterError(code: "file", message: "文件不可用", details: nil))
          return
        }
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        presenter.present(picker, animated: true) { result(nil) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
