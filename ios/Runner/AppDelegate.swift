import AuthenticationServices
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let registry = engineBridge.pluginRegistry
    if let registrar = registry.registrar(forPlugin: "SecurityScopedFile") {
      SecurityScopedFilePlugin.register(with: registrar)
    }
    if let registrar = registry.registrar(forPlugin: "RecoveryProcessIdentity") {
      RecoveryProcessIdentityPlugin.register(with: registrar)
    }
    if let registrar = registry.registrar(forPlugin: "RecoveryPluginAdmission") {
      PluginAdmission.register(with: registrar, registry: registry)
    }
  }
}

final class DecentOAuthBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
  private static let registeredScheme = "com.decentespresso.decaid"
  private static let registeredPath = "/oauth2redirect"
  private static let websiteSignOutURL = "https://decentespresso.com/support/logout"

  private final class Attempt {
    let id: Int
    let state: String
    let session: ASWebAuthenticationSession

    init(id: Int, state: String, session: ASWebAuthenticationSession) {
      self.id = id
      self.state = state
      self.session = session
    }
  }

  private let browserChannel: FlutterMethodChannel
  private let storeChannel: FlutterMethodChannel
  private var attempt: Attempt?
  private var signOutSession: ASWebAuthenticationSession?
  private var signOutGeneration = 0

  init(messenger: FlutterBinaryMessenger) {
    browserChannel = FlutterMethodChannel(
      name: "com.decentespresso.decaid/oauth_browser",
      binaryMessenger: messenger
    )
    storeChannel = FlutterMethodChannel(
      name: "com.decentespresso.decaid/oauth_store",
      binaryMessenger: messenger
    )
    super.init()
    browserChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "browser_unavailable", message: nil, details: nil))
        return
      }
      switch call.method {
      case "start":
        result(self.start(call.arguments))
      case "signOut":
        result(self.signOut(call.arguments))
      case "close":
        self.close(attemptID: Self.attemptID(call.arguments))
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    storeChannel.setMethodCallHandler { call, result in
      guard call.method == "commit" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(true)
    }
  }

  private static func attemptID(_ arguments: Any?) -> Int? {
    guard let arguments = arguments as? [String: Any] else { return nil }
    return arguments["attempt"] as? Int
  }

  private func start(_ arguments: Any?) -> Bool {
    guard let arguments = arguments as? [String: Any],
      let id = arguments["attempt"] as? Int,
      id > 0,
      let authorization = (arguments["authorizationUri"] as? String)
        .flatMap(URL.init(string:)),
      authorization.scheme?.lowercased() == "https",
      let redirect = (arguments["redirectUri"] as? String).flatMap(URL.init(string:)),
      redirect.scheme == Self.registeredScheme,
      redirect.path == Self.registeredPath,
      redirect.host == nil,
      redirect.query == nil,
      let state = arguments["state"] as? String,
      !state.isEmpty
    else {
      return false
    }
    close(attemptID: nil)
    cancelSignOut()
    let session = ASWebAuthenticationSession(
      url: authorization,
      callbackURLScheme: Self.registeredScheme
    ) { [weak self] callback, error in
      self?.finish(attemptID: id, callback: callback, error: error)
    }
    session.presentationContextProvider = self
    attempt = Attempt(id: id, state: state, session: session)
    guard session.start() else {
      attempt = nil
      return false
    }
    return true
  }

  private func finish(attemptID id: Int, callback: URL?, error: Error?) {
    guard let current = attempt, current.id == id else { return }
    attempt = nil
    let failure = error as NSError?
    if failure?.domain == ASWebAuthenticationSessionErrorDomain,
      failure?.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
    {
      send(id, status: "cancelled", callback: nil)
      return
    }
    if failure != nil {
      send(id, status: "failed", callback: nil)
      return
    }
    guard let callback = callback else {
      send(id, status: "cancelled", callback: nil)
      return
    }
    guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
      components.scheme == Self.registeredScheme,
      components.path == Self.registeredPath,
      components.host == nil,
      components.fragment == nil,
      let state = (components.queryItems ?? []).filter({ $0.name == "state" }).first?.value,
      state == current.state
    else {
      send(id, status: "rejected", callback: nil)
      return
    }
    send(id, status: "callback", callback: callback.absoluteString)
  }

  private func close(attemptID id: Int?) {
    guard let current = attempt else { return }
    if let id = id, id != current.id { return }
    attempt = nil
    current.session.cancel()
  }

  private func cancelSignOut() {
    signOutGeneration += 1
    signOutSession?.cancel()
    signOutSession = nil
  }

  private func signOut(_ arguments: Any?) -> Bool {
    guard let arguments = arguments as? [String: Any],
      let uri = (arguments["uri"] as? String).flatMap(URL.init(string:)),
      uri.absoluteString == Self.websiteSignOutURL
    else {
      return false
    }
    cancelSignOut()
    let generation = signOutGeneration
    let session = ASWebAuthenticationSession(
      url: uri,
      callbackURLScheme: Self.registeredScheme
    ) { [weak self] _, _ in
      guard let self = self, self.signOutGeneration == generation else { return }
      self.signOutSession = nil
    }
    session.presentationContextProvider = self
    session.prefersEphemeralWebBrowserSession = false
    signOutSession = session
    guard session.start() else {
      signOutSession = nil
      return false
    }
    return true
  }

  private func send(_ id: Int, status: String, callback: String?) {
    var payload: [String: Any] = ["attempt": id, "status": status]
    if let callback = callback {
      payload["callback"] = callback
    }
    browserChannel.invokeMethod("oauthResult", arguments: payload)
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    if let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) {
      return window
    }
    for scene in scenes {
      if let window = scene.windows.first {
        return window
      }
    }
    if let scene = scenes.first {
      return UIWindow(windowScene: scene)
    }
    return ASPresentationAnchor()
  }
}

