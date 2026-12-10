import CryptoKit
import dnssd
import Foundation
import NativeTLS

enum IPv4Battery {
    static func read(onlyMissing: Bool = false) -> [MobileBattery] {
        let preferences = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.AMPDevicesAgent.plist")
        guard let data = try? Data(contentsOf: preferences),
              let plist = Connection.plist(data),
              let known = plist["MobileDeviceWakeupTokens"] as? [String: Any] else { return [] }
        let listed = Connection.mux("ListDevices")?["DeviceList"] as? [[String: Any]] ?? []
        let seen = listed.compactMap { ($0["Properties"] as? [String: Any])?["SerialNumber"] as? String }
        let missing = Set(known.keys).subtracting(onlyMissing ? seen : [])
        let pairings = missing.sorted().prefix(12).compactMap(Pairing.init)
        guard !pairings.isEmpty else { return [] }

        var found: [String: MobileBattery] = [:]
        for endpoint in LocalPhones.browse() {
            for pairing in pairings where found[pairing.id] == nil && pairing.matches(endpoint) {
                guard let battery = pairing.read(at: endpoint) else { continue }
                found[pairing.id] = battery
                break
            }
        }
        return Array(found.values)
    }
}

private struct Pairing {
    let id: String
    let host: String
    let system: String
    let certificate: Data
    let key: Data
    let peer: Data

    init?(_ id: String) {
        guard let recordData = Connection.mux("ReadPairRecord", ["PairRecordID": id])?["PairRecordData"] as? Data,
              let record = Connection.plist(recordData),
              let host = record["HostID"] as? String, !host.isEmpty,
              let system = (record["SystemBUID"] as? String) ?? (Connection.mux("ReadBUID")?["BUID"] as? String),
              let certificate = Self.certificate(record["HostCertificate"]),
              let key = record["HostPrivateKey"] as? Data,
              let peer = Self.certificate(record["DeviceCertificate"]) else { return nil }
        self.id = id
        self.host = host
        self.system = system
        self.certificate = certificate
        self.key = key
        self.peer = peer
    }

    private static func certificate(_ value: Any?) -> Data? {
        guard let value = value as? Data else { return nil }
        guard let pem = String(data: value, encoding: .ascii), pem.hasPrefix("-----BEGIN CERTIFICATE-----") else { return value }
        let body = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body)
    }

    func matches(_ endpoint: Endpoint) -> Bool {
        // The advertised tag identifies the paired host. TLS below pins the individual device.
        let tagKey = HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(host.utf8)), outputByteCount: 32)
        let tag = Data(HMAC<SHA256>.authenticationCode(for: Data(endpoint.identifier.utf8), using: tagKey).prefix(8))
        return endpoint.tags.contains(tag)
    }

    func read(at endpoint: Endpoint) -> MobileBattery? {
        guard let raw = BGConnectIPv4(endpoint.address, 62078) else { return nil }
        let connection = Connection(raw)
        guard let session = connection.request("StartSession", ["HostID": host, "SystemBUID": system]),
              session["EnableSessionSSL"] as? Bool == true,
              let sessionID = session["SessionID"] as? String,
              BGStartTLS(raw, certificate as CFData, key as CFData, peer as CFData) == 1 else { return nil }
        defer { _ = connection.request("StopSession", ["SessionID": sessionID], receiveReply: false) }

        guard let actualID = connection.value("UniqueDeviceID") as? String,
              actualID.caseInsensitiveCompare(id) == .orderedSame,
              let kind = connection.value("DeviceClass") as? String, kind == "iPhone" || kind == "iPad",
              let level = connection.value("BatteryCurrentCapacity", domain: "com.apple.mobile.battery") as? Int,
              (0...100).contains(level) else { return nil }
        let name = connection.value("DeviceName") as? String ?? kind
        let model = connection.value("ProductType") as? String
        let charging = connection.value("BatteryIsCharging", domain: "com.apple.mobile.battery") as? Bool
        let diagnostics = batteryDetails(connection, endpoint: endpoint)
        return MobileBattery(identifier: id, name: name, kind: kind, model: model, connection: "Wi-Fi · IPv4", charge: level,
                             charging: charging, diagnostics: diagnostics ?? [:])
    }

    private func batteryDetails(_ lockdown: Connection, endpoint: Endpoint) -> [String: Any]? {
        guard let service = lockdown.request("StartService", ["Service": "com.apple.mobile.diagnostics_relay"]),
              service["EnableServiceSSL"] as? Bool == true,
              let number = service["Port"] as? Int, let port = UInt16(exactly: number), port != 0,
              let raw = BGConnectIPv4(endpoint.address, port) else { return nil }
        let relay = Connection(raw)
        guard BGStartTLS(raw, certificate as CFData, key as CFData, peer as CFData) == 1,
              let response = relay.request("IORegistry", ["EntryClass": "AppleSmartBattery"]),
              response["Status"] as? String == "Success",
              let report = response["Diagnostics"] as? [String: Any] else { return nil }
        return report["IORegistry"] as? [String: Any] ?? report
    }
}

