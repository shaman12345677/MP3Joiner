import AppKit
import Foundation

@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    private let repo = "shaman12345677/MP3Joiner"
    /// Apple Developer Team ID used for codesign verification of updates.
    private static let expectedTeamID = "5VL45NGMHA"
    private static let expectedBundleID = "com.mp3joiner.app"
    private static let allowedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    private var busy = false

    private init() {}

    func check(interactive: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let offer = try await Self.lookup(repo: repo) else {
                    if interactive {
                        Self.alert(title: "Aktualizace", text: "Máš nejnovější verzi \(Self.currentVersion()).")
                    }
                    return
                }
                let install = Self.confirm(
                    title: "Dostupná aktualizace",
                    text: "Je dostupná verze \(offer.version). Stáhnout a nainstalovat?"
                )
                if install {
                    try await Self.install(offer)
                }
            } catch {
                if interactive {
                    Self.alert(title: "Chyba aktualizace", text: error.localizedDescription)
                }
            }
        }
    }

    private static func currentVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private struct Offer {
        let version: String
        let url: URL
        let name: String
    }

    private struct Release: Decodable {
        let tagName: String
        let assets: [Asset]
        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }

    private struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    private static func lookup(repo: String) async throws -> Offer? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw UpdateError.message("Neplatná adresa release.")
        }
        try assertAllowedHost(url)
        var request = URLRequest(url: url)
        request.setValue("mp3joiner", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateError.message("GitHub odpověděl \(code).") }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard let asset = pick(release.assets) else { return nil }
        try assertSafeAssetName(asset.name)
        let version = version(in: asset.name) ?? strip(release.tagName)
        guard compare(currentVersion(), version) == .orderedAscending else { return nil }
        guard let fileURL = URL(string: asset.browserDownloadURL) else { return nil }
        try assertAllowedHost(fileURL)
        return Offer(version: version, url: fileURL, name: asset.name)
    }

    private static func pick(_ assets: [Asset]) -> Asset? {
        let usable = assets.filter { asset in
            let name = asset.name.lowercased()
            if name.hasSuffix(".blockmap") || name.hasSuffix(".yml") || name.hasSuffix(".yaml") { return false }
            if name.contains("win") || name.hasSuffix(".exe") { return false }
            if name.contains("professional") { return false }
            return name.hasSuffix(".dmg") || name.hasSuffix(".zip")
        }
        return usable.max { rank($0.name) < rank($1.name) }
    }

    private static func rank(_ name: String) -> Int {
        let lower = name.lowercased()
        var score = 0
        if lower.hasSuffix(".dmg") { score += 20 }
        if lower.hasSuffix(".zip") { score += 10 }
        if lower.contains("notarized") { score += 5 }
        if lower.contains("basic") { score += 2 }
        return score
    }

    private static func version(in name: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"\d+\.\d+(?:\.\d+)?"#) else { return nil }
        let range = NSRange(name.startIndex..., in: name)
        guard let match = regex.firstMatch(in: name, range: range),
              let found = Range(match.range, in: name) else { return nil }
        return String(name[found])
    }

    private static func strip(_ tag: String) -> String {
        var text = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first?.lowercased() == "v" { text.removeFirst() }
        return text
    }

    private static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ raw: String) -> [Int] {
            strip(raw).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }
        return .orderedSame
    }

    private static func install(_ offer: Offer) async throws {
        try assertAllowedHost(offer.url)
        try assertSafeAssetName(offer.name)

        var request = URLRequest(url: offer.url)
        request.setValue("mp3joiner", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await URLSession.shared.download(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            throw UpdateError.message("Stažení selhalo (HTTP \(code)).")
        }
        if let finalURL = response.url {
            try assertAllowedHost(finalURL)
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("mp3joiner-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let package = work.appendingPathComponent(offer.name)
        if FileManager.default.fileExists(atPath: package.path) {
            try FileManager.default.removeItem(at: package)
        }
        try FileManager.default.moveItem(at: file, to: package)

        let source = try unpackedApp(package, workspace: work)
        try assertPathInside(source, workspace: work)
        try verifyCodeSignature(of: source)

        // Asistovaná instalace: po ověření podpisu připravíme .app do Downloads
        // a necháme uživatele nahradit aplikaci (bez rm -rf na Bundle.main / bez shell interpolace).
        let delivered = try deliverVerifiedApp(source, version: offer.version)
        if package.pathExtension.lowercased() == "dmg" {
            let mount = source.deletingLastPathComponent()
            _ = try? runProcess(
                URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["detach", mount.path]
            )
        }
        NSWorkspace.shared.activateFileViewerSelecting([delivered])
        Self.alert(
            title: "Aktualizace připravena",
            text: "Verze \(offer.version) je ověřená (codesign/Gatekeeper). Přetáhněte \(delivered.lastPathComponent) do Applications a nahraďte stávající aplikaci."
        )
    }

    private static func deliverVerifiedApp(_ source: URL, version: String) throws -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dest = downloads.appendingPathComponent("MP3Joiner-\(version).app", isDirectory: true)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try runProcess(
            URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: [source.path, dest.path]
        )
        try verifyCodeSignature(of: dest)
        return dest
    }

    private static func unpackedApp(_ package: URL, workspace: URL) throws -> URL {
        if package.pathExtension.lowercased() == "zip" {
            let dest = workspace.appendingPathComponent("unzipped", isDirectory: true)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            try runProcess(
                URL(fileURLWithPath: "/usr/bin/unzip"),
                arguments: ["-o", package.path, "-d", dest.path]
            )
            try assertNoZipSlip(in: dest, workspace: dest)
            guard let app = findApp(in: dest) else {
                throw UpdateError.message("V zipu není aplikace.")
            }
            try assertPathInside(app, workspace: dest)
            return app
        }

        let mount = workspace.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try runProcess(
            URL(fileURLWithPath: "/usr/bin/hdiutil"),
            arguments: ["attach", package.path, "-nobrowse", "-readonly", "-mountpoint", mount.path]
        )
        guard let app = findApp(in: mount) else {
            throw UpdateError.message("V balíčku není aplikace.")
        }
        try assertPathInside(app, workspace: mount)
        return app
    }

    private static func findApp(in directory: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let apps = items.filter { $0.pathExtension == "app" }
        if let exact = apps.first(where: { $0.lastPathComponent == "MP3Joiner.app" }) {
            return exact
        }
        if let app = apps.first { return app }
        for item in items {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue,
               item.pathExtension != "app",
               let nested = findApp(in: item) {
                return nested
            }
        }
        return nil
    }

    // MARK: - Security helpers

    private static func assertAllowedHost(_ url: URL) throws {
        guard let host = url.host?.lowercased(), allowedHosts.contains(host) else {
            throw UpdateError.message("Nedůvěryhodný hostitel aktualizace: \(url.host ?? "?")")
        }
        guard url.scheme?.lowercased() == "https" else {
            throw UpdateError.message("Aktualizace musí jít přes HTTPS.")
        }
    }

    private static func assertSafeAssetName(_ name: String) throws {
        let forbidden = CharacterSet(charactersIn: "/\\:\0")
            .union(.newlines)
            .union(.controlCharacters)
        if name.isEmpty || name.contains("..") || name.rangeOfCharacter(from: forbidden) != nil {
            throw UpdateError.message("Neplatný název balíčku aktualizace.")
        }
        let lower = name.lowercased()
        guard lower.hasSuffix(".zip") || lower.hasSuffix(".dmg") else {
            throw UpdateError.message("Nepodporovaný typ balíčku aktualizace.")
        }
    }

    private static func assertPathInside(_ path: URL, workspace: URL) throws {
        let resolvedPath = path.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedWorkspace = workspace.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolvedPath == resolvedWorkspace || resolvedPath.hasPrefix(resolvedWorkspace + "/") else {
            throw UpdateError.message("Cesta aktualizace opouští pracovní adresář.")
        }
    }

    private static func assertNoZipSlip(in directory: URL, workspace: URL) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return }

        while let item = enumerator.nextObject() as? URL {
            try assertPathInside(item, workspace: workspace)
        }
    }

    private static func verifyCodeSignature(of app: URL) throws {
        try runProcess(
            URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["--verify", "--deep", "--strict", app.path]
        )

        let details = try runProcessCapture(
            URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["-dv", "--verbose=2", app.path]
        )
        guard details.contains("TeamIdentifier=\(expectedTeamID)") else {
            throw UpdateError.message("Aktualizace nemá očekávaný Team ID.")
        }

        if let bundle = Bundle(url: app),
           let bundleID = bundle.bundleIdentifier,
           bundleID != expectedBundleID {
            throw UpdateError.message("Aktualizace má neočekávané bundle ID (\(bundleID)).")
        }

        // Prefer Gatekeeper assessment; allow Developer ID + notarized builds.
        do {
            try runProcess(
                URL(fileURLWithPath: "/usr/sbin/spctl"),
                arguments: ["--assess", "--type", "execute", "--verbose", app.path]
            )
        } catch {
            throw UpdateError.message("Gatekeeper odmítl aktualizaci (chybí notarizace nebo důvěryhodný podpis).")
        }
    }

    @discardableResult
    private static func runProcess(_ executable: URL, arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError.message("Příkaz \(executable.lastPathComponent) selhal (\(process.terminationStatus)).")
        }
        return process.terminationStatus
    }

    private static func runProcessCapture(_ executable: URL, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        process.waitUntilExit()
        let data = err.fileHandleForReading.readDataToEndOfFile()
            + out.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 || !text.isEmpty else {
            throw UpdateError.message("Příkaz \(executable.lastPathComponent) selhal.")
        }
        // codesign -dv writes to stderr and exits 0
        if process.terminationStatus != 0 && !text.contains("TeamIdentifier=") {
            throw UpdateError.message("Nepodařilo se přečíst podpis aktualizace.")
        }
        return text
    }

    private static func alert(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static func confirm(title: String, text: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Stáhnout")
        alert.addButton(withTitle: "Později")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

private enum UpdateError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}
