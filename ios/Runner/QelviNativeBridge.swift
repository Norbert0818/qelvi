import Flutter
import UIKit

final class QelviNativeBridge: NSObject, FlutterPlugin {
    static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "qelvi/native_tracking", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(QelviNativeBridge(), channel: channel)
    }

    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        Task { @MainActor in
            let tracker = QelviNativeTracker.shared
            let args = call.arguments as? [String: Any] ?? [:]
            do {
                switch call.method {
                case "configure":
                    guard let path = args["path"] as? String, let metadata = args["metadata"] as? String else {
                        throw QelviNativeError.unavailable
                    }
                    try await tracker.configure(path: path, metadata: metadata, language: args["language"] as? String ?? "en")
                    result(nil)
                case "resume":
                    guard let id = args["id"] as? String else { throw QelviNativeError.staleTrip }
                    try await tracker.resumeExisting(id: id)
                    result(nil)
                case "stop":
                    guard let id = args["id"] as? String else { throw QelviNativeError.staleTrip }
                    try await tracker.finish(expectedID: id)
                    result(nil)
                case "running":
                    result(tracker.isRunning())
                case "carPermission":
                    result(tracker.hasCarPermission)
                case "requestCarPermission":
                    tracker.requestCarPermission()
                    result(nil)
                default:
                    result(FlutterMethodNotImplemented)
                }
            } catch {
                result(FlutterError(code: "QELVI_NATIVE_TRACKING", message: error.localizedDescription, details: nil))
            }
        }
    }
}
