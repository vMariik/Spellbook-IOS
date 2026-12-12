import Flutter
import UIKit
import UniformTypeIdentifiers

/// Opens the system Files picker: "pick" returns the chosen file's text,
/// "export" saves a file wherever the person chooses (iCloud Drive etc.).
public class FileBridgePlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private var pending: FlutterResult?
  private var mode = ""
  private var copyTo = ""

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "spellbook/file_bridge", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(FileBridgePlugin(), channel: channel)
  }

  private func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if pending != nil {
      result(FlutterError(code: "busy", message: "A picker is already open", details: nil))
      return
    }
    guard let top = topController() else {
      result(FlutterError(code: "no_window", message: "No window to show the picker", details: nil))
      return
    }
    let picker: UIDocumentPickerViewController
    switch call.method {
    case "pick":
      picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .plainText, .data, .item], asCopy: true)
    case "pickFiles":
      // Opened in place (no system copy, which can fail for big files);
      // the chosen files are copied into [dir] here, off the main thread.
      guard let args = call.arguments as? [String: Any], let dir = args["dir"] as? String else {
        result(FlutterError(code: "bad_args", message: "No folder to copy into", details: nil))
        return
      }
      copyTo = dir
      picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
    case "export":
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "bad_args", message: "No file to save", details: nil))
        return
      }
      picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    mode = call.method
    pending = result
    picker.delegate = self
    picker.allowsMultipleSelection = call.method == "pickFiles"
    top.present(picker, animated: true)
  }

  public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pending else { return }
    pending = nil
    if mode == "export" {
      result(true)
      return
    }
    if mode == "pickFiles" {
      let dir = URL(fileURLWithPath: copyTo)
      DispatchQueue.global(qos: .userInitiated).async {
        var out: [String] = []
        var failure: String?
        for url in urls {
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          let dest = dir.appendingPathComponent(url.lastPathComponent + ".incoming")
          do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            out.append(dest.path)
          } catch {
            failure = error.localizedDescription
          }
        }
        DispatchQueue.main.async {
          if out.isEmpty, let failure = failure {
            result(FlutterError(code: "copy", message: failure, details: nil))
          } else {
            result(out)
          }
        }
      }
      return
    }
    guard let url = urls.first else {
      result(nil)
      return
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      let data = try Data(contentsOf: url)
      result(String(data: data, encoding: .utf8))
    } catch {
      result(FlutterError(code: "read", message: error.localizedDescription, details: nil))
    }
  }

  public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let result = pending
    pending = nil
    result?(mode == "export" ? false : nil)
  }
}
