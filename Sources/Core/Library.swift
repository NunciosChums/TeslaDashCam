// TeslaCam 폴더 → 클립. 파일 이름과 event.json 만 보고 묶으므로 영상을 읽지 않는다.
//
// 원본 웹 버전의 library.js 를 그대로 옮긴 것이다. 폴더 훑기는 FileManager 가 맡는다.

import Foundation

// MARK: - 카메라

enum Camera: String, CaseIterable, Hashable, Sendable {
    case front
    case back
    case leftRepeater = "left_repeater"
    case rightRepeater = "right_repeater"
    case leftPillar = "left_pillar"
    case rightPillar = "right_pillar"

    var label: String {
        switch self {
        case .front: return "전방"
        case .back: return "후방"
        case .leftRepeater: return "좌측"
        case .rightRepeater: return "우측"
        case .leftPillar: return "좌 필러"
        case .rightPillar: return "우 필러"
        }
    }

    /// 단축키(⌘1…⌘6)와 표시 순서. `CaseIterable` 의 선언 순서를 쓴다.
    var order: Int { Camera.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - 자료형

/// 고른 파일 하나. `path` 는 폴더를 포함한 '/' 로 이어진 상대 경로.
struct FileRecord: Hashable, Sendable {
    var name: String
    var path: String
    var url: URL
    /// 테슬라 이름 규칙을 잃은 파일에 영상 안의 촬영 시각으로 이름을 되돌려 준 경우
    var guessed: Bool = false
}

struct ClipSegment: Identifiable, Sendable {
    var start: Date
    var stamp: String
    var files: [Camera: FileRecord]
    var id: Date { start }
}

enum ClipKind: String, Sendable {
    case recent, saved, sentry
    var label: String {
        switch self {
        case .recent: return "최근"
        case .saved: return "저장됨"
        case .sentry: return "센트리"
        }
    }
}

/// 테슬라의 event.json. 모든 항목이 없을 수 있고 좌표는 문자열일 수도 있다.
struct EventInfo: Sendable {
    var timestamp: Date?
    var city: String?
    /// 차량이 적어 둔 도로명. 주소 조회가 안 될 때 기대는 값.
    var street: String?
    var latitude: Double?
    var longitude: Double?
    var reason: String?

    /// 목록에 보여 줄 장소: 도시가 비어 있는 차도 많아 도로명으로 갈음한다.
    var place: String? {
        for s in [city, street] where !(s ?? "").isEmpty { return s }
        return nil
    }

    var reasonLabel: String? {
        guard let r = reason, !r.isEmpty else { return nil }
        if r == "user_interaction_honk" { return "경적" }
        if r.hasPrefix("user_interaction_dashcam") { return "수동 저장" }
        if r.hasPrefix("sentry_aware_object") { return "센트리 감지" }
        if r.hasPrefix("sentry_aware_accel") { return "센트리 충격 감지" }
        if r.contains("emergency_braking") { return "자동 긴급 제동" }
        return r
    }
}

struct Clip: Identifiable, Sendable {
    var id: String
    var kind: ClipKind
    var segments: [ClipSegment]
    /// 저장한 순간들. 시각 순. 폴더 하나면 많아야 하나, 이어 붙인 클립이면 폴더마다 하나씩.
    var events: [EventInfo] = []
    var cameras: [Camera]
    /// 이어 붙인 클립이면 그 재료가 된 폴더별 클립들(시각 순). 폴더 하나짜리는 비어 있다.
    var parts: [Clip] = []

    init(id: String, kind: ClipKind, segments: [ClipSegment], event: EventInfo?, cameras: [Camera]) {
        self.id = id
        self.kind = kind
        self.segments = segments
        self.events = event.map { [$0] } ?? []
        self.cameras = cameras
    }

    var start: Date { segments[0].start }
    var isMerged: Bool { !parts.isEmpty }
    /// 대표 이벤트: 마지막으로 저장한 것. 다시 저장했다면 그쪽이 더 잘 보이는 장면이다.
    var event: EventInfo? { events.last }
    /// 이 클립을 이루는 폴더별 클립의 id. 이어 붙인 것을 기억해 둘 때 쓴다.
    var partIDs: [String] { isMerged ? parts.map(\.id) : [id] }

    /// 목록에 보여 줄 한 줄 설명
    var subtitle: String {
        [kind.label, "\(segments.count)분", isMerged ? "\(parts.count)회 저장" : nil, event?.place]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - 이어 붙이기

/// 여러 클립을 하나로 잇는다. 원본 파일은 그대로 두고 1분 파일 목록만 시각 순으로 합친다.
/// 같은 시각에 시작하는 1분 파일이 겹치면 카메라별로 먼저 온 것을 쓴다.
func mergeClips(_ clips: [Clip]) -> Clip {
    let parts = clips.flatMap { $0.isMerged ? $0.parts : [$0] }.sorted { $0.start < $1.start }
    var byStart: [Date: ClipSegment] = [:]
    for part in parts {
        for seg in part.segments {
            if var have = byStart[seg.start] {
                have.files.merge(seg.files) { old, _ in old }
                byStart[seg.start] = have
            } else {
                byStart[seg.start] = seg
            }
        }
    }
    let segments = byStart.values.sorted { $0.start < $1.start }
    let kinds = Set(parts.map(\.kind))
    var out = Clip(id: parts.map(\.id).joined(separator: "+"),
                   kind: kinds.count == 1 ? kinds.first! : .saved,
                   segments: segments, event: nil,
                   cameras: Camera.allCases.filter { c in segments.contains { $0.files[c] != nil } })
    out.events = parts.flatMap(\.events).sorted {
        ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast)
    }
    out.parts = parts
    return out
}

/// 바로 다시 저장하면 테슬라는 앞 저장 순간부터 새로 찍은 것만 다음 폴더에 담는다.
/// 그래서 `later` 의 첫 1분 파일이 `earlier` 를 저장한 시각(event.json)과 몇 초 안에 시작하면
/// 영상이 끊김 없이 이어진다고 본다. 영상을 열지 않고 이름과 event.json 만 본다.
func continues(_ earlier: Clip, _ later: Clip) -> Bool {
    guard earlier.kind != .recent, later.kind != .recent,
          let saved = earlier.events.last?.timestamp else { return false }
    let d = later.start.timeIntervalSince(saved)
    return d >= -2 && d <= 5
}

/// 기억해 둔 묶음(폴더별 클립 id 목록)대로 잇는다. 묶음에서 둘 이상이 남아 있을 때만 잇는다.
/// 결과는 buildClips 처럼 최신 것부터.
func applyMerges(_ clips: [Clip], groups: [[String]]) -> [Clip] {
    var pool = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var out: [Clip] = []
    for group in groups {
        let found = group.compactMap { pool[$0] }
        guard found.count >= 2 else { continue }
        for c in found { pool[c.id] = nil }
        out.append(mergeClips(found))
    }
    out += clips.filter { pool[$0.id] != nil }
    return out.sorted { $0.start == $1.start ? $0.id > $1.id : $0.start > $1.start }
}

// MARK: - 이름 해석

private let nameRegex = try! NSRegularExpression(
    pattern: #"^(\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})-(\d{2})-([a-z_]+)\.mp4$"#,
    options: [.caseInsensitive])

private var gregorian: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = .current
    return c
}()

struct ParsedName {
    var start: Date
    var camera: Camera
    var stamp: String
}

/// `yyyy-MM-dd_HH-mm-ss-<camera>.mp4` → 시작 시각(현지), 카메라, 19자 스탬프.
/// tslacam 이 붙이는 `_overlay` 같은 꼬리표는 무시한다.
func parseName(_ name: String) -> ParsedName? {
    let ns = name as NSString
    guard let m = nameRegex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
          m.numberOfRanges == 8 else { return nil }
    let rest = ns.substring(with: m.range(at: 7)).lowercased()
    // 'left_repeater_1' 처럼 뒤에 뭐가 붙어도 가장 긴 이름이 이기게 한다
    guard let camera = Camera.allCases
        .filter({ rest == $0.rawValue || rest.hasPrefix($0.rawValue + "_") })
        .max(by: { $0.rawValue.count < $1.rawValue.count }) else { return nil }

    let n = (1...6).map { Int(ns.substring(with: m.range(at: $0)))! }
    var c = DateComponents()
    (c.year, c.month, c.day, c.hour, c.minute, c.second) = (n[0], n[1], n[2], n[3], n[4], n[5])
    guard let start = gregorian.date(from: c) else { return nil }
    // 2026-02-30, 25:61:61 처럼 넘어가 버리는 값은 거른다
    let back = gregorian.dateComponents([.year, .month, .day, .hour, .minute, .second], from: start)
    guard back.year == n[0], back.month == n[1], back.day == n[2],
          back.hour == n[3], back.minute == n[4], back.second == n[5] else { return nil }

    return ParsedName(start: start, camera: camera, stamp: String(name.prefix(19)))
}

/// event.json 해석. JSON 이 아니면 nil.
func parseEvent(_ text: String) -> EventInfo? {
    guard let data = text.data(using: .utf8),
          let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }

    func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { return Double(s) }
        return nil
    }
    var timestamp: Date?
    if let t = o["timestamp"] as? String, t.count >= 19 {
        let digits = Array(t.prefix(19))
        func part(_ r: Range<Int>) -> Int? { Int(String(digits[r])) }
        if let y = part(0..<4), let mo = part(5..<7), let d = part(8..<10),
           let h = part(11..<13), let mi = part(14..<16), let s = part(17..<19) {
            var c = DateComponents()
            (c.year, c.month, c.day, c.hour, c.minute, c.second) = (y, mo, d, h, mi, s)
            timestamp = gregorian.date(from: c)
        }
    }
    return EventInfo(timestamp: timestamp,
                     city: o["city"] as? String,
                     street: o["street"] as? String,
                     latitude: num(o["est_lat"]),
                     longitude: num(o["est_lon"]),
                     reason: o["reason"] as? String)
}

