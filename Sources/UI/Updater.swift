// GitHub 릴리스로 스스로 업데이트하기.
//
// 앱을 켤 때 한 번 GitHub 의 최신 릴리스를 묻는다. 지금보다 새 버전이면 zip 을 받아
// 지금 앱 자리에 새 .app 을 바꿔 끼우고, 다시 시작할지 묻는다. "나중에" 를 골라도
// 이미 바꿔 끼웠으므로 다음에 켤 때 새 버전이 뜬다.
//
// 릴리스는 release.sh 가 만든다: 태그 `vN`, 첨부 파일 `TeslaDashCam-vN.zip` (안에 TeslaDashCam.app).
// 영상이나 개인 정보는 보내지 않는다. 묻는 것은 릴리스 목록뿐이다.

import AppKit
import Foundation

@MainActor
final class Updater {
    static let shared = Updater()

    private static let repo = "NunciosChums/TeslaDashCam"
    private static let autoCheckKey = "autoCheckUpdates"

    /// 켤 때 새 버전을 확인할지. 환경설정에서 끌 수 있다.
    static var autoCheck: Bool {
        get { UserDefaults.standard.object(forKey: autoCheckKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoCheckKey) }
    }

    private var busy = false
    /// 이번 실행에서 이미 바꿔 끼운 버전. 다시 확인해도 또 받지 않는다.
    private var installed: Int?

    private init() {}

    static var currentVersion: Int {
        let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return Int(text) ?? Int(text.split(separator: ".").first ?? "0") ?? 0   // 예전 x.y 형식이면 앞자리
    }

    /// 켤 때 부른다. 조용히 확인하고, 새 버전이 없거나 실패하면 아무것도 띄우지 않는다.
    func checkOnLaunch() {
        guard Self.autoCheck else { return }
        Task { await check(manual: false) }
    }

    /// 메뉴의 "업데이트 확인…". 결과를 늘 알려 준다.
    func checkManually() {
        Task { await check(manual: true) }
    }

    // MARK: - 확인

    private struct Release: Decodable {
        let tag_name: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
    }

    private func check(manual: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }

        let release: Release
        do {
            release = try await latestRelease()
        } catch {
            if manual { tell("업데이트를 확인하지 못했습니다.", error.localizedDescription) }
            return
        }

        let current = installed ?? Self.currentVersion
        guard let latest = Int(release.tag_name.drop(while: { !$0.isNumber })), latest > current else {
            if manual { tell("최신 버전입니다.", "지금 쓰는 v\(current) 가 가장 새 버전입니다.") }
            return
        }
        guard let asset = release.assets.first(where: { $0.name == "TeslaDashCam-v\(latest).zip" })
                ?? release.assets.first(where: { $0.name.hasSuffix(".zip") }) else {
            if manual { tell("v\(latest) 에 내려받을 파일이 없습니다.", "") }
            return
        }

        let target = Bundle.main.bundleURL
        if let reason = Self.cannotReplace(target) {
            // 개발 중인 build/ 의 앱 같은 것은 건드리지 않는다. 직접 고를 때만 알려 준다.
            if manual { tell("v\(latest) 이 나왔지만 자동으로 바꿀 수 없습니다.", reason) }
            return
        }

        do {
            let fresh = try await download(asset.browser_download_url, expecting: latest, replacing: target)
            _ = try FileManager.default.replaceItemAt(target, withItemAt: fresh)
            try? FileManager.default.removeItem(at: fresh.deletingLastPathComponent())
            installed = latest
        } catch {
            tell("v\(latest) 로 업데이트하지 못했습니다.", error.localizedDescription)
            return
        }

        askRelaunch(version: latest, notes: Self.changes(in: release.body ?? ""))
    }

    private func latestRelease() async throws -> Release {
        // /releases/latest 는 초안·사전 릴리스를 빼고 "Latest" 표시가 붙은 것을 준다.
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TeslaDashCam/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError("GitHub 응답 \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    /// 지금 앱을 바꿔 끼울 수 없는 까닭. 바꿀 수 있으면 nil.
    private static func cannotReplace(_ app: URL) -> String? {
        let path = app.path
        if path.contains("/AppTranslocation/") {
            return "앱을 응용 프로그램 폴더로 옮긴 뒤 다시 열어 주세요."
        }
        // ~/Applications 나 /Applications 처럼 설치된 자리에서만 바꾼다. build/ 의 개발용 앱은 그대로 둔다.
        guard app.deletingLastPathComponent().lastPathComponent == "Applications" else {
            return "응용 프로그램 폴더에 설치된 앱만 자동으로 업데이트합니다. 지금 위치: \(path)"
        }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path),
              FileManager.default.isWritableFile(atPath: path) else {
            return "\(app.deletingLastPathComponent().path) 에 쓸 권한이 없습니다."
        }
        return nil
    }

    // MARK: - 내려받기

    /// zip 을 받아 풀고, 안의 .app 이 이 앱의 그 버전이 맞는지 확인해 그 위치를 돌려준다.
    private func download(_ url: URL, expecting version: Int, replacing target: URL) async throws -> URL {
        let (zip, response) = try await URLSession.shared.download(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("내려받기 응답 \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }

        // 바꿔 끼우기(replaceItemAt)가 한 번에 되도록 지금 앱과 같은 볼륨의 임시 폴더에 푼다.
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: target, create: true)
        defer { try? FileManager.default.removeItem(at: zip) }
        do {
            return try await unpack(zip, into: work, expecting: version)
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    private func unpack(_ zip: URL, into work: URL, expecting version: Int) async throws -> URL {
        try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])

        guard let app = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }),
              let info = Bundle(url: app)?.infoDictionary else {
            throw UpdateError("받은 파일 안에 앱이 없습니다.")
        }
        guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw UpdateError("받은 앱이 이 앱이 아닙니다.")
        }
        guard Int(info["CFBundleShortVersionString"] as? String ?? "") == version else {
            throw UpdateError("받은 앱의 버전이 v\(version) 이 아닙니다.")
        }
        try await Self.run("/usr/bin/codesign", ["--verify", "--deep", app.path])
        // 브라우저로 받은 것이 아니라 격리 표시는 보통 없지만, 있으면 "확인되지 않은 개발자" 경고가 뜬다.
        try? await Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    private static func run(_ tool: String, _ args: [String]) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = args
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { p in
                if p.terminationStatus == 0 {
                    done.resume()
                } else {
                    done.resume(throwing: UpdateError("\((tool as NSString).lastPathComponent) 실패 (\(p.terminationStatus))"))
                }
            }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
    }

    // MARK: - 다시 시작

    private func askRelaunch(version: Int, notes: String) {
        let alert = NSAlert()
        alert.messageText = "v\(version) 로 업데이트했습니다"
        alert.informativeText = (notes.isEmpty ? "" : notes + "\n\n")
            + "지금 다시 시작할까요? 나중에 하면 다음에 열 때 새 버전이 뜹니다."
        alert.addButton(withTitle: "다시 시작")
        alert.addButton(withTitle: "나중에")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        relaunch()
    }

    /// 이 프로세스가 끝나기를 기다렸다가 같은 자리의 (이제 새) 앱을 연다.
    private func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                             Bundle.main.bundleURL.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    // MARK: - 도우미

    /// 릴리스 본문에서 "## 바뀐 점" 아래 목록만 꺼낸다 (설치 안내는 뺀다).
    private static func changes(in body: String) -> String {
        var lines: [Substring] = []
        var inside = false
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") {
                inside = line.contains("바뀐 점")
                continue
            }
            if inside { lines.append(line) }
        }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