/// Defers the generated plugin registrant until Dart asks for normal startup.
///
/// Only the app-owned recovery channels attach at engine creation, so a blocked
/// or uncertain recovery state never reaches a plugin's attach-time SDK
/// initialisation. The generated registrant stays the single plugin list, and an
/// engine that was already admitted answers success, so repeated calls are safe.
final class PluginAdmission {
  private static let lock = NSLock()
  private static var admittedEngines = Set<ObjectIdentifier>()

  private let registry: FlutterPluginRegistry
  private let registrar: FlutterPluginRegistrar
  private var oauthBrowser: DecentOAuthBrowser?

  private init(registrar: FlutterPluginRegistrar, registry: FlutterPluginRegistry) {
    self.registrar = registrar
    self.registry = registry
  }

  static func register(
    with registrar: FlutterPluginRegistrar,
    registry: FlutterPluginRegistry
  ) {
    let admission = PluginAdmission(registrar: registrar, registry: registry)
    let channel = FlutterMethodChannel(
      name: "com.reaprime/recovery_plugins",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      admission.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "admitPlugins" else {
      result(FlutterMethodNotImplemented)
      return
    }
    admitPlugins()
    result(nil)
  }

  private func admitPlugins() {
    Self.lock.lock()
    defer { Self.lock.unlock() }
    let engine = ObjectIdentifier(registry as AnyObject)
    guard !Self.admittedEngines.contains(engine) else { return }
    GeneratedPluginRegistrant.register(with: registry)
    oauthBrowser = DecentOAuthBrowser(messenger: registrar.messenger())
    Self.admittedEngines.insert(engine)
  }
}

/// Process-level identity for new-owner recovery ownership.
///
/// The kernel start time of this process is the same for every Flutter engine in
/// the process and differs after a relaunch, so recovery state can be owned by
/// exactly one engine without depending on Dart isolate state. When the kernel
/// cannot report it the channel fails instead of inventing an identity.
enum RecoveryProcessIdentity {
  static func value() -> String? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    let status = sysctl(&mib, u_int(mib.count), &info, &size, nil, 0)
    guard status == 0, size == MemoryLayout<kinfo_proc>.stride else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    guard start.tv_sec != 0 else { return nil }
    return "darwin:\(info.kp_proc.p_pid):\(start.tv_sec).\(start.tv_usec)"
  }
}

class RecoveryProcessIdentityPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.reaprime/recovery_identity",
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(RecoveryProcessIdentityPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "processSessionId" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let identity = RecoveryProcessIdentity.value() else {
      result(FlutterError(
        code: "UNAVAILABLE",
        message: "process start time is unavailable",
        details: nil
      ))
      return
    }
    result(identity)
  }
}

class SecurityScopedFilePlugin: NSObject, FlutterPlugin {
  private static var active: [String: URL] = [:]

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.reaprime/security_scoped",
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(SecurityScopedFilePlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let path = call.arguments as? String else {
      result(FlutterError(code: "badArguments", message: "expected path string", details: nil))
      return
    }
    let url = URL(fileURLWithPath: path)
    switch call.method {
    case "startAccessing":
      guard Self.active[path] == nil else {
        result(true)
        return
      }
      let ok = url.startAccessingSecurityScopedResource()
      if ok {
        Self.active[path] = url
      }
      result(ok)
    case "stopAccessing":
      if let url = Self.active.removeValue(forKey: path) {
        url.stopAccessingSecurityScopedResource()
      }
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