// MARK: - 클립 묶기

/// 최근 영상(RecentClips)에서 이만큼 끊기면 다른 클립으로 본다.
private let recentGap: TimeInterval = 90

struct Library: Sendable {
    var clips: [Clip] = []
    var encryptedFound = false
}

/// files: 고른 영상들. events: 폴더 경로 → event.json 본문.
func buildClips(files: [FileRecord], events: [String: String] = [:]) -> Library {
    var encryptedFound = false
    var folders: [String: [(parsed: ParsedName, record: FileRecord)]] = [:]

    for f in files {
        let parts = f.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.contains("EncryptedClips") { encryptedFound = true; continue }
        guard let p = parseName(f.name) else { continue }
        folders[parts.dropLast().joined(separator: "/"), default: []].append((p, f))
    }

    var clips: [Clip] = []
    func finish(_ id: String, _ kind: ClipKind, _ segments: [ClipSegment], _ event: EventInfo?) {
        clips.append(Clip(id: id, kind: kind, segments: segments, event: event,
                          cameras: Camera.allCases.filter { c in segments.contains { $0.files[c] != nil } }))
    }

    for folder in folders.keys.sorted() {                       // 결과가 늘 같은 순서가 되도록
        var byStart: [Date: ClipSegment] = [:]
        for x in folders[folder]! {
            if byStart[x.parsed.start] == nil {
                byStart[x.parsed.start] = ClipSegment(start: x.parsed.start, stamp: x.parsed.stamp, files: [:])
            }
            if byStart[x.parsed.start]!.files[x.parsed.camera] == nil {
                byStart[x.parsed.start]!.files[x.parsed.camera] = x.record
            }
        }
        let segments = byStart.values.sorted { $0.start < $1.start }
        guard !segments.isEmpty else { continue }
        let parts = folder.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // 이벤트 폴더는 위치로도 알고 안에 든 event.json 으로도 안다. 날짜 폴더(또는 그 안의
        // 파일들)만 골랐다면 경로에서 SavedClips 부분이 떨어져 나가기 때문이다.
        let event = events[folder].flatMap(parseEvent)
        if parts.contains("SavedClips") || parts.contains("SentryClips") || event != nil {
            let sentry = parts.contains("SentryClips")
                || (!parts.contains("SavedClips") && (event?.reason ?? "").hasPrefix("sentry"))
            finish(parts.last.flatMap { $0.isEmpty ? nil : $0 } ?? segments[0].stamp,
                   sentry ? .sentry : .saved, segments, event)
        } else {
            var run: [ClipSegment] = []
            for s in segments {
                if let last = run.last, s.start.timeIntervalSince(last.start) > recentGap {
                    finish(run[0].stamp, .recent, run, nil)
                    run = []
                }
                run.append(s)
            }
            if !run.isEmpty { finish(run[0].stamp, .recent, run, nil) }
        }
    }

    clips.sort { $0.start == $1.start ? $0.id > $1.id : $0.start > $1.start }
    return Library(clips: clips, encryptedFound: encryptedFound)
}

