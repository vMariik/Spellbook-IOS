import Flutter
import UIKit
import UniformTypeIdentifiers

/// Opens the system Files picker: "pick" returns the chosen file's text,
/// "export" saves a file wherever the person chooses (iCloud Drive etc.).
public class FileBridgePlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private var pending: FlutterResult?
  private var mode = ""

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
    case "pick", "pickFile":
      picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .plainText, .data, .item], asCopy: true)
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
    picker.allowsMultipleSelection = false
    top.present(picker, animated: true)
  }

  public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pending else { return }
    pending = nil
    if mode == "export" {
      result(true)
      return
    }
    guard let url = urls.first else {
      result(nil)
      return
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    if mode == "pickFile" {
      // A copy the app owns (asCopy), for big files: hand back its path.
      result(url.path)
      return
    }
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
