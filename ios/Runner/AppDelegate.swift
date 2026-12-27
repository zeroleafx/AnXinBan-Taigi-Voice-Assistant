import MediaPlayer
import AVFoundation
import Flutter
import UIKit
import UserNotifications
import Network
import AuthenticationServices

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, ASWebAuthenticationPresentationContextProviding {
  private var authSession: ASWebAuthenticationSession?
  private var authWindow: UIWindow?

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    return authWindow!
  }
  private let recognizer = BreezeRecognizer()
  private var quickTalk: QuickTalkWidgetBridge?
  private var torchWatch: NSKeyValueObservation?
  private var torchDeactivating: NSObjectProtocol?

  // Model lifetime and inference share the same serial queue.
  private var modelIdleRelease: DispatchWorkItem?
  private var speechInBackground = false

  private func releaseSpeechModel() {
    modelIdleRelease?.cancel()
    modelIdleRelease = nil
    recognizer.releaseModel()
  }

  @objc private func handleSpeechMemoryPressure(_ notification: Notification) {
    let enteredBackground = notification.name == UIApplication.didEnterBackgroundNotification
    speechQueue.async {
      if enteredBackground { self.speechInBackground = true }
      self.releaseSpeechModel()
    }
  }

  @objc private func resumeSpeech(_ notification: Notification) {
    speechQueue.async { self.speechInBackground = false }
  }

  private func scheduleSpeechModelRelease() {
    if speechInBackground {
      releaseSpeechModel()
      return
    }
    let release = DispatchWorkItem { [weak self] in
      self?.releaseSpeechModel()
    }
    modelIdleRelease = release
    speechQueue.asyncAfter(deadline: .now() + 20, execute: release)
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    for name in [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(handleSpeechMemoryPressure(_:)), name: name, object: nil
      )
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(resumeSpeech(_:)),
      name: UIApplication.willEnterForegroundNotification, object: nil
    )
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let widget = engineBridge.pluginRegistry.registrar(forPlugin: "QuickTalkWidget") {
      let bridge = QuickTalkWidgetBridge(messenger: widget.messenger())
      // Taps on the home-screen widget open the app with its links.
      widget.addSceneDelegate(bridge)
      quickTalk = bridge
    }
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BreezeSpeech") else { return }
    let authChannel = FlutterMethodChannel(name: "anxinban/auth", binaryMessenger: registrar.messenger())
    authChannel.setMethodCallHandler { [weak self] call, reply in
      guard call.method == "signIn" else { reply(FlutterMethodNotImplemented); return }
      guard let self else { return }
      guard self.authSession == nil else {
        reply(FlutterError(code: "auth_busy", message: "登入正在進行中", details: nil)); return
      }
      guard let args = call.arguments as? [String: Any],
            let raw = args["url"] as? String, let url = URL(string: raw),
            url.scheme == "https",
            url.host == "ewiszwajtzaamswjoosb.supabase.co",
            let window = UIApplication.shared.connectedScenes
              .compactMap({ $0 as? UIWindowScene })
              .filter({ $0.activationState == .foregroundActive })
              .flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) else {
        reply(FlutterError(code: "auth_unavailable", message: "無法開啟登入視窗", details: nil)); return
      }
      self.authWindow = window
      let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "com.anxinban.app") { [weak self] callback, error in
        DispatchQueue.main.async {
          self?.authSession = nil
          self?.authWindow = nil
          if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
            reply(nil)
          } else if error != nil {
            reply(FlutterError(code: "auth_failed", message: "登入未完成，請再試一次", details: nil))
          } else if let callback, callback.host == "login-callback" {
            reply(callback.absoluteString)
          } else {
            reply(FlutterError(code: "auth_callback", message: "登入回傳網址不正確", details: nil))
          }
        }
      }
      session.presentationContextProvider = self
      self.authSession = session
      if !session.start() {
        self.authSession = nil
        self.authWindow = nil
        reply(FlutterError(code: "auth_start", message: "無法開始登入", details: nil))
      }
    }
    registerTorch(registrar.messenger())
    registerBge(registrar.messenger())
    DeviceControls.register(registrar.messenger())
    let channel = FlutterMethodChannel(name: "anxinban/breeze", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, reply in
      if call.method == "downloadEnvironment" {
        do {
          let url = try self.recognizer.modelURL().deletingLastPathComponent()
          let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
          let available = values.volumeAvailableCapacityForImportantUsage ?? 0
          let monitor = NWPathMonitor()
          monitor.pathUpdateHandler = { path in
            monitor.pathUpdateHandler = nil
            monitor.cancel()
            let network = path.status != .satisfied ? "none" :
              (path.isExpensive || path.isConstrained ? "metered" : "unmetered")
            reply(["network": network, "availableBytes": available])
          }
          monitor.start(queue: .main)
        } catch {
          reply(FlutterError(code: "storage", message: "無法檢查手機儲存空間。", details: nil))
        }
        return
      }
      if call.method == "modelPath" {
        do { reply(try self.recognizer.modelURL().path) }
        catch { reply(FlutterError(code: "storage", message: error.localizedDescription, details: nil)) }
        return
      }
      guard call.method == "transcribe", let path = call.arguments as? String else {
        reply(FlutterMethodNotImplemented)
        return
      }
      let asset = AVURLAsset(url: URL(fileURLWithPath: path))
      asset.loadTracks(withMediaType: .audio) { tracks, error in
        speechQueue.async {
          do {
            if let error { throw error }
            guard let track = tracks?.first else { throw SpeechError("錄音沒有音軌。") }
            self.modelIdleRelease?.cancel()
            defer { self.scheduleSpeechModelRelease() }
            let text = try self.recognizer.transcribe(asset, track: track)
            DispatchQueue.main.async { reply(text) }
          } catch {
            DispatchQueue.main.async { reply(FlutterError(code: "speech", message: error.localizedDescription, details: nil)) }
          }
        }
      }
    }
  }

  private func registerBge(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "anxinban/bge", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      guard call.method == "embed" else { reply(FlutterMethodNotImplemented); return }
      guard let self, let args = call.arguments as? [String: Any],
            let ids = args["ids"] as? [NSNumber], let mask = args["mask"] as? [NSNumber],
            ids.count == 512, mask.count == 512,
            ids.allSatisfy({ (0...21127).contains($0.intValue) }),
            mask.allSatisfy({ (0...1).contains($0.intValue) }) else {
        reply(FlutterError(code: "bge_input", message: "Invalid encoder input", details: nil))
        return
      }
      speechQueue.async {
        do {
          self.releaseSpeechModel()
          let embedding = try autoreleasepool { try BgeEncoder.embed(ids: ids, mask: mask) }
          DispatchQueue.main.async { reply(embedding) }
        } catch {
          DispatchQueue.main.async {
            reply(FlutterError(code: "bge", message: "Guide encoder unavailable", details: nil))
          }
        }
      }
    }
  }

  // The flashlight on "anxinban/torch". Every call is answered exactly once,
  // and "isOn" reads the light itself, so a switch from the control centre
  // shows up in the app.
  private func registerTorch(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "anxinban/torch", binaryMessenger: messenger)
    if let device = AVCaptureDevice.default(for: .video), device.hasTorch {
      // While the app still asks for the light, iOS lights it again when the
      // app comes back. So when it goes dark outside the app (control centre)
      // or the app leaves the screen, stop asking: off then stays off.
      torchWatch = device.observe(\.isTorchActive, options: [.new]) { device, change in
        guard change.newValue == false else { return }
        DispatchQueue.main.async {
          if device.torchMode == .on && !device.isTorchActive {
            AppDelegate.stopAskingForTorch(device)
          }
        }
      }
      // System panels can deactivate the app without backgrounding it.
      // Turn off our torch request before the system UI takes control.
      // This also turns our light off for other interruptions, such as locking.
      if let old = torchDeactivating { NotificationCenter.default.removeObserver(old) }
      torchDeactivating = NotificationCenter.default.addObserver(
        forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
      ) { _ in
        if device.torchMode == .on { AppDelegate.stopAskingForTorch(device) }
      }
    }
    channel.setMethodCallHandler { call, reply in
      guard call.method == "set" || call.method == "isOn" else {
        reply(FlutterMethodNotImplemented)
        return
      }
      guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
        reply(call.method == "set" ? false : nil)
        return
      }
      if call.method == "isOn" {
        // The light itself, which also follows the control centre; torchMode
        // is only what this app last asked for.
        reply(device.isTorchActive)
        return
      }
      let on = call.arguments as? Bool ?? false
      do {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if on {
          // Unavailable while the phone is too hot or the camera is busy.
          guard device.isTorchAvailable else {
            reply(false)
            return
          }
          try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
        } else {
          device.torchMode = .off
        }
        reply(true)
      } catch {
        reply(false)
      }
    }
  }

  private static func stopAskingForTorch(_ device: AVCaptureDevice) {
    do {
      try device.lockForConfiguration()
      device.torchMode = .off
      device.unlockForConfiguration()
    } catch {
      // Left as it is; the app's next switch reports any problem.
    }
  }
}

