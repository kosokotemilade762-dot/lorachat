import CoreLocation
import Flutter
import ImageIO
import PhotosUI
import UIKit
import UserNotifications
import UniformTypeIdentifiers
// libwebp (Swift Package Manager, SDWebImage/libwebp-Xcode): the WebP encoder
// that iOS itself doesn't have. Used only for thumbnails (DECISIONS #84).
import libwebp
// For FlutterLocalNotificationsPlugin.setPluginRegistrantCallback.
import flutter_local_notifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Compass heading for the Find screen; kept for the life of the app.
  private let headingHandler = HeadingStreamHandler()
  /// Photo picker + WebP encoder for thumbnails; kept for the life of the app.
  private let thumbnails = ThumbnailChannel()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Lets the plugin show banners while the app is open and receive taps/replies.
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // The notification Reply action runs in its own Flutter engine; give it plugins too.
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // Compass heading for the Find screen (Phase 6c, DECISIONS #58).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LoRaChatHeading") {
      FlutterEventChannel(name: "lorachat/heading", binaryMessenger: registrar.messenger())
        .setStreamHandler(headingHandler)
    }

    // Thumbnails (DECISIONS #84): the same `lorachat/thumbnail` channel as
    // Android's MainActivity, so the Dart side is identical on both phones.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LoRaChatThumbnail") {
      let channel = FlutterMethodChannel(
        name: "lorachat/thumbnail", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [thumbnails] call, result in
        thumbnails.handle(call, result: result)
      }
    }
  }
}

/// Sends the compass heading in degrees clockwise from true north
/// (magnetic north until the phone knows where it is).
final class HeadingStreamHandler: NSObject, FlutterStreamHandler, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var sink: FlutterEventSink?

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    guard CLLocationManager.headingAvailable() else {
      return FlutterError(code: "unavailable", message: "This phone has no compass", details: nil)
    }
    sink = events
    manager.delegate = self
    manager.headingFilter = 1
    // True north needs a position from this same manager; a rough one will do.
    manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    let access = manager.authorizationStatus
    if access == .authorizedWhenInUse || access == .authorizedAlways {
      manager.startUpdatingLocation()
    }
    followScreen()
    manager.startUpdatingHeading()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    manager.stopUpdatingHeading()
    manager.stopUpdatingLocation()
    sink = nil
    return nil
  }

  /// Measures from the top of the screen, also with the phone on its side.
  /// (Left and right are swapped between the two orientation types.)
  private func followScreen() {
    let screen = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first?.interfaceOrientation
    let wanted: CLDeviceOrientation
    switch screen {
    case .landscapeLeft: wanted = .landscapeRight
    case .landscapeRight: wanted = .landscapeLeft
    case .portraitUpsideDown: wanted = .portraitUpsideDown
    default: wanted = .portrait
    }
    if manager.headingOrientation != wanted { manager.headingOrientation = wanted }
  }

  // Core Location stops the app if nobody takes its errors.
  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

  func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
    followScreen()
    let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
    sink?(h)
  }
}


/// `lorachat/thumbnail` on iOS: choose a photo, and shrink + encode it as a
/// tiny lossy WebP. Same two methods and arguments as Android:
///   pickImage  -> the chosen file's bytes, or nil if cancelled
///   encodeWebp {source, maxSide, quality} -> WebP bytes, or nil if it can't
final class ThumbnailChannel: NSObject, PHPickerViewControllerDelegate {
  private var pending: FlutterResult?

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pickImage":
      pickImage(result)
    case "encodeWebp":
      guard let args = call.arguments as? [String: Any],
        let source = args["source"] as? FlutterStandardTypedData,
        let maxSide = args["maxSide"] as? Int,
        let quality = args["quality"] as? Int
      else {
        result(FlutterError(code: "bad_args", message: "Missing arguments", details: nil))
        return
      }
      // Off the main thread: decoding a 12 MP photo takes a moment.
      DispatchQueue.global(qos: .userInitiated).async {
        let webp = ThumbnailChannel.encodeWebP(
          source.data, maxSide: maxSide, quality: Float(quality))
        DispatchQueue.main.async {
          result(webp.map { FlutterStandardTypedData(bytes: $0) })
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: Picker (PHPicker needs no photo-library permission)

  private func pickImage(_ result: @escaping FlutterResult) {
    guard pending == nil else {
      result(FlutterError(code: "busy", message: "Already choosing a photo", details: nil))
      return
    }
    guard let presenter = ThumbnailChannel.topViewController() else {
      result(FlutterError(code: "no_screen", message: "Can't open the picker", details: nil))
      return
    }
    var config = PHPickerConfiguration()
    config.filter = .images
    config.selectionLimit = 1
    let picker = PHPickerViewController(configuration: config)
    picker.delegate = self
    pending = result
    presenter.present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    let finish = pending
    pending = nil
    guard let provider = results.first?.itemProvider else {
      finish?(nil)  // cancelled
      return
    }
    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
      DispatchQueue.main.async {
        if let data = data {
          finish?(FlutterStandardTypedData(bytes: data))
        } else {
          finish?(
            FlutterError(
              code: "read_failed", message: error?.localizedDescription ?? "Can't read photo",
              details: nil))
        }
      }
    }
  }

  private static func topViewController() -> UIViewController? {
    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
  }

  // MARK: Shrink + WebP

  /// Longest side `maxSide` px (photo orientation applied), flattened onto
  /// white, lossy WebP at `quality` 0-100. Nil if the photo can't be read.
  static func encodeWebP(_ source: Data, maxSide: Int, quality: Float) -> Data? {
    guard let src = CGImageSourceCreateWithData(source as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxSide,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
      return nil
    }
    let w = image.width
    let h = image.height
    guard w > 0, h > 0 else { return nil }

    // RGBA pixels on a white background (the lossy encoder gets no alpha).
    var rgba = [UInt8](repeating: 255, count: w * h * 4)
    let drawn: Bool = rgba.withUnsafeMutableBytes { buf in
      guard
        let ctx = CGContext(
          data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      ctx.interpolationQuality = .high
      ctx.setFillColor(UIColor.white.cgColor)
      ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }

    var config = WebPConfig()
    guard WebPConfigPreset(&config, WEBP_PRESET_PICTURE, quality) != 0 else { return nil }
    config.method = 6  // slowest, smallest: the picture is tiny anyway
    guard WebPValidateConfig(&config) != 0 else { return nil }

    var picture = WebPPicture()
    guard WebPPictureInit(&picture) != 0 else { return nil }
    picture.use_argb = 0  // YUV, lossy
    picture.width = Int32(w)
    picture.height = Int32(h)
    guard WebPPictureAlloc(&picture) != 0 else { return nil }
    defer { WebPPictureFree(&picture) }
    let imported = rgba.withUnsafeBufferPointer { px in
      WebPPictureImportRGBA(&picture, px.baseAddress, Int32(w * 4)) != 0
    }
    guard imported else { return nil }

    var writer = WebPMemoryWriter()
    WebPMemoryWriterInit(&writer)
    defer { WebPMemoryWriterClear(&writer) }
    picture.writer = WebPMemoryWrite
    let ok: Bool = withUnsafeMutablePointer(to: &writer) { ptr in
      picture.custom_ptr = UnsafeMutableRawPointer(ptr)
      return WebPEncode(&config, &picture) != 0
    }
    guard ok, let mem = writer.mem, writer.size > 0 else { return nil }
    return Data(bytes: mem, count: writer.size)
  }
}
