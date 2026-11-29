// 앱 전체 상태: 고른 폴더, 클립 목록, 지금 열려 있는 플레이어.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var library = Library()
    /// 폴더를 읽고 알려 줄 말 (암호화 클립, 시각을 추정한 영상 등)
    @Published var notes: [String] = []
    @Published var isScanning = false
    /// 플레이어에 열려 있는 클립
    @Published var selection: Clip.ID?
    /// 목록에서 고른 클립들. ⌘·⇧-클릭으로 여럿 고르면 이어 붙일 수 있다.
    @Published var picked: Set<Clip.ID> = []
    @Published var player: PlayerModel?
    @Published var showsShortcuts = false

    /// 저장 폴더. 정해 두지 않으면 다운로드 폴더에 저장한다.
    @Published var saveFolder: URL? {
        didSet { Defaults.saveFolder = saveFolder }
    }

    /// 실제로 저장할 폴더
    var saveDirectory: URL {
        saveFolder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }
    @Published private(set) var recentFolders: [URL] = Defaults.recentFolders

    /// 목록에서 뺀 클립 수. 다시 여는 법을 알려 주는 데 쓴다.
    @Published private(set) var removedCount = 0

    /// 목록을 오래된 것부터 보여 줄지. 끄면 최신 것이 맨 위로 온다.
    @Published var oldestFirst = Defaults.oldestFirst {
        didSet { Defaults.oldestFirst = oldestFirst }
    }

    /// 목록에 보여 줄 순서. buildClips 는 늘 최신 것부터 돌려준다.
    var sortedClips: [Clip] {
        oldestFirst ? library.clips.reversed() : library.clips
    }

    init() {
        saveFolder = Defaults.saveFolder
        if let last = recentFolders.first, FileManager.default.fileExists(atPath: last.path) {
            Task { await open([last], remember: false) }
        }
    }

    // MARK: 파일 고르기

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.message = "TeslaCam 폴더나 날짜 폴더를 고르세요."
        panel.prompt = "열기"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = recentFolders.first
        guard panel.runModal() == .OK else { return }
        Task { await open(panel.urls) }
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.message = "대시캠 영상을 고르세요."
        panel.prompt = "열기"
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .json]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        Task { await open(panel.urls) }
    }

    func pickSaveFolder() {
        let panel = NSOpenPanel()
        panel.message = "저장할 폴더를 고르세요."
        panel.prompt = "고르기"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        saveFolder = url
    }

    // MARK: 폴더 읽기

    func open(_ urls: [URL], remember: Bool = true) async {
        guard !urls.isEmpty else { return }
        isScanning = true
        notes = []
        removedCount = 0
        defer { isScanning = false }

        let scan = await Task.detached(priority: .userInitiated) { FolderScan.scan(urls) }.value

        // 테슬라 이름을 잃은 영상은 안에 적힌 촬영 시각으로 이름을 되돌려 준다
        var files: [FileRecord] = []
        var guessed = 0, skipped = 0
        for rec in scan.files {
            if parseName(rec.name) != nil {
                files.append(rec)
            } else if let adopted = await Media.adopt(rec) {
                files.append(adopted)
                guessed += 1
            } else {
                skipped += 1
            }
        }

        library = buildClips(files: files, events: scan.events)
        library.clips = applyMerges(library.clips, groups: Defaults.mergeGroups)
        var notes: [String] = []
        if library.encryptedFound { notes.append("암호화된 클립은 열 수 없습니다. 차량에서 대시캠 암호화를 끄세요.") }
        if guessed > 0 { notes.append("촬영 시각을 추정한 영상 \(guessed)개 — 시각을 확인하세요.") }
        if skipped > 0 { notes.append("열 수 없는 영상 \(skipped)개는 건너뛰었습니다.") }
        if library.clips.isEmpty { notes.append("대시캠 영상을 찾지 못했습니다.") }
        self.notes = notes

        if remember { addRecents(urls) }
        await select(sortedClips.first?.id)
    }

    private func addRecents(_ urls: [URL]) {
        var folders = urls.map { url -> URL in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            return isDir.boolValue ? url : url.deletingLastPathComponent()
        }
        folders += recentFolders
        var seen = Set<String>()
        recentFolders = folders.filter { seen.insert($0.path).inserted }.prefix(8).map { $0 }
        Defaults.recentFolders = recentFolders
        NSDocumentController.shared.noteNewRecentDocumentURL(urls[0])
    }

    func clearRecents() {
        recentFolders = []
        Defaults.recentFolders = []
    }

    // MARK: 클립 고르기

    /// 목록에서만 뺀다. 파일은 건드리지 않으므로 폴더를 다시 열면 돌아온다.
    func remove(_ id: Clip.ID) async {
        let shown = sortedClips
        guard let at = shown.firstIndex(where: { $0.id == id }) else { return }
        library.clips.removeAll { $0.id == id }
        removedCount += 1
        picked.remove(id)
        guard selection == id else { return }
        // 뺀 자리에 올라온 클립으로 옮긴다 (마지막이었으면 그 앞)
        let left = sortedClips
        await select(left.indices.contains(at) ? left[at].id : left.last?.id)
    }

    /// 목록에서 고른 것이 바뀌었을 때. 하나만 골랐으면 그 클립을 연다.
    func pick(_ ids: Set<Clip.ID>) async {
        picked = ids
        if ids.count == 1, let id = ids.first, id != selection { await select(id) }
    }

    func clip(_ id: Clip.ID) -> Clip? { library.clips.first { $0.id == id } }

    // MARK: 이어 붙이기

    /// 고른 클립들을 하나로 잇는다. 원본 파일은 그대로 두고, 폴더를 다시 열어도 이어진 채로 보이게 기억한다.
    func merge(_ ids: Set<Clip.ID>) async {
        let chosen = library.clips.filter { ids.contains($0.id) }
        guard chosen.count >= 2 else { return }
        let merged = mergeClips(chosen)
        library.clips = applyMerges(library.clips.filter { !ids.contains($0.id) } + [merged], groups: [])
        var groups = Defaults.mergeGroups.filter { Set($0).isDisjoint(with: merged.partIDs) }
        groups.append(merged.partIDs)
        Defaults.mergeGroups = groups
        picked = [merged.id]
        await select(merged.id)
    }

    /// 이어 붙인 클립을 폴더별 클립으로 되돌린다. 마지막 저장(대개 번호판 장면)을 연다.
    func split(_ id: Clip.ID) async {
        guard let c = clip(id), c.isMerged, let last = c.parts.last else { return }
        library.clips = applyMerges(library.clips.filter { $0.id != id } + c.parts, groups: [])
        let parts = Set(c.partIDs)
        Defaults.mergeGroups = Defaults.mergeGroups.filter { Set($0).isDisjoint(with: parts) }
        picked = [last.id]
        await select(last.id)
    }

    func select(_ id: Clip.ID?) async {
        selection = id
        if let id, !picked.contains(id) { picked = [id] } else if id == nil { picked = [] }
        player?.close()
        guard let id, let clip = library.clips.first(where: { $0.id == id }) else {
            player = nil
            return
        }
        let model = PlayerModel(clip: clip, app: self)
        player = model
        await model.start()
    }
}

// MARK: - 저장해 두는 설정

enum Defaults {
    private static let recentKey = "dashcam.recentFolders"
    private static let saveKey = "dashcam.saveFolder"
    private static let oldestFirstKey = "dashcam.oldestFirst"
    private static let mergeKey = "dashcam.mergeGroups"

    /// 손으로 이어 붙인 묶음들. 묶음마다 폴더별 클립 id(폴더 이름) 목록.
    /// 오래된 것부터 버려 200 묶음까지만 둔다.
    static var mergeGroups: [[String]] {
        get { UserDefaults.standard.array(forKey: mergeKey) as? [[String]] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(200)), forKey: mergeKey) }
    }

    static var recentFolders: [URL] {
        get { (UserDefaults.standard.array(forKey: recentKey) as? [String] ?? []).map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue.map(\.path), forKey: recentKey) }
    }

    static var oldestFirst: Bool {
        get { UserDefaults.standard.object(forKey: oldestFirstKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: oldestFirstKey) }
    }

    static var saveFolder: URL? {
        get { (UserDefaults.standard.string(forKey: saveKey)).map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue?.path, forKey: saveKey) }
    }
}