private let speechQueue = DispatchQueue(label: "anxinban.breeze", qos: .userInitiated)

private final class DeviceControls: NSObject {
  private weak var screen: UIScreen?
  private var original: CGFloat?
  private var last: CGFloat?

  static func register(_ messenger: FlutterBinaryMessenger) {
    let controls = DeviceControls()
    NotificationCenter.default.addObserver(controls, selector: #selector(restore),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    FlutterMethodChannel(name: "anxinban/controls", binaryMessenger: messenger)
      .setMethodCallHandler { call, reply in controls.handle(call.method, reply) }
  }

  @objc private func restore() {
    if let screen, let original, let last, abs(screen.brightness - last) < 0.01 {
      screen.brightness = original
    }
    original = nil
    last = nil
  }

  private func handle(_ action: String, _ reply: @escaping FlutterResult) {
    guard let window = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene }).filter({ $0.activationState == .foregroundActive })
      .flatMap({ $0.windows }).first(where: { $0.isKeyWindow }),
      let root = window.rootViewController, root.presentedViewController == nil,
      let display = window.windowScene?.screen else { reply("error"); return }
    switch action {
    case "brightnessReset":
      restore()
      reply("ok")
    case "brightnessUp", "brightnessDown":
      let current = display.brightness
      let next = action == "brightnessUp" ? min(1, current + 0.15) : min(current, max(0.1, current - 0.15))
      guard next != current else { reply("limit"); return }
      if last == nil || abs((last ?? current) - current) > 0.01 { original = current }
      screen = display
      display.brightness = next
      last = display.brightness
      reply("ok")
    case "volumeUp", "volumeDown":
      let panel = VolumePanel()
      panel.title = action == "volumeUp" ? "向右滑動，調大音量" : "向左滑動，調小音量"
      panel.sheetPresentationController?.detents = [.medium()]
      root.present(panel, animated: true) { reply("slider") }
    case "magnifier":
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async {
          guard granted else { reply("denied"); return }
          guard root.view.window != nil, root.presentedViewController == nil,
                let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                let input = try? AVCaptureDeviceInput(device: camera)
          else { reply("error"); return }
          let magnifier = MagnifierPanel()
          guard magnifier.session.canAddInput(input) else { reply("error"); return }
          magnifier.session.addInput(input)
          magnifier.camera = camera
          magnifier.modalPresentationStyle = .fullScreen
          root.present(magnifier, animated: true) { reply("ok") }
        }
      }
    default: reply(FlutterMethodNotImplemented)
    }
  }
}