private final class Connection {
    let pointer: OpaquePointer

    init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { BGClose(pointer) }

    static func plist(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func mux(_ message: String, _ fields: [String: Any] = [:]) -> [String: Any]? {
        guard let raw = BGConnectMux() else { return nil }
        let connection = Connection(raw)
        var request = fields
        request["MessageType"] = message
        request["ProgName"] = "Battery Glance"
        request["kLibUSBMuxVersion"] = 3
        guard let data = try? PropertyListSerialization.data(fromPropertyList: request, format: .xml, options: 0) else { return nil }
        var words = [UInt32(data.count + 16).littleEndian, UInt32(1).littleEndian, UInt32(8).littleEndian, UInt32(1).littleEndian]
        let header = words.withUnsafeMutableBytes { Data($0) }
        guard connection.write(header + data), let response = connection.read(16),
              response.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian }) == 1,
              let body = connection.read(Int(response.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }) - 16) else { return nil }
        return plist(body)
    }

    func value(_ key: String, domain: String? = nil) -> Any? {
        var fields = ["Key": key]
        fields["Domain"] = domain
        return request("GetValue", fields)?["Value"]
    }

    func request(_ name: String, _ fields: [String: Any], receiveReply: Bool = true) -> [String: Any]? {
        var request = fields
        request["Request"] = name
        request["Label"] = "Battery Glance"
        guard let data = try? PropertyListSerialization.data(fromPropertyList: request, format: .xml, options: 0) else { return nil }
        var length = UInt32(data.count).bigEndian
        let header = withUnsafeBytes(of: &length) { Data($0) }
        guard write(header + data), receiveReply, let size = read(4),
              let body = read(Int(size.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })),
              let reply = Self.plist(body), reply["Error"] == nil else { return nil }
        return reply
    }

    private func read(_ size: Int) -> Data? {
        guard (1...1_048_576).contains(size) else { return nil }
        var data = Data(count: size)
        return data.withUnsafeMutableBytes { BGRead(pointer, $0.baseAddress, size) } == 1 ? data : nil
    }

    private func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { BGWrite(pointer, $0.baseAddress, data.count) } == 1
    }
}

private struct Endpoint: Hashable {
    let address: String
    let identifier: String
    let tags: Set<Data>
}

private final class LocalPhones: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var advertisements: [String: (identifier: String, tags: Set<Data>)] = [:]

    static func browse() -> [Endpoint] {
        let search = LocalPhones()
        search.browser.delegate = search
        search.browser.searchForServices(ofType: "_apple-mobdev2._tcp.", inDomain: "local.")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        search.browser.stop()
        for service in search.services { service.stop() }
        var endpoints = Set<Endpoint>()
        for (host, advert) in search.advertisements {
            for address in Addresses.lookup(host) {
                endpoints.insert(Endpoint(address: address, identifier: advert.identifier, tags: advert.tags))
            }
        }
        return endpoints.sorted { $0.address < $1.address }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard services.count < 24 else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 1.5)
    }

    func netServiceDidResolveAddress(_ service: NetService) {
        guard let data = service.txtRecordData() else { return }
        let txt = NetService.dictionary(fromTXTRecord: data)
        guard let identifier = txt["identifier"].flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        let tags = Set(txt.compactMap { item in
            item.key == "authTag" || item.key.hasPrefix("authTag#") ? Data(base64Encoded: item.value) : nil
        })
        guard !tags.isEmpty, let hostname = service.hostName else { return }
        advertisements[hostname] = (identifier, tags)
    }
}

private final class Addresses {
    private var values = Set<String>()

    static func lookup(_ host: String) -> Set<String> {
        let addresses = Addresses()
        var reference: DNSServiceRef?
        let context = Unmanaged.passUnretained(addresses).toOpaque()
        let status = DNSServiceGetAddrInfo(&reference, 0, 0, UInt32(kDNSServiceProtocol_IPv4), host, {
            _, flags, _, error, _, address, _, context in
            guard error == 0, flags & UInt32(kDNSServiceFlagsAdd) != 0,
                  let address, address.pointee.sa_family == AF_INET, let context else { return }
            let results = Unmanaged<Addresses>.fromOpaque(context).takeUnretainedValue()
            var ip = UnsafeRawPointer(address).loadUnaligned(as: sockaddr_in.self).sin_addr
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let count = socklen_t(text.count)
            guard inet_ntop(AF_INET, &ip, &text, count) != nil else { return }
            let value = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if !value.hasPrefix("169.254.") { results.values.insert(value) }
        }, context)
        guard status == 0, let reference else { return [] }
        defer { DNSServiceRefDeallocate(reference) }
        var descriptor = pollfd(fd: DNSServiceRefSockFD(reference), events: Int16(POLLIN), revents: 0)
        let deadline = DispatchTime.now().uptimeNanoseconds + 600_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            guard poll(&descriptor, 1, 100) > 0 else { continue }
            guard descriptor.revents & Int16(POLLIN) != 0, DNSServiceProcessResult(reference) == 0 else { break }
        }
        return addresses.values
    }
}
