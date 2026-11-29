// 플레이어 한 대의 상태. 웹 버전 app.js 의 S 객체에 해당한다.

import AVFoundation
import AppKit
import MapKit
import SwiftUI

@MainActor
final class PlayerModel: ObservableObject {
    let clip: Clip
    private unowned let app: AppModel

    let player = AVPlayer()
    @Published private(set) var camera: Camera
    @Published private(set) var comp: Composition?
    @Published private(set) var loadError: String?
    @Published private(set) var isLoading = true

    /// 합성 시간(초) 기준 재생 위치
    @Published var position: Double = 0 { didSet { followMap(); followAddress() } }
    /// 시간 막대를 끄는 중. 이 동안은 주소를 묻지 않고, 손을 뗄 때 한 번 묻는다.
    var isScrubbing = false {
        didSet { if !isScrubbing { followAddress() } }
    }
    @Published var rangeA: Double = 0
    @Published var rangeB: Double = 0
    /// 저장한 순간들(합성 초), 시각 순. 이어 붙인 클립이면 폴더마다 하나씩이다.
    @Published private(set) var eventMarks: [EventMark] = []
    struct EventMark: Sendable {
        var time: Double
        var info: EventInfo
    }
    /// 대표 이벤트: 마지막 저장. 처음 열면 여기로 간다.
    var eventTime: Double? { eventMarks.last?.time }
    /// 시간 막대 뒤에 까는 필름 띠. 클립을 `filmstripCount` 칸으로 고르게 나눈 각 칸 가운데의 프레임.
    @Published private(set) var filmstrip: [CGImage?] = []
    static let filmstripCount = 32
    private var filmstripTask: Task<Void, Never>?
    @Published private(set) var isPlaying = false

    @Published private(set) var telemetry = Telemetry()
    /// 영상을 따라가는 지도. 지도 표시가 꺼져 있거나 텔레메트리가 없으면 nil.
    @Published private(set) var map: MapTrack?
    @Published private(set) var addressTrack: [AddressStamp] = []
    @Published private(set) var addressState: AddressState = .idle

    @Published var options = OverlayOptions.load() {
        didSet {
            options.save()
            if options.map != oldValue.map || options.location != oldValue.location { refreshContext() }
        }
    }
    @Published var mode: ExportMode = .overlay
    /// 영상에 입히는 위반 내용
    @Published var note = ""
    /// 직접 적은 주소. 비워 두면 애플 지도에서 찾은 것을 쓴다.
    @Published var addressOverride = ""

    // 앞차 번호판
    @Published private(set) var plate: PlateResult?
    @Published var plateText = "" { didSet { plate?.text = plateText } }
    @Published private(set) var plateNote = ""
    @Published var selectingPlate = false
    /// 번호판 자리를 찾지 못해 번호판만 골라 달라고 한 참이다
    @Published private(set) var selectingPlateOnly = false
    @Published private(set) var plateProgress: Double?
    private var plateTask: Task<Void, Never>?

    @Published private(set) var exportProgress: Double?
    @Published private(set) var status: Status?
    var isExporting: Bool { exportProgress != nil }

    struct Status: Equatable {
        enum Kind { case normal, warning, error }
        var text: String
        var kind: Kind = .normal
    }

    private var timeObserver: Any?
    private var rateObserver: NSKeyValueObservation?
    private var addressTask: Task<Void, Never>?
    /// 주소를 맞춰 둔(또는 맞추는 중인) 자리(클립 초). 재생 머리가 이 밖으로 나가면 다시 묻는다.
    private var addressSpan: ClosedRange<Double>?
    /// `addressTrack` 이 실제로 덮는 자리(클립 초). 이 밖에서는 낡은 주소 대신 nil 을 보인다.
    private var addressCovers: ClosedRange<Double>?
    private var mapTask: Task<Void, Never>?
    /// 지도 조각이 모자란지 마지막으로 본 자리(클립 초). 1초 넘게 움직였을 때만 다시 본다.
    private var mapCheckedAt = -Double.infinity
    private var exportTask: Task<Void, Never>?

    init(clip: Clip, app: AppModel) {
        self.clip = clip
        self.app = app
        self.camera = clip.cameras.first ?? .front
        player.actionAtItemEnd = .pause
        player.volume = 0
    }

