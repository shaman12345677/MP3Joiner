import AppKit
import CryptoKit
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
                        Self.alert(
                            title: "Aktualizace",
                            text: "Máš nejnovější verzi \(UpdateEngine.currentVersion())."
                        )
                    }
                    return
                }
                let install = Self.confirm(
                    title: "Dostupná aktualizace",
                    text: "Je dostupná verze \(offer.version) (\(offer.name)). Stáhnout a nainstalovat?"
                )
                if install {
                    let delivered = try await Task.detached(priority: .userInitiated) {
                        try await UpdateEngine.install(offer)
                    }.value
                    NSWorkspace.shared.activateFileViewerSelecting([delivered])
                    Self.alert(
                        title: "Aktualizace připravena",
                        text: "Verze \(offer.version) ověřena (SHA-256 + codesign/Gatekeeper). Přetáhněte \(delivered.lastPathComponent) do Applications."
                    )
                }
            } catch {
                // Jasná chyba i při background checku, pokud je novější release rozbitý
                // (chybí SHA256SUMS / asset). Když už máme stejnou/novější verzi, lookup
                // vrátí nil dřív, než se SHA kontroluje — žádný falešný alert při startu.
                Self.alert(title: "Chyba aktualizace", text: error.localizedDescription)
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

/// Heavy I/O — never call from the main actor.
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
        let sha256: String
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

        let data = try await githubData(from: url, accept: "application/vnd.github+json")
        let release = try JSONDecoder().decode(Release.self, from: data)

        // Nejdřív verze z tagu — když už máme stejnou/novější, nehlásíme chybějící SHA256SUMS.
        let tagVersion = strip(release.tagName)
        guard compare(currentVersion(), tagVersion) == .orderedAscending else { return nil }

        let hashes = try await loadSHA256Sums(from: release.assets)
        guard let asset = pick(release.assets) else {
            throw UpdateError.message(
                "Je dostupná verze \(tagVersion), ale release nemá vhodný macOS asset (notarizovaný .zip/.dmg, ideálně arm64)."
            )
        }
        try assertSafeAssetName(asset.name)
        guard let expected = hashes[asset.name] ?? hashes[asset.name.lowercased()] else {
            throw UpdateError.message(
                "Je dostupná verze \(tagVersion), ale chybí SHA256SUMS pro \(asset.name)."
            )
        }

        let version = version(in: asset.name) ?? tagVersion
        guard compare(currentVersion(), version) == .orderedAscending else { return nil }
        guard let fileURL = URL(string: asset.browserDownloadURL) else {
            throw UpdateError.message("Neplatná download URL assetu.")
        }
        try assertAllowedHost(fileURL)
        return Offer(version: version, url: fileURL, name: asset.name, sha256: expected)
    }

    static func install(_ offer: Offer) async throws -> URL {
        try assertAllowedHost(offer.url)
        try assertSafeAssetName(offer.name)

        let (file, response) = try await githubDownload(from: offer.url)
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

        let actual = try sha256Hex(of: package)
        guard actual.caseInsensitiveCompare(offer.sha256) == .orderedSame else {
            throw UpdateError.message(
                "SHA-256 nesedí.\nOčekáváno: \(offer.sha256)\nSpočteno: \(actual)"
            )
        }

        let source = try unpackedApp(package, workspace: work)
        try assertPathInside(source, workspace: work)
        try verifyCodeSignature(of: source)
        return try deliverVerifiedApp(source, version: offer.version)
    }

    // MARK: - GitHub (public, bez ambient tokenu)

    /// Nikdy neposílej ambientní GH_TOKEN/GITHUB_TOKEN — u veřejného repa způsobují 401.
    private static func publicHeaders(accept: String) -> [String: String] {
        [
            "User-Agent": "MP3Joiner-UpdateCheck/1.0",
            "Accept": accept,
        ]
    }

    private static func githubData(from url: URL, accept: String) async throws -> Data {
        try assertAllowedHost(url)
        var request = URLRequest(url: url)
        for (key, value) in publicHeaders(accept: accept) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        // Explicitně bez Authorization (žádný ambient token).
        request.setValue(nil, forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 {
            // Retry anonymně ještě jednou (pro jistotu bez auth hlavičky).
            var retry = URLRequest(url: url)
            for (key, value) in publicHeaders(accept: accept) {
                retry.setValue(value, forHTTPHeaderField: key)
            }
            retry.setValue(nil, forHTTPHeaderField: "Authorization")
            let (retryData, retryResponse) = try await URLSession.shared.data(for: retry)
            let retryCode = (retryResponse as? HTTPURLResponse)?.statusCode ?? 0
            if retryCode == 401 || retryCode == 403 {
                throw UpdateError.message(
                    "GitHub auth selhala (HTTP \(retryCode)). Repozitář je veřejný — updater nepoužívá token. Zkontroluj síť / rate limit."
                )
            }
            guard retryCode == 200 else {
                throw UpdateError.message("GitHub odpověděl \(retryCode) při načítání release.")
            }
            return retryData
        }
        guard code == 200 else {
            throw UpdateError.message("GitHub odpověděl \(code) při načítání release.")
        }
        return data
    }

    private static func githubDownload(from url: URL) async throws -> (URL, URLResponse) {
        try assertAllowedHost(url)
        var request = URLRequest(url: url)
        for (key, value) in publicHeaders(accept: "application/octet-stream") {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue(nil, forHTTPHeaderField: "Authorization")

        do {
            return try await URLSession.shared.download(for: request)
        } catch {
            // Některé URLSession chyby nevrátí HTTP kód — zkus ještě jednou čistě anonymně.
            var retry = request
            retry.setValue(nil, forHTTPHeaderField: "Authorization")
            return try await URLSession.shared.download(for: retry)
        }
    }

    private static func loadSHA256Sums(from assets: [Asset]) async throws -> [String: String] {
        guard let sums = assets.first(where: { $0.name.uppercased() == "SHA256SUMS" }) else {
            throw UpdateError.message(
                "Release postrádá soubor SHA256SUMS. Bez něj update odmítám."
            )
        }
        guard let url = URL(string: sums.browserDownloadURL) else {
            throw UpdateError.message("Neplatná URL pro SHA256SUMS.")
        }
        try assertAllowedHost(url)
        let data = try await githubData(from: url, accept: "application/octet-stream")
        guard let text = String(data: data, encoding: .utf8) else {
            throw UpdateError.message("SHA256SUMS nejde přečíst jako text.")
        }
        let parsed = parseSHA256Sums(text)
        guard !parsed.isEmpty else {
            throw UpdateError.message("SHA256SUMS je prázdný nebo ve špatném formátu.")
        }
        return parsed
    }

    /// Formát: `hash  filename` nebo `hash *filename`
    private static func parseSHA256Sums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
            var name = String(parts[1])
            if name.hasPrefix("*") { name.removeFirst() }
            result[name] = hash
            result[name.lowercased()] = hash
        }
        return result
    }

    private static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Asset selection (macOS arm64)

    private static func pick(_ assets: [Asset]) -> Asset? {
        let arch = currentArch()
        let usable = assets.filter { asset in
            let name = asset.name.lowercased()
            if name == "sha256sums" { return false }
            if name.contains("ci-smoke") { return false }
            if name.hasSuffix(".blockmap") || name.hasSuffix(".yml") || name.hasSuffix(".yaml") {
                return false
            }
            if name.contains("win") || name.hasSuffix(".exe") { return false }
            if name.contains("professional") { return false }
            if name.contains("x86_64") || name.contains("x64") || name.contains("intel") {
                if arch == "arm64" { return false }
            }
            return name.hasSuffix(".zip") || name.hasSuffix(".dmg")
        }
        return usable.max { rank($0.name, arch: arch) < rank($1.name, arch: arch) }
    }

    private static func currentArch() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    private static func rank(_ name: String, arch: String) -> Int {
        let lower = name.lowercased()
        var score = 0
        if lower.hasSuffix(".zip") { score += 30 }
        if lower.hasSuffix(".dmg") { score += 20 }
        if lower.contains("notarized") || lower.contains("notarised") { score += 15 }
        if arch == "arm64", lower.contains("arm64") || lower.contains("aarch64") { score += 40 }
        if arch == "x86_64", lower.contains("x86_64") || lower.contains("x64") { score += 40 }
        if lower.contains("macos") || lower.contains("darwin") { score += 5 }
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

    // MARK: - Unpack / install

    private static func unpackedApp(_ package: URL, workspace: URL) throws -> URL {
        if package.pathExtension.lowercased() == "zip" {
            let dest = workspace.appendingPathComponent("unzipped", isDirectory: true)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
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
        firstExactApp(named: "MP3Joiner.app", in: directory)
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
            throw UpdateError.message(
                "Gatekeeper odmítl aktualizaci (chybí notarizace nebo důvěryhodný podpis)."
            )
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
            throw UpdateError.message(
                "Příkaz \(executable.lastPathComponent) selhal (\(process.terminationStatus))."
            )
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
