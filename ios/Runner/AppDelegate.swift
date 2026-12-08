import AVFoundation
import Flutter
import NearbyConnections
import UIKit
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var mesh: MeshBridge?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    mesh = MeshBridge(messenger: engineBridge.applicationRegistrar.messenger())
  }
}

private final class MeshBridge: NSObject, FlutterStreamHandler {
  private static let service = "com.devicemesh.toolbox.v2"
  private static let packetLimit = 20 * 1024 * 1024 + 25

  private let methods: FlutterMethodChannel
  private let events: FlutterEventChannel
  private var sink: FlutterEventSink?
  private var manager: ConnectionManager?
  private var advertiser: Advertiser?
  private var discoverer: Discoverer?
  private var known = [EndpointID: String]()
  private var verification: (peer: EndpointID, decide: (Bool) -> Void)?
  private var approved: EndpointID?
  private var pending: EndpointID?
  private var connected = Set<EndpointID>()
  private var maxPeers = 1
  private struct TransferKey: Hashable {
    let peer: EndpointID
    let payload: PayloadID
  }
  private var outgoing = [TransferKey: FlutterResult]()
  private var incoming = [TransferKey: URL]()
  private let queue = DispatchQueue(label: "com.devicemesh.device")
  private let fileManager = FileManager.default

