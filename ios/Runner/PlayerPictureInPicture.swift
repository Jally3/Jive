import AVKit
import Flutter
import UIKit

/// Reuse the AVPlayerLayer attached by video_player_avfoundation 2.8.9.
/// No second request for the stream or the loopback HLS proxy.
final class PlayerPictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
  private let registrar: FlutterPluginRegistrar
  private let channel: FlutterMethodChannel
  private var controller: AVPictureInPictureController?
  private var pending: FlutterResult?
  private var observation: NSKeyValueObservation?
  private var originalFrame = CGRect.zero
  private var restoring = false

  init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    channel = FlutterMethodChannel(
      name: "jive/picture_in_picture", binaryMessenger: registrar.messenger())
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(false) }
      switch call.method {
      case "enter":
        self.enter(call.arguments, result)
      case "stop":
        guard self.controller != nil else { return result(nil) }
        self.restoring = true
        self.controller?.stopPictureInPicture()
        if self.pending != nil { self.reset() }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func enter(_ arguments: Any?, _ result: @escaping FlutterResult) {
    guard controller == nil,
      let view = registrar.viewController?.viewIfLoaded, view.window != nil,
      let args = arguments as? [String: NSNumber],
      let x = args["x"], let y = args["y"], let width = args["width"], let height = args["height"]
    else { return result(false) }

    let layers = (view.layer.sublayers ?? []).compactMap { $0 as? AVPlayerLayer }
      .filter { $0.player?.currentItem?.status == .readyToPlay }
    // Never guess which stream to present while a previous player is being disposed.
    guard layers.count == 1, let layer = layers.first else { return result(false) }
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      return result(FlutterError(code: "unsupported", message: nil, details: nil))
    }
    guard let pip = AVPictureInPictureController(playerLayer: layer) else { return result(false) }
    do {
      try AVAudioSession.sharedInstance().setActive(true)
    } catch {
      return result(false)
    }

    originalFrame = layer.frame
    let frame = CGRect(x: x.doubleValue, y: y.doubleValue, width: width.doubleValue,
                       height: height.doubleValue).intersection(view.bounds)
    guard !frame.isEmpty else { return result(false) }
    setFrame(frame, on: layer)
    controller = pip
    pending = result
    pip.delegate = self
    observation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) {
      [weak self] pip, _ in
      DispatchQueue.main.async {
        guard let self, self.controller === pip, self.observation != nil,
          pip.isPictureInPicturePossible else { return }
        self.observation = nil
        pip.startPictureInPicture()
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak pip] in
      guard let self, let pip, self.controller === pip, self.pending != nil else { return }
      pip.stopPictureInPicture()
      self.reset()
    }
  }

  private func setFrame(_ frame: CGRect, on layer: AVPlayerLayer) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.frame = frame
    CATransaction.commit()
  }

  private func reset() {
    observation = nil
    if let layer = controller?.playerLayer { setFrame(originalFrame, on: layer) }
    controller?.delegate = nil
    controller = nil
    restoring = false
    pending?(false)
    pending = nil
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ pip: AVPictureInPictureController) {
    guard controller === pip else { return }
    pending?(true)
    pending = nil
  }

  func pictureInPictureController(_ pip: AVPictureInPictureController,
                                 failedToStartPictureInPictureWithError error: Error) {
    if controller === pip { reset() }
  }

  func pictureInPictureController(
    _ pip: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void
  ) {
    restoring = true
    completion(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ pip: AVPictureInPictureController) {
    guard controller === pip else { return }
    let player = pip.playerLayer.player
    let playing = restoring && (player?.rate ?? 0) > 0
    if !restoring { player?.pause() }
    reset()
    channel.invokeMethod("exit", arguments: playing)
  }
}