private func controlButton(_ title: String, action: @escaping () -> Void) -> UIButton {
  var config = UIButton.Configuration.filled()
  config.baseBackgroundColor = UIColor(red: 0.13, green: 0.42, blue: 0.28, alpha: 1)
  config.cornerStyle = .large
  let button = UIButton(configuration: config, primaryAction: UIAction(title: title) { _ in action() })
  button.titleLabel?.font = .preferredFont(forTextStyle: .title2)
  button.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
  return button
}

private final class VolumePanel: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .title2)
    label.text = title
    label.numberOfLines = 0
    label.textAlignment = .center
    let slider = MPVolumeView()
    slider.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let close = controlButton("完成") { [weak self] in self?.dismiss(animated: true) }
    let stack = UIStackView(arrangedSubviews: [label, slider, close])
    stack.axis = .vertical
    stack.spacing = 24
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28)
    ])
  }
}

private final class MagnifierPanel: UIViewController {
  let session = AVCaptureSession()
  var camera: AVCaptureDevice!
  private let queue = DispatchQueue(label: "anxinban.magnifier")
  private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
  private let bar = UIStackView()
  private var factors = [UIButton]()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    preview.videoGravity = .resizeAspectFill
    view.layer.addSublayer(preview)
    bar.distribution = .fillEqually
    bar.spacing = 8
    bar.translatesAutoresizingMaskIntoConstraints = false
    for factor in [1, 2, 4] {
      let button = controlButton("\(factor)×") { [weak self] in self?.zoom(factor) }
      button.tag = factor
      button.isEnabled = CGFloat(factor) <= camera.activeFormat.videoMaxZoomFactor
      factors.append(button)
      bar.addArrangedSubview(button)
    }
    bar.addArrangedSubview(controlButton("關閉") { [weak self] in self?.dismiss(animated: true) })
    view.addSubview(bar)
    NSLayoutConstraint.activate([
      bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
      bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
    ])
    zoom(camera.activeFormat.videoMaxZoomFactor >= 2 ? 2 : 1)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    preview.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(0, bar.frame.minY - 12))
  }

  private func zoom(_ factor: Int) {
    guard let camera, (try? camera.lockForConfiguration()) != nil else { return }
    defer { camera.unlockForConfiguration() }
    camera.videoZoomFactor = min(CGFloat(factor), camera.activeFormat.videoMaxZoomFactor)
    for button in factors {
      button.isSelected = button.tag == factor
      button.configuration?.baseBackgroundColor = button.isSelected ? .systemBlue : .systemGreen
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    queue.async { [session] in session.startRunning() }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    queue.async { [session] in session.stopRunning() }
  }
}