  init(messenger: FlutterBinaryMessenger) {
    methods = FlutterMethodChannel(name: "devicemesh/device", binaryMessenger: messenger)
    events = FlutterEventChannel(name: "devicemesh/events", binaryMessenger: messenger)
    super.init()
    methods.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    events.setStreamHandler(self)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError? {
    sink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  private var name: Data { Data("DeviceMesh · iPhone".utf8) }
  private var torch: AVCaptureDevice? {
    let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    return device?.hasTorch == true ? device : nil
  }

  private func emit(_ type: String, _ fields: [String: Any] = [:]) {
    var message = fields
    message["type"] = type
    sink?(message)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let endpoint = args["peer"] as? String
    switch call.method {
    case "host", "join":
      start(host: call.method == "host", maxPeers: args["maxPeers"] as? Int ?? 1, result: result)
    case "connect":
      guard let endpoint, pending == nil, connected.isEmpty, known[endpoint] != nil, let discoverer else {
        return result(Self.error("Host is unavailable"))
      }
      pending = endpoint
      discoverer.requestConnection(to: endpoint, using: name) { error in
        DispatchQueue.main.async { result(error.map { Self.error($0.localizedDescription) }) }
      }
    case "confirm":
      guard let request = verification, request.peer == endpoint else {
        return result(Self.error("Pairing expired"))
      }
      verification = nil
      let accept = args["accept"] as? Bool == true
      approved = accept ? endpoint : nil
      request.decide(accept)
      result(nil)
    case "end":
      end()
      result(nil)
    case "hasTorch":
      result(torch != nil)
    case "torch":
      setTorch(args["on"] as? Bool == true, result: result)
    case "send":
      guard let endpoint, connected.contains(endpoint), let manager,
            let bytes = args["bytes"] as? FlutterStandardTypedData else {
        return result(Self.error("The peer disconnected"))
      }
      _ = manager.send(bytes.data, to: [endpoint]) { error in
        DispatchQueue.main.async { result(error.map { Self.error($0.localizedDescription) }) }
      }
    case "file":
      guard let endpoint, connected.contains(endpoint), let manager,
            let path = args["path"] as? String else {
        return result(Self.error("The peer disconnected"))
      }
      let url = URL(fileURLWithPath: path)
      guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size > 0, size <= Self.packetLimit else {
        return result(Self.error("Invalid image size"))
      }
      let identifier = PayloadID.unique()
      let key = TransferKey(peer: endpoint, payload: identifier)
      outgoing[key] = result
      _ = manager.sendResource(at: url, withName: url.lastPathComponent, to: [endpoint], id: identifier) {
        [weak self] error in
        guard let error else { return }
        DispatchQueue.main.async {
          self?.outgoing.removeValue(forKey: key)?(Self.error(error.localizedDescription))
        }
      }
    case "ocr":
      guard let path = args["path"] as? String else { return result(Self.error("No image")) }
      readImage(path, result: result)
    case "export":
      guard let path = args["path"] as? String else { return result(Self.error("No PDF")) }
      sharePDF(path, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(host: Bool, maxPeers: Int, result: @escaping FlutterResult) {
    end()
    self.maxPeers = host ? min(max(maxPeers, 1), 4) : 1
    let next = ConnectionManager(serviceID: Self.service, strategy: .star)
    next.delegate = self
    manager = next
    let completion: (Error?) -> Void = { error in
      DispatchQueue.main.async { result(error.map { Self.error($0.localizedDescription) }) }
    }
    if host {
      let source = Advertiser(connectionManager: next)
      source.delegate = self
      advertiser = source
      source.startAdvertising(using: name, completionHandler: completion)
    } else {
      let source = Discoverer(connectionManager: next)
      source.delegate = self
      discoverer = source
      source.startDiscovery(completionHandler: completion)
    }
  }

  private func end() {
    verification?.decide(false)
    verification = nil
    approved = nil
    if let pending { manager?.disconnect(from: pending) }
    pending = nil
    for peer in connected { manager?.disconnect(from: peer) }
    connected.removeAll()
    known.removeAll()
    advertiser?.stopAdvertising()
    discoverer?.stopDiscovery()
    advertiser = nil
    discoverer = nil
    manager = nil
    clearTransfers()
  }

  private func clearTransfers(peer: EndpointID? = nil) {
    for key in outgoing.keys.filter({ peer == nil || $0.peer == peer }) {
      outgoing.removeValue(forKey: key)?(Self.error("The peer disconnected"))
    }
    for key in incoming.keys.filter({ peer == nil || $0.peer == peer }) {
      if let file = incoming.removeValue(forKey: key) {
        try? fileManager.removeItem(at: file)
      }
    }
  }

  private func setTorch(_ enabled: Bool, result: @escaping FlutterResult) {
    guard let torch else { return result(Self.error("This device has no torch")) }
    if enabled && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          if granted { self?.setTorch(true, result: result) }
          else { result(Self.error("Camera permission is required to use the torch")) }
        }
      }
      return
    }
    do {
      try torch.lockForConfiguration()
      defer { torch.unlockForConfiguration() }
      torch.torchMode = enabled ? .on : .off
      result(nil)
    } catch {
      result(Self.error(error.localizedDescription))
    }
  }

  private func readImage(_ path: String, result: @escaping FlutterResult) {
    queue.async {
      do {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let url = URL(fileURLWithPath: path)
        let handler = VNImageRequestHandler(url: url)
        try handler.perform([request])
        let lines: [[Any]] = (request.results ?? []).compactMap { observation in
          guard let text = observation.topCandidates(1).first?.string else { return nil }
          let bounds = observation.boundingBox
          return [text, Double(bounds.minX), Double(1 - bounds.maxY),
                  Double(bounds.width), Double(bounds.height)]
        }
        let text = lines.compactMap { $0.first as? String }.joined(separator: "\n")
        DispatchQueue.main.async { result(["text": text, "lines": lines]) }
      } catch {
        DispatchQueue.main.async { result(Self.error(error.localizedDescription)) }
      }
    }
  }

  private func sharePDF(_ path: String, result: @escaping FlutterResult) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow),
          var presenter = window.rootViewController else {
      return result(Self.error("No window for export"))
    }
    while let presented = presenter.presentedViewController { presenter = presented }
    let share = UIActivityViewController(
      activityItems: [URL(fileURLWithPath: path)], applicationActivities: nil)
    share.popoverPresentationController?.sourceView = presenter.view
    if let bounds = presenter.view?.bounds {
      share.popoverPresentationController?.sourceRect =
        CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
    }
    share.completionWithItemsHandler = { _, completed, _, error in
      if let error { result(Self.error(error.localizedDescription)) }
      else if completed { result(nil) }
      else { result(Self.error("Export cancelled")) }
    }
    presenter.present(share, animated: true)
  }

  private static func error(_ message: String) -> FlutterError {
    FlutterError(code: "device", message: message, details: nil)
  }
}

extension MeshBridge: AdvertiserDelegate, DiscovererDelegate, ConnectionManagerDelegate {
  func advertiser(_ advertiser: Advertiser, didReceiveConnectionRequestFrom endpointID: EndpointID,
                  with context: Data, connectionRequestHandler: @escaping (Bool) -> Void) {
    guard advertiser === self.advertiser, connected.count < maxPeers,
          !connected.contains(endpointID), pending == nil else {
      connectionRequestHandler(false)
      return
    }
    known[endpointID] = String(data: context, encoding: .utf8) ?? "Nearby phone"
    pending = endpointID
    // This begins code verification. The pairing itself is accepted only in confirm().
    connectionRequestHandler(true)
  }

