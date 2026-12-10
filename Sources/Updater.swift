import AppKit
import CryptoKit

@MainActor
final class Updater {
    private struct Release: Decodable {
        let tag_name: String
    }

    private let repository = URL(string: "https://github.com/jojoyboy/battery-glance")!
    private var checking = false

    func check(manual: Bool = false) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }

        var accepted = false
        do {
            let endpoint = URL(string: "https://api.github.com/repos/jojoyboy/battery-glance/releases/latest")!
            let release = try JSONDecoder().decode(Release.self, from: await fetch(endpoint))
            let tag = release.tag_name
            let components = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
            guard tag.first == "v", components.count == 3,
                  components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else {
                throw UpdateError.invalidRelease
            }
            guard String(tag.dropFirst()).compare(current, options: .numeric) == .orderedDescending else {
                if manual { message("You’re up to date", detail: "Battery Glance \(current)") }
                return
            }
            let prompt = NSAlert()
            prompt.messageText = "Battery Glance \(tag.dropFirst()) is available"
            prompt.informativeText = "Install the update from GitHub and reopen Battery Glance?"
            prompt.addButton(withTitle: "Install and Reopen")
            prompt.addButton(withTitle: "Later")
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
            accepted = true
            try await install(tag: tag)
        } catch {
            if manual || accepted {
                message("Update unavailable", detail: error.localizedDescription)
            }
        }
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func install(tag: String) async throws {
        let folder = repository.appendingPathComponent("releases/download/\(tag)")
        async let archiveRequest = fetch(folder.appendingPathComponent("BatteryGlance.zip"))
        async let signatureRequest = fetch(folder.appendingPathComponent("BatteryGlance.sig"))
        let (archive, signature) = try await (archiveRequest, signatureRequest)
        guard let encodedKey = Bundle.main.infoDictionary?["UpdatePublicKey"] as? String,
              let keyData = Data(base64Encoded: encodedKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              key.isValidSignature(signature, for: Data(tag.utf8) + Data(SHA256.hash(data: archive))) else {
            throw UpdateError.invalidSignature
        }

        let manager = FileManager.default
        let destination = Bundle.main.bundleURL
        let temporary = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: temporary) }
        let zip = temporary.appendingPathComponent("update.zip")
        try archive.write(to: zip)

        let extractor = Process()
        extractor.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        extractor.arguments = ["-x", "-k", zip.path, temporary.path]
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            extractor.terminationHandler = { process in
                if process.terminationStatus == 0 { continuation.resume() }
                else { continuation.resume(throwing: UpdateError.invalidRelease) }
            }
            do { try extractor.run() }
            catch { continuation.resume(throwing: error) }
        }

        let replacement = temporary.appendingPathComponent("Battery Glance.app")
        guard let bundle = Bundle(url: replacement), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              bundle.infoDictionary?["CFBundleShortVersionString"] as? String == String(tag.dropFirst()),
              bundle.infoDictionary?["UpdatePublicKey"] as? String == encodedKey else {
            throw UpdateError.invalidRelease
        }
        _ = try manager.replaceItemAt(destination, withItemAt: replacement, options: .usingNewMetadataOnly)
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: destination, configuration: config)
            NSApp.terminate(nil)
        } catch {
            message("Update installed", detail: "Quit Battery Glance and reopen it from Finder.")
        }
    }

    private func message(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}

private enum UpdateError: LocalizedError {
    case invalidRelease, invalidSignature

    var errorDescription: String? {
        switch self {
        case .invalidRelease: return "The update could not be read."
        case .invalidSignature: return "The download failed signature verification."
        }
    }
}
