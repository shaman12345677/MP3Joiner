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
        var request = URLRequest(url: url)
        request.setValue("mp3joiner", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateError.message("GitHub odpověděl \(code).") }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard let asset = pick(release.assets) else { return nil }
        let version = version(in: asset.name) ?? strip(release.tagName)
        guard compare(currentVersion(), version) == .orderedAscending else { return nil }
        guard let fileURL = URL(string: asset.browserDownloadURL) else { return nil }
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
        var request = URLRequest(url: offer.url)
        request.setValue("mp3joiner", forHTTPHeaderField: "User-Agent")
        let (file, _) = try await URLSession.shared.download(for: request)
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("mp3joiner-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let package = work.appendingPathComponent(offer.name)
        try FileManager.default.moveItem(at: file, to: package)
        let source = try unpackedApp(package)
        let target = Bundle.main.bundleURL
        let mount = package.pathExtension.lowercased() == "dmg" ? source.deletingLastPathComponent() : nil
        try launchReplacer(source: source, target: target, mount: mount)
        NSApp.terminate(nil)
    }

    private static func unpackedApp(_ package: URL) throws -> URL {
        if package.pathExtension.lowercased() == "zip" {
            let dest = package.deletingLastPathComponent().appendingPathComponent("unzipped", isDirectory: true)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = ["-o", package.path, "-d", dest.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0, let app = findApp(in: dest) else {
                throw UpdateError.message("V zipu není aplikace.")
            }
            return app
        }
        let mount = package.deletingLastPathComponent().appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", package.path, "-nobrowse", "-readonly", "-mountpoint", mount.path]
        try attach.run()
        attach.waitUntilExit()
        guard attach.terminationStatus == 0, let app = findApp(in: mount) else {
            throw UpdateError.message("V balíčku není aplikace.")
        }
        return app
    }

    private static func findApp(in directory: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return nil }
        if let app = items.first(where: { $0.pathExtension == "app" }) { return app }
        for item in items {
            if let nested = findApp(in: item) { return nested }
        }
        return nil
    }

    private static func launchReplacer(source: URL, target: URL, mount: URL?) throws {
        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("mp3joiner-update-\(UUID().uuidString).sh")
        let mountArg = mount?.path ?? ""
        let body = """
        #!/bin/bash
        PID="$1"
        SRC="$2"
        DST="$3"
        MNT="$4"
        while kill -0 "$PID" 2>/dev/null; do
          sleep 0.4
        done
        sleep 0.8
        rm -rf "$DST"
        ditto "$SRC" "$DST"
        if [ -n "$MNT" ]; then
          diskutil eject "$MNT" >/dev/null 2>&1 || true
        fi
        open "$DST"
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        shell.arguments = [
            "-c",
            "nohup /bin/bash \"\(script.path)\" \(ProcessInfo.processInfo.processIdentifier) \"\(source.path)\" \"\(target.path)\" \"\(mountArg)\" >/tmp/mp3joiner-update.log 2>&1 &",
        ]
        try shell.run()
        shell.waitUntilExit()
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
