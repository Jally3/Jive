import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var pictureInPicture: PlayerPictureInPicture?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    DownloadPresentation.shared.install()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    if identifier == BackgroundDownloads.identifier {
      BackgroundDownloads.shared.reconnect(completionHandler)
    } else {
      super.application(application, handleEventsForBackgroundURLSession: identifier,
                        completionHandler: completionHandler)
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "JivePictureInPicture") {
      pictureInPicture = PlayerPictureInPicture(registrar: registrar)
    }

    DownloadPresentation.shared.register(engineBridge.applicationRegistrar.messenger())
    BackgroundDownloads.shared.register(engineBridge.applicationRegistrar.messenger())
    let transparencyChannel = FlutterEventChannel(
      name: "jive/reduce_transparency",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    transparencyChannel.setStreamHandler(ReduceTransparencyStream())

    let deviceChannel = FlutterMethodChannel(
      name: "jive/device_status",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    deviceChannel.setMethodCallHandler { call, result in
      guard call.method == "batterySnapshot" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let device = UIDevice.current
      let wasMonitoring = device.isBatteryMonitoringEnabled
      device.isBatteryMonitoringEnabled = true
      defer { device.isBatteryMonitoringEnabled = wasMonitoring }
      result([
        "level": device.batteryState == .unknown ? -1 : Int(device.batteryLevel * 100),
        "charging": device.batteryState == .charging,
      ])
    }

    let channel = FlutterMethodChannel(
      name: "jive/cache",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { call, result in
      let fileManager = FileManager.default
      let url = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
      switch call.method {
      case "totalCapacityBytes":
        if let value = try? url?.resourceValues(
          forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity {
          result(Int64(value))
        } else {
          result(nil)
        }
      case "availableBytes":
        if let value = try? url?.resourceValues(
          forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage {
          result(Int64(value))
        } else {
          result(0)
        }
      case "platformCacheLimitBytes":
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

private final class ReduceTransparencyStream: NSObject, FlutterStreamHandler {
  private var observer: NSObjectProtocol?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    stopObserving()
    observer = NotificationCenter.default.addObserver(
      forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil,
      queue: .main
    ) { _ in
      events(UIAccessibility.isReduceTransparencyEnabled)
    }
    events(UIAccessibility.isReduceTransparencyEnabled)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stopObserving()
    return nil
  }

  private func stopObserving() {
    if let observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
  }

  deinit {
    stopObserving()
  }
}
