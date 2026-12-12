import Flutter
import Foundation
import Network

/// Finds Mac Companions on the Wi-Fi by Bonjour (`_maian._tcp`), which iOS
/// allows without the multicast entitlement the UDP beacon would need.
///
/// Each service is resolved to the IPv4 address that actually answers, with
/// the TXT record's address as the fallback, and reported to Dart as
/// `bonjourFound` with the beacon's fields. `bonjourLost` follows when it
/// goes away.
final class BonjourBrowser {
  static let serviceType = "_maian._tcp"

  weak var channel: FlutterMethodChannel?
  private let queue = DispatchQueue(label: "lab.maian.bonjour")
  private var browser: NWBrowser?
  private var resolving: [String: NWConnection] = [:]

  func start() {
    queue.async {
      guard self.browser == nil else { return }
      let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
      b.browseResultsChangedHandler = { [weak self] _, changes in
        for change in changes {
          switch change {
          case .added(let r): self?.resolve(r)
          case .changed(_, let r, _): self?.resolve(r)
          case .removed(let r):
            if let name = Self.name(of: r) { self?.send("bonjourLost", ["name": name]) }
          default: break
          }
        }
      }
      b.stateUpdateHandler = { s in
        if case .failed(let e) = s { NSLog("Mai An Bonjour browse failed: \(e)") }
      }
      self.browser = b
      b.start(queue: self.queue)
    }
  }

  func stop() {
    queue.async {
      self.browser?.cancel()
      self.browser = nil
      for c in self.resolving.values { c.cancel() }
      self.resolving.removeAll()
    }
  }

  static func name(of r: NWBrowser.Result) -> String? {
    if case .service(let name, _, _, _) = r.endpoint { return name }
    return nil
  }

  static func txt(of r: NWBrowser.Result) -> [String: String] {
    if case .bonjour(let record) = r.metadata { return record.dictionary }
    return [:]
  }

  /// The beacon-shaped report for service [name] at [ip], from [txt].
  /// Nil without a usable address or port.
  static func report(name: String, txt: [String: String], ip: String?) -> [String: Any]? {
    guard let ip = ip ?? txt["ip"], !ip.isEmpty,
      let port = Int(txt["port"] ?? ""), port > 0
    else { return nil }
    var out: [String: Any] = [
      "service": txt["service"] ?? "mai_an_sync",
      "type": "beacon",
      "name": txt["name"] ?? name,
      "ip": ip,
      "port": port,
      "bonjour": name,
    ]
    if let role = txt["role"] { out["role"] = role }
    if let v = Int(txt["version"] ?? "") { out["version"] = v }
    return out
  }

  /// `192.168.1.60`, without an interface suffix.
  static func address(_ host: NWEndpoint.Host) -> String? {
    switch host {
    case .ipv4(let a): return "\(a)".split(separator: "%").first.map(String.init)
    case .name(let n, _): return n
    default: return nil
    }
  }

  private func resolve(_ r: NWBrowser.Result) {
    guard let name = Self.name(of: r) else { return }
    let txt = Self.txt(of: r)
    resolving[name]?.cancel()
    let params = NWParameters.tcp
    if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
      ip.version = .v4
    }
    let c = NWConnection(to: r.endpoint, using: params)
    resolving[name] = c
    var done = false
    let finish: (String?) -> Void = { [weak self] ip in
      guard let self, !done else { return }
      done = true
      c.cancel()
      if self.resolving[name] === c { self.resolving[name] = nil }
      if let out = Self.report(name: name, txt: txt, ip: ip) { self.send("bonjourFound", out) }
    }
    c.stateUpdateHandler = { s in
      switch s {
      case .ready:
        if case .hostPort(let host, _)? = c.currentPath?.remoteEndpoint {
          finish(Self.address(host))
        } else {
          finish(nil)
        }
      case .failed, .waiting:
        finish(nil)
      default: break
      }
    }
    c.start(queue: queue)
    queue.asyncAfter(deadline: .now() + 4) { finish(nil) }
  }

  private func send(_ method: String, _ args: [String: Any]) {
    DispatchQueue.main.async { self.channel?.invokeMethod(method, arguments: args) }
  }
}