    // MARK: 열고 닫기

    func start() async {
        await load(camera: camera, keepingTime: false)
        guard comp != nil else { return }
        // 텔레메트리는 클립 전체를 한 번에 읽는다 — 1분 파일 하나가 50 ms 안쪽이라 나눌 이유가 없다
        let tele = await TelemetryStore.shared.telemetry(for: clip, from: 0, to: .greatestFiniteMagnitude)
        telemetry = tele
        refreshContext()
    }

    func close() {
        addressTask?.cancel()
        mapTask?.cancel()
        exportTask?.cancel()
        plateTask?.cancel()
        filmstripTask?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        rateObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: 카메라

    func select(camera: Camera) {
        guard camera != self.camera, clip.cameras.contains(camera) else { return }
        Task { await load(camera: camera, keepingTime: true) }
    }

    private func load(camera: Camera, keepingTime: Bool) async {
        // 카메라마다 파일 길이가 달라서 합성 시간이 아니라 실제 시각으로 자리를 옮긴다
        let keep = keepingTime ? comp.map {
            (at: $0.timeline.wallTime(position),
             a: $0.timeline.wallTime(rangeA),
             b: $0.timeline.wallTime(rangeB))
        } : nil

        isLoading = true
        loadError = nil
        defer { isLoading = false }

        let built: Composition
        do {
            built = try await Media.compose(clip: clip, camera: camera)
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? "영상을 열 수 없습니다."
            comp = nil
            return
        }
        self.camera = camera
        comp = built
        makeFilmstrip(built)

        if let timeObserver { player.removeTimeObserver(timeObserver) }
        player.replaceCurrentItem(with: AVPlayerItem(asset: built.asset))
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.position = max(0, t.seconds) }
        }
        rateObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
            let playing = p.timeControlStatus == .playing
            Task { @MainActor in self?.isPlaying = playing }
        }

        let tl = built.timeline
        // 이벤트 시각이 이 클립 안(앞뒤 2분까지 봐준다)이면 표시한다
        eventMarks = clip.events.compactMap { info in
            guard let ev = info.timestamp,
                  ev >= tl.starts[0].addingTimeInterval(-120),
                  ev <= tl.wallTime(tl.duration).addingTimeInterval(120) else { return nil }
            return EventMark(time: tl.time(at: ev), info: info)
        }

        var at = 0.0
        if let keep {
            let a = tl.time(at: keep.a), b = tl.time(at: keep.b)
            if a < b { rangeA = a; rangeB = b } else { rangeA = 0; rangeB = tl.duration }
            at = tl.time(at: keep.at)
        } else if let ev = eventTime {
            rangeA = max(0, ev - 30)
            rangeB = min(tl.duration, ev + 10)
            at = max(0, ev - 10)
        } else {
            rangeA = 0
            rangeB = tl.duration
        }
        await seek(to: at)
        refreshContext()
    }

    // MARK: 재생 조종

    func togglePlay() {
        guard let comp else { return }
        if isPlaying {
            player.pause()
        } else {
            if position >= comp.timeline.duration - 0.1 {
                Task { await seek(to: 0); player.play() }
            } else {
                player.play()
            }
        }
    }

    func pause() { player.pause() }

    func seek(to t: Double) async {
        guard let comp else { return }
        let clamped = min(max(t, 0), max(0, comp.timeline.duration - 0.02))
        position = clamped
        await player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                          toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// 프레임 단위로 넘긴다. 멈춰 있을 때만 정확하다.
    func step(_ frames: Int) {
        guard let comp else { return }
        player.pause()
        Task { await seek(to: position + Double(frames) * comp.frameStep) }
    }

    func skip(_ seconds: Double) {
        Task { await seek(to: position + seconds) }
    }

    /// 이벤트로 간다. 여럿이면 재생 머리 다음 것으로, 마지막 다음이면 처음으로 돌아간다.
    func goToEvent() {
        guard let first = eventMarks.first else { return }
        let next = eventMarks.first { $0.time > position + 0.5 } ?? first
        Task { await seek(to: next.time) }
    }

    func goToEvent(_ i: Int) {
        guard eventMarks.indices.contains(i) else { return }
        Task { await seek(to: eventMarks[i].time) }
    }

    /// 재생 머리에 가장 가까운 이벤트
    private var nearestEventTime: Double? {
        eventMarks.map(\.time).min { abs($0 - position) < abs($1 - position) }
    }

    // MARK: 구간

    func markStart() {
        guard position < rangeB else { return }
        rangeA = position
        refreshContext()
    }

    func markEnd() {
        guard position > rangeA else { return }
        rangeB = position
        refreshContext()
    }

    func rangeAround(_ seconds: Double) {
        guard let comp else { return }
        let a = max(0, position - seconds), b = min(comp.timeline.duration, position + seconds)
        guard b > a else { return }
        rangeA = a; rangeB = b
        refreshContext()
    }

    func eventRange() {
        guard let comp, let ev = nearestEventTime else { return }
        rangeA = max(0, ev - 30)
        rangeB = min(comp.timeline.duration, ev + 10)
        refreshContext()
    }

    /// 손잡이로 줄일 수 있는 가장 짧은 구간
    private var minRange: Double { min(1, comp?.timeline.duration ?? 0) }

    /// 노란 손잡이를 끌 때. 사진첩처럼 재생을 멈추고 손잡이 자리 프레임을 보여 준다.
    func trimStart(to t: Double) {
        rangeA = min(max(0, t), max(0, rangeB - minRange))
        Task { await seek(to: rangeA) }
    }

    func trimEnd(to t: Double) {
        guard let comp else { return }
        rangeB = max(min(comp.timeline.duration, t), rangeA + minRange)
        Task { await seek(to: rangeB) }
    }

    var rangeLength: Double { max(0, rangeB - rangeA) }

    var plan: ExportPlan {
        guard let comp else { return ExportPlan(reencodes: false, estimatedBytes: 0...0, warning: nil) }
        return exportPlan(mode, durationSec: rangeLength,
                          sourceBytes: mode == .original ? comp.sourceBytes(rangeA, rangeB) : 0)
    }

    // MARK: 필름 띠

    /// 키프레임 가까이에서 뽑아도 되니 허용 오차를 칸 너비 절반까지 준다. 11분 클립도 금방 찬다.
    private func makeFilmstrip(_ comp: Composition) {
        filmstripTask?.cancel()
        let n = Self.filmstripCount, duration = comp.timeline.duration
        filmstrip = Array(repeating: nil, count: n)
        guard duration > 0 else { return }

        let gen = AVAssetImageGenerator(asset: comp.asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 200, height: 0)
        let tolerance = CMTime(seconds: duration / Double(n) / 2, preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance
        let times = (0..<n).map {
            CMTime(seconds: (Double($0) + 0.5) / Double(n) * duration, preferredTimescale: 600)
        }
        filmstripTask = Task { [weak self] in
            for await result in gen.images(for: times) {
                guard !Task.isCancelled, let self else { return }
                guard let image = try? result.image,
                      let i = times.firstIndex(of: result.requestedTime) else { continue }
                self.filmstrip[i] = image
            }
        }
    }

    // MARK: 지도·주소

    /// 지도·주소를 켜고 끈다. 둘 다 구간과 상관없이 재생 머리를 따라간다
    /// (`followMap`, `followAddress`). 저장할 때는 구간에 맞춰 따로 채운다.
    private func refreshContext() {
        guard comp != nil, !telemetry.isEmpty else { return }
        if options.map {
            if map == nil {
                map = MapTrack(route: MapMaker.thinned(telemetry.route(0, .greatestFiniteMagnitude)))
            }
            followMap(force: true)
        } else {
            mapTask?.cancel()
            mapTask = nil
            map = nil
        }
        if options.location {
            followAddress()
        } else {
            addressTask?.cancel()
            addressTask = nil
            addressSpan = nil
            addressCovers = nil
            addressTrack = []
            addressState = .idle
        }
    }

    /// 주소를 맞춰 두는 범위: 재생 머리 뒤 30초 ~ 앞 90초
    private static let addressBehind = 30.0, addressAhead = 90.0

    /// 재생 머리가 주소를 맞춰 둔 자리 끝에 다가가거나 벗어나면 그 둘레를 다시 묻는다.
    /// 막대를 끄는 동안은 묻지 않고, 건너뛰기처럼 잇따라 옮기면 0.25초 뒤 마지막 자리만 묻는다.
    private func followAddress() {
        guard options.location, !isScrubbing, let comp,
              let first = telemetry.times.first, let last = telemetry.times.last else { return }
        let here = comp.timeline.clipSeconds(position, origin: clip.start)
        if let span = addressSpan, span.contains(here) {
            // 끝까지 여유가 있거나 그쪽이 클립 끝이면 그대로 둔다
            let roomBehind = here - span.lowerBound >= 5 || span.lowerBound <= first
            let roomAhead = span.upperBound - here >= 20 || span.upperBound >= last
            if roomBehind && roomAhead { return }
        }

        let lo = here - Self.addressBehind, hi = here + Self.addressAhead
        addressSpan = lo...hi
        addressTask?.cancel()
        if addressCovers.map({ !$0.contains(here) }) ?? true { addressState = .loading }
        let street = clip.event?.street

        addressTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            let samples = driveSamples(self.telemetry, lo, hi)
            let track = await AddressFinder.shared.track(for: samples, street: street)
            guard !Task.isCancelled else { return }
            self.addressTrack = track ?? []
            self.addressCovers = track == nil ? nil : lo...hi
            self.addressState = track == nil ? .failed : .ready
            self.addressTask = nil
        }
    }

    /// 저장할 구간의 주소. 재생 머리를 따라가는 것과 따로 구간 전체를 묻는다(대부분 담아 둔 값).
    private func addressForExport(_ a: Double, _ b: Double) async -> [AddressStamp] {
        guard let comp else { return [] }
        let clipA = comp.timeline.clipSeconds(a, origin: clip.start)
        let clipB = comp.timeline.clipSeconds(b, origin: clip.start)
        let samples = driveSamples(telemetry, clipA - 1, clipB + 1)
        return await AddressFinder.shared.track(for: samples, street: clip.event?.street) ?? []
    }

    /// 지도 조각 하나가 그림으로 십여 MB 라 재생 머리 가까운 것만 이만큼 남긴다
    private static let maxMapTiles = 12

    /// 재생 머리 둘레(뒤 5초 ~ 앞 30초)를 덮는 지도 조각이 모자라면 받아 온다.
    private func followMap(force: Bool = false) {
        guard options.map, mapTask == nil, let comp, let track = map else { return }
        let here = comp.timeline.clipSeconds(position, origin: clip.start)
        guard force || abs(here - mapCheckedAt) >= 1 else { return }
        mapCheckedAt = here
        let centers = MapMaker.plan(along: telemetry.positions(here - 5, here + 30), having: track.tiles)
        guard !centers.isEmpty else { return }

        mapTask = Task { [weak self] in
            var failed = false
            for c in centers {
                guard let route = self?.map?.route, !Task.isCancelled else { return }
                guard let tile = await MapMaker.tile(center: c, route: route) else { failed = true; break }
                guard !Task.isCancelled else { return }
                self?.keep(tile)
            }
            guard let self, !Task.isCancelled else { return }
            self.mapTask = nil
            // 받는 사이 재생 머리가 더 갔을 수 있다. 못 받았으면 1초 더 움직인 뒤에 다시 해 본다.
            if !failed { self.followMap(force: true) }
        }
    }

    private func keep(_ tile: MapTile) {
        guard var track = map else { return }
        track.tiles.append(tile)
        if track.tiles.count > Self.maxMapTiles {
            let here = currentCoordinate ?? tile.center
            track.tiles.sort { MapMaker.distance($0.center, here) < MapMaker.distance($1.center, here) }
            track.tiles.removeLast(track.tiles.count - Self.maxMapTiles)
        }
        map = track
    }

    /// 내보낼 구간을 덮는 지도. 모자란 조각은 받아서 보탠다.
    /// 재생용 보관함과 따로 들고 가므로, 저장하는 동안 재생 머리를 옮겨도 조각이 빠지지 않는다.
    private func mapForExport(_ a: Double, _ b: Double) async -> MapTrack? {
        guard let comp, var track = map else { return nil }
        let clipA = comp.timeline.clipSeconds(a, origin: clip.start)
        let clipB = comp.timeline.clipSeconds(b, origin: clip.start)
        let centers = MapMaker.plan(along: telemetry.positions(clipA - 1, clipB + 1), having: track.tiles)
        track.tiles += await MapMaker.tiles(centers: centers, route: track.route)
        return track
    }

    // MARK: 오버레이

    /// 애플 지도에서 찾은, 지금 위치의 주소
    var detectedAddress: String? {
        guard let comp else { return nil }
        let here = comp.timeline.clipSeconds(position, origin: clip.start)
        // 맞춰 둔 자리 밖이면 낡은 주소를 보이지 않는다 — 곧 새로 묻는다
        guard addressCovers?.contains(here) == true else { return nil }
        return address(in: addressTrack, at: here)
    }

    /// 직접 적은 것이 있으면 그것, 없으면 찾은 것
    var typedAddress: String? {
        let typed = addressOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? nil : typed
    }

    var currentAddress: String? { typedAddress ?? detectedAddress }

    /// 지금 화면에 겹쳐 보여 줄 것. 내보내기도 같은 내용을 쓴다.
    var overlayState: OverlayState {
        guard let comp else { return OverlayState(options: options) }
        let clipSec = comp.timeline.clipSeconds(position, origin: clip.start)
        return OverlayState(wallTime: comp.timeline.wallTime(position),
                            sei: telemetry.frame(at: clipSec),
                            options: options,
                            map: map,
                            address: options.location ? currentAddress : nil,
                            note: note,
                            plate: plateOverlay)
    }

    /// 고른 차에 대해 오버레이가 보여 줄 것.
    private var plateOverlay: PlateOverlay? {
        guard options.plate, let plate else { return nil }
        return PlateOverlay(text: plate.text, crop: plate.crop)
    }

    /// 지금 재생 위치의 좌표. 신고 정보에 보여 주는 바로 그 값이다.
    var currentCoordinate: Coordinate? {
        guard let comp else { return nil }
        let clipSec = comp.timeline.clipSeconds(position, origin: clip.start)
        guard let f = telemetry.frame(at: clipSec), f.hasLocation else { return nil }
        return Coordinate(latitude: f.latitude, longitude: f.longitude)
    }

    /// 좌표를 열어 볼 수 있는 지도들
    enum MapTarget: String, CaseIterable, Identifiable {
        case apple = "애플 지도"
        case naver = "네이버 지도"
        var id: String { rawValue }
    }

    var openableMaps: [MapTarget] { currentCoordinate == nil ? [] : MapTarget.allCases }

    /// 애플 지도는 Maps 앱이 핀을 꽂아 열고, 네이버는 기본 브라우저가 연다.
    func open(in target: MapTarget) {
        guard let c = currentCoordinate else { return }
        let coordinate = CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)
        switch target {
        case .apple:
            let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
            item.name = currentAddress ?? "대시캠"
            item.openInMaps(launchOptions: [
                MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: coordinate),
                MKLaunchOptionsMapSpanKey: NSValue(mkCoordinateSpan:
                    MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)),
            ])
        case .naver:
            // 지도를 그 자리로 옮기기만 하는 ?c=<경도>,<위도>… 와 달리, 좌표를 검색어로 넣으면
            // 그 지점이 결과로 찍히면서 주소까지 함께 나온다. 사람이 직접 검색하는 것과 같다.
            let query = coordText(c.latitude, c.longitude)
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
            guard let url = URL(string: "https://map.naver.com/p/search/\(query)") else { return }
            NSWorkspace.shared.open(url)
        }
    }

    /// 신고 정보에 들어가는 지금 값들
    var report: (time: String, place: String, coordinate: String) {
        guard let comp else { return ("—", "—", "—") }
        let clipSec = comp.timeline.clipSeconds(position, origin: clip.start)
        let sei = telemetry.frame(at: clipSec)
        let coordinate = currentCoordinate.map { coordText($0.latitude, $0.longitude) } ?? "—"
        let text: String
        if let typed = typedAddress {
            text = typed                                   // 직접 적었으면 표시 여부와 상관없이 그대로
        } else if !sei.hasLocation {
            text = clip.event?.place ?? "—"
        } else if !options.location {
            text = "위치 표시가 꺼져 있습니다"
        } else {
            text = detectedAddress ?? (addressState == .failed ? "가져오지 못함" : "주소 찾는 중…")
        }
        return (stamp(comp.timeline.wallTime(position)), text, coordinate)
    }

    // MARK: 저장

    private func feed(for range: (a: Double, b: Double)) -> OverlayFeed {
        OverlayFeed(clipStart: clip.start, telemetry: telemetry, options: options,
                    map: map, addressTrack: addressTrack, addressOverride: typedAddress,
                    note: note, plate: plateOverlay)
    }

    private func meta(at t: Double) -> ExportMeta {
        guard let comp else { return ExportMeta(date: Date()) }
        let fix = telemetry.fix(after: comp.timeline.clipSeconds(t, origin: clip.start))
        return ExportMeta(date: comp.timeline.wallTime(t),
                          latitude: fix?.latitude ?? clip.event?.latitude,
                          longitude: fix?.longitude ?? clip.event?.longitude)
    }

    /// 저장 위치. 이름은 묻지 않고 기본 이름으로 저장 폴더에 바로 둔다.
    /// 같은 이름이 있으면 뒤에 2 를 붙인 새 파일로 할지, 있던 파일을 대치할지만 고르게 한다.
    private func destination(_ name: String) -> URL? {
        let folder = app.saveDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return url }

        let fresh = unique(url)
        let alert = NSAlert()
        alert.messageText = "‘\(name)’ 파일이 이미 있습니다."
        alert.informativeText = "‘\(fresh.lastPathComponent)’ 새 파일로 저장하거나, 있던 파일을 대치할 수 있습니다."
        alert.addButton(withTitle: "새 파일로 저장")
        alert.addButton(withTitle: "대치")
        return alert.runModal() == .alertFirstButtonReturn ? fresh : url
    }

    private func unique(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let base = url.deletingPathExtension().lastPathComponent
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(n)")
                .appendingPathExtension(url.pathExtension)
            n += 1
        }
        return candidate
    }

    func saveVideo() {
        guard let comp, !isExporting else { return }
        player.pause()
        let range = (a: rangeA, b: rangeB)
        guard range.b > range.a else {
            status = Status(text: "구간이 비어 있습니다.", kind: .error)
            return
        }
        let name = "dashcam_\(fileStamp(comp.timeline.wallTime(range.a)))"
            + (mode == .original ? "" : "_overlay") + ".mp4"
        guard let url = destination(name) else { return }

        let mode = self.mode
        let base = feed(for: range)
        let meta = meta(at: range.a)

        exportProgress = 0
        status = Status(text: "준비 중…", kind: .normal)
        exportTask = Task { [weak self] in
            var feed = base
            do {
                if mode != .original, feed.options.location, feed.addressOverride == nil, let self {
                    self.status = Status(text: "주소 찾는 중…")
                    feed.addressTrack = await self.addressForExport(range.a, range.b)
                    try Task.checkCancellation()
                }
                if mode != .original, feed.options.map, let self {
                    self.status = Status(text: "지도 받는 중…")
                    feed.map = await self.mapForExport(range.a, range.b)
                    try Task.checkCancellation()
                }
                let tick: @Sendable (Double) -> Void = { p in
                    Task { @MainActor in
                        guard let self else { return }
                        self.exportProgress = p
                        self.status = Status(text: "저장하는 중… \(Int(p * 100))%")
                    }
                }
                var squeezed: Int?          // 한도를 넘어 평균 비트레이트로 다시 구웠을 때 그 값
                if mode == .original {
                    try await Exporter.exportOriginal(comp, from: range.a, to: range.b,
                                                      meta: meta, to: url, onProgress: tick)
                } else {
                    let rate = try await Exporter.exportOverlay(comp, from: range.a, to: range.b, feed: feed,
                                                                capBytes: reportCapBytes, meta: meta, to: url,
                                                                onProgress: tick)
                    if case .bitrate(let b) = rate { squeezed = b }
                }
                try Task.checkCancellation()
                guard let self else { return }
                let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let over = bytes > reportCapBytes
                self.status = Status(
                    text: "저장됨 — \(url.lastPathComponent) (\(String(format: "%.1f", Double(bytes) / 1e6)) MB)"
                        + (over ? " · 130 MB를 넘습니다. 구간을 줄이세요." : "")
                        + (squeezed.map { " · 130 MB에 맞추느라 \($0 / 1_000_000) Mbps로 줄였습니다." } ?? ""),
                    kind: over ? .warning : .normal)
                self.saved = url
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: url)
                self?.status = nil
            } catch {
                self?.status = Status(text: "저장하지 못했습니다: \(error.localizedDescription)", kind: .error)
            }
            self?.exportProgress = nil
            self?.exportTask = nil
        }
    }

    func saveStill() {
        guard let comp, !isExporting else { return }
        player.pause()
        let at = position
        let name = "dashcam_\(fileStamp(comp.timeline.wallTime(at))).jpg"
        guard let url = destination(name) else { return }
        let base = mode == .original ? nil : feed(for: (rangeA, rangeB))
        let meta = meta(at: at)

        Task { [weak self] in
            var feed = base
            do {
                if feed?.options.location == true, feed?.addressOverride == nil, let self {
                    feed?.addressTrack = await self.addressForExport(at, at)
                }
                if feed?.options.map == true, let self {
                    feed?.map = await self.mapForExport(at, at)
                }
                try await Exporter.still(comp, at: at, feed: feed, meta: meta, to: url)
                self?.status = Status(text: "정지 화면 저장됨 — \(url.lastPathComponent)")
                self?.saved = url
            } catch {
                self?.status = Status(text: "저장하지 못했습니다: \(error.localizedDescription)", kind: .error)
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    /// 마지막으로 저장한 파일. Finder 에서 보기 단추가 쓴다.
    @Published private(set) var saved: URL?

    func revealSaved() {
        guard let saved else { return }
        NSWorkspace.shared.activateFileViewerSelecting([saved])
    }

    // MARK: 앞차 번호판

    /// 번호판이 들어간 곳을 끌어서 고르는 모드를 켜고 끈다.
    func togglePlateSelection() {
        if plateTask != nil { plateTask?.cancel(); return }
        player.pause()
        selectingPlate.toggle()
        selectingPlateOnly = false
        plateNote = selectingPlate ? "영상에서 번호판이 들어간 곳을 끌어서 선택하세요." : ""
    }

    /// region: 지금 위치에서 번호판이 들어간 네모 (화면 비율).
    /// 그 안에서 번호판 자리를 찾지 못하면 번호판만 다시 골라 달라고 한다.
    func readPlate(region: CGRect) {
        guard let comp else { return }
        let exact = selectingPlateOnly
        selectingPlate = false
        selectingPlateOnly = false
        plateTask?.cancel()
        player.pause()
        let at = position
        plateProgress = 0
        plateNote = "번호판 읽는 중…"

        plateTask = Task { [weak self] in
            do {
                let result = try await PlateReader.read(comp, at: at, region: region, exact: exact) { p in
                    Task { @MainActor in
                        self?.plateProgress = p
                        self?.plateNote = "번호판 읽는 중… \(Int(p * 100))%"
                    }
                }
                try Task.checkCancellation()
                guard let self else { return }
                self.plate = result
                self.plateText = result.text
                self.options.plate = true
                self.plateNote = result.text.isEmpty
                    ? "번호를 읽지 못했습니다. 확대 화면을 보고 직접 입력하세요."
                    : result.uncertain ? "? 자리는 확대 화면을 보고 직접 고치세요." : ""
            } catch is CancellationError {
                self?.plateNote = ""
            } catch PlateError.notLocated {
                self?.selectingPlate = true
                self?.selectingPlateOnly = true
                self?.plateNote = PlateError.notLocated.localizedDescription
            } catch {
                self?.plateNote = error.localizedDescription
            }
            self?.plateProgress = nil
            self?.plateTask = nil
        }
    }

    func clearPlate() {
        plateTask?.cancel()
        plate = nil
        plateText = ""
        plateNote = ""
        selectingPlate = false
        selectingPlateOnly = false
    }

    /// 지금 보고 있는 1분 파일을 Finder 에서 보여 준다.
    func revealSource() {
        guard let comp else { return }
        let seg = comp.segments.last { $0.offset <= position } ?? comp.segments[0]
        NSWorkspace.shared.activateFileViewerSelecting([seg.record.url])
    }
}
