import AppKit
import Foundation

@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    private let repo = "shaman12345677/MP3Joiner"
    private var busy = false

    private init() {}

    func check(interactive: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let offer = try await UpdateEngine.lookup(repo: repo) else {
                    if interactive {
                        Self.alert(title: "Aktualizace", text: "Máš nejnovější verzi \(UpdateEngine.currentVersion()).")
                    }
                    return
                }
                let install = Self.confirm(
                    title: "Dostupná aktualizace",
                    text: "Je dostupná verze \(offer.version). Stáhnout a nainstalovat?"
                )
                if install {
                    let delivered = try await Task.detached(priority: .userInitiated) {
                        try await UpdateEngine.install(offer)
                    }.value
                    NSWorkspace.shared.activateFileViewerSelecting([delivered])
                    Self.alert(
                        title: "Aktualizace připravena",
                        text: "Verze \(offer.version) je ověřená (codesign/Gatekeeper). Přetáhněte \(delivered.lastPathComponent) do Applications a nahraďte stávající aplikaci."
                    )
                }
            } catch {
                if interactive {
                    Self.alert(title: "Chyba aktualizace", text: error.localizedDescription)
                }
            }
        }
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

/// Heavy I/O and process work — never call from the main actor.
enum UpdateEngine {
    static let expectedTeamID = "5VL45NGMHA"
    static let expectedBundleID = "com.mp3joiner.app"
    static let allowedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    struct Offer: Sendable {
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

    static func currentVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func lookup(repo: String) async throws -> Offer? {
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

    static func install(_ offer: Offer) async throws -> URL {
        try assertAllowedHost(offer.url)
        try assertSafeAssetName(offer.name)

        var request = URLRequest(url: offer.url)
        request.setValue("mp3joiner", forHTTPHeaderField: "User-Agent")
        // async download keeps the temp file until we move it (unlike downloadTask + wait).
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
        defer { try? FileManager.default.removeItem(at: work) }

        let package = work.appendingPathComponent(offer.name)
        if FileManager.default.fileExists(atPath: package.path) {
            try FileManager.default.removeItem(at: package)
        }
        try FileManager.default.moveItem(at: file, to: package)

        let source = try unpackedApp(package, workspace: work)
        try assertPathInside(source, workspace: work)
        try verifyCodeSignature(of: source)
        return try deliverVerifiedApp(source, version: offer.version)
    }

    private static func pick(_ assets: [Asset]) -> Asset? {
        let usable = assets.filter { asset in
            let name = asset.name.lowercased()
            if name.hasSuffix(".blockmap") || name.hasSuffix(".yml") || name.hasSuffix(".yaml") { return false }
            if name.contains("win") || name.hasSuffix(".exe") { return false }
            if name.contains("professional") { return false }
            // Prefer ZIP: spolehlivější než DMG (hdiutil).
            return name.hasSuffix(".zip") || name.hasSuffix(".dmg")
        }
        return usable.max { rank($0.name) < rank($1.name) }
    }

    private static func rank(_ name: String) -> Int {
        let lower = name.lowercased()
        var score = 0
        if lower.hasSuffix(".zip") { score += 30 }
        if lower.hasSuffix(".dmg") { score += 10 }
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

    private static func unpackedApp(_ package: URL, workspace: URL) throws -> URL {
        if package.pathExtension.lowercased() == "zip" {
            let dest = workspace.appendingPathComponent("unzipped", isDirectory: true)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            // Safe extract: reject abs/.. paths and symlinks BEFORE writing anything.
            try safeExtractZip(package, to: dest)
            try assertExtractedTreeSafe(in: dest, workspace: dest)
            guard let app = findApp(in: dest) else {
                throw UpdateError.message("V zipu není MP3Joiner.app.")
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
        defer {
            _ = try? runProcess(
                URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["detach", mount.path, "-force"]
            )
        }
        guard let app = findApp(in: mount) else {
            throw UpdateError.message("V balíčku není MP3Joiner.app.")
        }
        try assertPathInside(app, workspace: mount)
        // Copy off the mount before defer detaches.
        let copy = workspace.appendingPathComponent("MP3Joiner.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: copy.path) {
            try FileManager.default.removeItem(at: copy)
        }
        try runProcess(
            URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: [app.path, copy.path]
        )
        return copy
    }

    private static func findApp(in directory: URL) -> URL? {
        // Prefer exact name anywhere; never return a random other .app.
        if let exact = firstExactApp(named: "MP3Joiner.app", in: directory) {
            return exact
        }
        return nil
    }

    private static func firstExactApp(named name: String, in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        while let item = enumerator.nextObject() as? URL {
            if item.lastPathComponent == name, item.pathExtension == "app" {
                return item
            }
        }
        return nil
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

    private static func safeExtractZip(_ zip: URL, to destination: URL) throws {
        // Python zipfile: odmítne symlinky a path traversal ještě před zápisem.
        let script = """
        import os, sys, zipfile
        src, dest = sys.argv[1], sys.argv[2]
        os.makedirs(dest, exist_ok=True)
        with zipfile.ZipFile(src) as zf:
            for info in zf.infolist():
                name = info.filename.replace('\\\\', '/')
                parts = [p for p in name.split('/') if p not in ('', '.')]
                if name.startswith('/') or any(p == '..' for p in parts):
                    raise SystemExit('unsafe path: ' + name)
                mode = (info.external_attr >> 16) & 0o170000
                if mode == 0o120000:
                    raise SystemExit('symlink forbidden: ' + name)
            for info in zf.infolist():
                target = os.path.realpath(os.path.join(dest, info.filename))
                if not (target == os.path.realpath(dest) or target.startswith(os.path.realpath(dest) + os.sep)):
                    raise SystemExit('escape: ' + info.filename)
                if info.is_dir() or info.filename.endswith('/'):
                    os.makedirs(target, exist_ok=True)
                    continue
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with zf.open(info, 'r') as src_f, open(target, 'wb') as out_f:
                    out_f.write(src_f.read())
                # Obnov Unix mode (včetně executable bitu pro Contents/MacOS).
                perm = (info.external_attr >> 16) & 0o7777
                if perm:
                    os.chmod(target, perm)
        """
        try runProcess(
            URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["-c", script, zip.path, destination.path]
        )
    }

    private static func assertExtractedTreeSafe(in directory: URL, workspace: URL) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            throw UpdateError.message("Nelze projít rozbalený archiv.")
        }
        while let item = enumerator.nextObject() as? URL {
            try assertPathInside(item, workspace: workspace)
            let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                let dest = item.resolvingSymlinksInPath()
                try assertPathInside(dest, workspace: workspace)
            }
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

        guard let bundle = Bundle(url: app),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty else {
            throw UpdateError.message("Aktualizace nemá čitelné bundle ID.")
        }
        guard bundleID == expectedBundleID else {
            throw UpdateError.message("Aktualizace má neočekávané bundle ID (\(bundleID)).")
        }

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
        if process.terminationStatus != 0 && text.isEmpty {
            throw UpdateError.message("Příkaz \(executable.lastPathComponent) selhal.")
        }
        return text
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