// MARK: - 폴더 훑기

/// 끌어다 놓거나 고른 경로들을 훑어 영상과 event.json 을 모은다.
/// `FileManager.enumerator` 가 심볼릭 링크와 패키지를 알아서 다룬다.
enum FolderScan {
    struct Result: Sendable {
        var files: [FileRecord] = []
        var events: [String: String] = [:]
        /// 영상처럼 보이지만 열 수 없었던 파일 수
        var unreadable = 0
    }

    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    /// 고른 경로(파일 또는 폴더) 목록 → 상대 경로를 가진 기록들.
    /// 폴더를 골랐다면 폴더 이름이 경로의 첫 칸이 된다(웹 버전의 webkitRelativePath 와 같게).
    static func scan(_ roots: [URL]) -> Result {
        var out = Result()
        let fm = FileManager.default

        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }

            if !isDir.boolValue {
                add(root, path: root.lastPathComponent, to: &out)
                continue
            }
            let base = root.lastPathComponent
            guard let walker = fm.enumerator(at: root,
                                             includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let rel = url.path.hasPrefix(root.path)
                    ? String(url.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    : url.lastPathComponent
                add(url, path: base + "/" + rel, to: &out)
            }
        }
        return out
    }

    private static func add(_ url: URL, path: String, to out: inout Result) {
        let name = url.lastPathComponent
        if name == "event.json" {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                out.events[path.split(separator: "/").dropLast().joined(separator: "/")] = text
            }
            return
        }
        // event.mp4 는 차량이 만든 저해상도 미리보기다
        guard videoExtensions.contains(url.pathExtension.lowercased()), name != "event.mp4" else { return }
        out.files.append(FileRecord(name: name, path: path, url: url))
    }
}