  func discoverer(_ discoverer: Discoverer, didFind endpointID: EndpointID, with context: Data) {
    guard discoverer === self.discoverer else { return }
    let label = String(data: context, encoding: .utf8) ?? "Nearby phone"
    known[endpointID] = label
    emit("found", ["peer": endpointID, "name": label])
  }

  func discoverer(_ discoverer: Discoverer, didLose endpointID: EndpointID) {
    guard discoverer === self.discoverer else { return }
    emit("lost", ["peer": endpointID])
  }

  func connectionManager(_ connectionManager: ConnectionManager, didReceive verificationCode: String,
                         from endpointID: EndpointID, verificationHandler: @escaping (Bool) -> Void) {
    guard manager === connectionManager, pending == endpointID,
          connected.count < maxPeers, verification == nil, approved == nil else {
      verificationHandler(false)
      return
    }
    verification = (endpointID, verificationHandler)
    emit("pair", ["peer": endpointID, "code": verificationCode,
                  "name": known[endpointID] ?? "Nearby phone"])
  }

  func connectionManager(_ connectionManager: ConnectionManager, didChangeTo state: ConnectionState,
                         for endpointID: EndpointID) {
    guard manager === connectionManager else { return }
    switch state {
    case .connecting: break
    case .connected:
      guard approved == endpointID else {
        connectionManager.disconnect(from: endpointID)
        return
      }
      approved = nil
      pending = nil
      connected.insert(endpointID)
      discoverer?.stopDiscovery()
      emit("connected", ["peer": endpointID, "name": known[endpointID] ?? "Nearby phone"])
    case .rejected:
      rejectPending(endpointID)
    case .disconnected:
      if connected.remove(endpointID) != nil {
        known.removeValue(forKey: endpointID)
        emit("disconnected", ["peer": endpointID])
        clearTransfers(peer: endpointID)
      } else {
        rejectPending(endpointID)
      }
    }
  }

  private func rejectPending(_ peer: EndpointID) {
    guard pending == peer else { return }
    pending = nil
    approved = nil
    verification = nil
    emit("rejected", ["peer": peer])
  }

  func connectionManager(_ connectionManager: ConnectionManager, didReceive data: Data,
                         withID payloadID: PayloadID, from endpointID: EndpointID) {
    guard manager === connectionManager, connected.contains(endpointID) else { return }
    emit("data", ["peer": endpointID, "bytes": FlutterStandardTypedData(bytes: data)])
  }

  func connectionManager(_ connectionManager: ConnectionManager, didReceive stream: InputStream,
                         withID payloadID: PayloadID, from endpointID: EndpointID,
                         cancellationToken token: CancellationToken) {
    token.cancel()
  }

  func connectionManager(_ connectionManager: ConnectionManager, didStartReceivingResourceWithID payloadID: PayloadID,
                         from endpointID: EndpointID, at localURL: URL, withName name: String,
                         cancellationToken token: CancellationToken) {
    guard manager === connectionManager, connected.contains(endpointID) else { token.cancel(); return }
    incoming[TransferKey(peer: endpointID, payload: payloadID)] = localURL
  }

  func connectionManager(_ connectionManager: ConnectionManager, didReceiveTransferUpdate update: TransferUpdate,
                         from endpointID: EndpointID, forPayload payloadID: PayloadID) {
    guard manager === connectionManager else { return }
    let success: Bool
    switch update {
    case .progress: return
    case .success: success = true
    case .failure, .canceled: success = false
    }
    let key = TransferKey(peer: endpointID, payload: payloadID)
    if let result = outgoing.removeValue(forKey: key) {
      result(success ? nil : Self.error("The image could not be sent"))
    }
    if let file = incoming.removeValue(forKey: key) {
      guard success, connected.contains(endpointID), sink != nil,
            let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size > 0, size <= Self.packetLimit else {
        try? fileManager.removeItem(at: file)
        return
      }
      emit("file", ["peer": endpointID, "path": file.path])
    }
  }
}
