import Flutter
import UIKit
import Vision

/// Runs Apple Vision text recognition on an image and returns each line's
/// text and box in image pixels (top-left origin).
public class VisionOcrPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "spellbook/vision_ocr", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(VisionOcrPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "recognize" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
      let data = args["bytes"] as? FlutterStandardTypedData,
      let image = UIImage(data: data.data),
      let cg = image.cgImage
    else {
      result(FlutterError(code: "bad_image", message: "Could not open the image", details: nil))
      return
    }
    let languages = args["languages"] as? [String] ?? []
    let width = CGFloat(cg.width)
    let height = CGFloat(cg.height)

    let request = VNRecognizeTextRequest { req, err in
      if let err = err {
        DispatchQueue.main.async {
          result(FlutterError(code: "vision", message: err.localizedDescription, details: nil))
        }
        return
      }
      var lines: [[String: Any]] = []
      for case let obs as VNRecognizedTextObservation in (req.results ?? []) {
        guard let top = obs.topCandidates(1).first else { continue }
        let b = obs.boundingBox  // normalized, origin bottom-left
        lines.append([
          "text": top.string,
          "x": Double(b.minX * width),
          "y": Double((1 - b.maxY) * height),
          "w": Double(b.width * width),
          "h": Double(b.height * height),
        ])
      }
      DispatchQueue.main.async { result(lines) }
    }
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    if !languages.isEmpty {
      request.recognitionLanguages = languages
    }
    if #available(iOS 16.0, *) {
      request.automaticallyDetectsLanguage = languages.isEmpty
    }

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:]).perform([request])
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "vision", message: error.localizedDescription, details: nil))
        }
      }
    }
  }
}
