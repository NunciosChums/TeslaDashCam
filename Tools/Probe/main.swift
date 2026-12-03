// 코어 코드를 실제 TeslaCam 폴더에 대고 확인하는 작은 명령줄 도구.
// UI 없이 돌기 때문에 이식이 맞았는지 빨리 가늠할 수 있다.
//
//   ./check.sh ~/Downloads/sample

import AVFoundation
import AppKit
import Foundation
import MapKit

let args = Array(CommandLine.arguments.dropFirst())
// 좌표 하나만 주소로 바꿔 보기: ./check.sh --where 34.84231,128.70131
if let i = args.firstIndex(of: "--where"), args.count > i + 1 {
    let n = args[i + 1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard n.count == 2 else { print("쓰임새: --where <위도>,<경도>"); exit(2) }
    let sample = DriveSample(time: 0, latitude: n[0], longitude: n[1], heading: 0, speedMps: 0)
    let street = args.count > i + 2 && !args[i + 2].hasPrefix("--") ? args[i + 2] : nil
    switch await AddressFinder.shared.track(for: [sample], street: street) {
    case .none: print("⚠︎ 조회 실패 (네트워크?)")
    case .some(let track) where track.isEmpty: print("주소 없음")
    case .some(let track): print(track[0].address)
    }
    exit(0)
}

guard let root = args.first else {
    print("쓰임새: probe <TeslaCam 폴더> [카메라]")
    print("        probe --where <위도>,<경도> [차량이 적어 둔 도로명]")
    exit(2)
}

// ---------- 1. 폴더 훑기 ----------

let scan = FolderScan.scan([URL(fileURLWithPath: root)])
let lib = buildClips(files: scan.files, events: scan.events)
print("■ 폴더: \(root)")
print("  영상 \(scan.files.count)개, event.json \(scan.events.count)개, 암호화 클립 \(lib.encryptedFound ? "있음" : "없음")")
print("  클립 \(lib.clips.count)개")
for c in lib.clips {
    let ev = c.event?.timestamp.map { "이벤트 " + stamp($0) } ?? "이벤트 없음"
    print("  · \(stamp(c.start))  \(c.kind.label)  \(c.segments.count)분  "
          + "카메라 \(c.cameras.map(\.label).joined(separator: "/"))  \(ev)  \(c.event?.reasonLabel ?? "-")  \(c.event?.place ?? "-")")
}
// 바로 다시 저장해 영상이 이어지는 폴더 (목록의 🔗 표시)
let byTime = lib.clips.sorted { $0.start < $1.start }
for (a, b) in zip(byTime, byTime.dropFirst()) where continues(a, b) {
    print("  🔗 \(a.id) → \(b.id)")
}
if args.contains("--merge") {
    // 이어지는 폴더를 모두 이어 붙여 본다. 합성과 끊긴 자리 계산을 확인하는 용도.
    var groups: [[String]] = []
    for (a, b) in zip(byTime, byTime.dropFirst()) where continues(a, b) {
        if groups.last?.last == a.id { groups[groups.count - 1].append(b.id) } else { groups.append([a.id, b.id]) }
    }
    for m in applyMerges(lib.clips, groups: groups) where m.isMerged {
        let comp = try await Media.compose(clip: m, camera: .front)
        let evs = m.events.compactMap(\.timestamp).map { String(stamp($0).suffix(8)) }
        print("  ⛓ \(m.subtitle)  길이 \(clock(comp.timeline.duration))  저장 \(evs.joined(separator: ", "))"
              + "  끊긴 자리 \(comp.timeline.breaks().map(clock))")
    }
    exit(0)
}
guard let clip = lib.clips.first else { exit(1) }

// ---------- 2. 합성 ----------

let camera = args.count > 1 ? Camera(rawValue: args[1]) ?? .front : .front
let comp = try await Media.compose(clip: clip, camera: camera)
print("\n■ 합성 (\(camera.label))")
print("  \(Int(comp.size.width))×\(Int(comp.size.height))  \(String(format: "%.2f", comp.frameRate)) fps  "
      + "길이 \(String(format: "%.2f", comp.timeline.duration))초  칸 \(comp.segments.count)개")
for s in comp.segments.prefix(3) {
    print("  · \(stamp(s.start))  offset \(String(format: "%.3f", s.offset))  길이 \(String(format: "%.3f", s.duration))  \(s.record.name)")
}
if !comp.timeline.skipped.isEmpty { print("  건너뜀: \(comp.timeline.skipped.joined(separator: ", "))") }
print("  처음 \(stamp(comp.timeline.wallTime(0)))  끝 \(stamp(comp.timeline.wallTime(comp.timeline.duration)))")

// ---------- 3. 텔레메트리 (SEI) ----------

let t0 = Date()
let tele = await TelemetryStore.shared.telemetry(for: clip, from: 0, to: comp.timeline.duration + 1)
let took = Date().timeIntervalSince(t0)
print("\n■ 텔레메트리")
print("  \(tele.frames.count)개 프레임, \(String(format: "%.2f", took))초 걸림")
if tele.isEmpty {
    print("  ⚠︎ SEI 를 하나도 읽지 못했습니다 — 파서를 확인해야 합니다")
} else {
    let located = tele.frames.filter(\.hasLocation).count
    print("  좌표 있는 프레임 \(located)개 (\(located * 100 / max(1, tele.frames.count))%)")
    for t in stride(from: 0.0, through: min(tele.times.last ?? 0, 240), by: 60) {
        guard let f = tele.frame(at: t) else { print("  · \(Int(t))초: 없음"); continue }
        print(String(format: "  · %3d초: %@  %@  기어 %@  방위 %5.1f°  핸들 %6.1f°  가속 %3d%%  %@%@%@%@",
                     Int(t), speedText(f.speedMps),
                     f.hasLocation ? coordText(f.latitude, f.longitude) : "좌표 없음",
                     f.gearLabel, f.heading, Double(f.steeringAngle), Int(f.acceleratorFraction * 100),
                     f.brake ? "제동 " : "", f.blinkerLeft ? "◀ " : "", f.blinkerRight ? "▶ " : "",
                     f.autopilotLabel ?? ""))
    }
    let route = tele.route(0, comp.timeline.duration)
    print("  주행 경로 \(route.count)점, 1초 표본 \(driveSamples(tele, 0, comp.timeline.duration).count)개")
}

// ---------- 4. 이벤트 시각 ----------

if let ev = clip.event?.timestamp {
    let at = comp.timeline.time(at: ev)
    print("\n■ 이벤트 \(stamp(ev)) → 합성 \(String(format: "%.2f", at))초 (되돌리면 \(stamp(comp.timeline.wallTime(at))))")
}

// ---------- 5. 내보내기 계획 ----------

print("\n■ 내보내기 계획 (40초 구간)")
for mode in ExportMode.allCases {
    let plan = exportPlan(mode, durationSec: 40, sourceBytes: comp.sourceBytes(0, 40))
    print("  · \(mode.label): \(plan.estimatedText)"
          + (plan.warningText.map { "  — " + $0 } ?? ""))
}

// ---------- 6. 자를 구간 정하기 (이벤트 앞 30초 ~ 뒤 10초) ----------

let outDir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp/dashcam-probe")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let eventTime = clip.event?.timestamp.map { comp.timeline.time(at: $0) }
// --at HH:MM:SS 로 이벤트 시각 대신 그날의 다른 시각을 본다 (영상 위 시계 기준)
let atTime: Double? = args.firstIndex(of: "--at").flatMap { i -> Double? in
    guard args.count > i + 1 else { return nil }
    let hms = args[i + 1].split(separator: ":").compactMap { Int($0) }
    guard hms.count == 3 else { return nil }
    let day = comp.timeline.wallTime(0)
    let date = Calendar.current.date(bySettingHour: hms[0], minute: hms[1], second: hms[2], of: day)
    return date.map { comp.timeline.time(at: $0) }
}
let center = atTime ?? eventTime ?? comp.timeline.duration / 2
let range = (a: max(0, center - 30), b: min(comp.timeline.duration, center + 10))
print("\n■ 구간 \(String(format: "%.1f–%.1f", range.a, range.b))초 (\(Int(range.b - range.a))초)")

let clipA = comp.timeline.clipSeconds(range.a, origin: clip.start)
let clipB = comp.timeline.clipSeconds(range.b, origin: clip.start)

// ---------- 7. 지도 (MKMapSnapshotter) ----------

let route = MapMaker.thinned(tele.route(0, .greatestFiniteMagnitude))
let centers = MapMaker.plan(along: tele.positions(clipA, clipB), having: [])
print("\n■ 지도 (영상을 따라가는 조각)")
print("  클립 경로 \(route.count)점, 구간에 필요한 조각 \(centers.count)장")
let tMap = Date()
let tiles = await MapMaker.tiles(centers: centers, route: route)
let map: MapTrack? = tiles.isEmpty ? nil : MapTrack(route: route, tiles: tiles)
if let first = tiles.first {
    print(String(format: "  %d장 받음, %.1f초 걸림", tiles.count, Date().timeIntervalSince(tMap)))
    print(String(format: "  그림 %d×%d 포인트, 1 m = %.3f 포인트 (창 %.0f m)",
                 Int(first.image.size.width), Int(first.image.size.height), first.pointsPerMeter, MapMaker.view))
    // 좌표 → 그림 좌표 방향. 조각 가운데에서 일부러 멀리 떨어진 네 점을 찍어 본다.
    let c = first.center, d = MapMaker.cover / 4 / MapMaker.metersPerDegree
    let north = first.project(c.latitude + d, c.longitude)
    let south = first.project(c.latitude - d, c.longitude)
    let west = first.project(c.latitude, c.longitude - d)
    let east = first.project(c.latitude, c.longitude + d)
    print(String(format: "  북 y %.1f / 남 y %.1f  →  %@", north.y, south.y,
                 north.y < south.y ? "북쪽이 위 (맞음)" : "⚠︎ 위아래 뒤집힘"))
    print(String(format: "  서 x %.1f / 동 x %.1f  →  %@", west.x, east.x,
                 west.x < east.x ? "동쪽이 오른쪽 (맞음)" : "⚠︎ 좌우 뒤집힘"))
    let uncovered = tele.positions(clipA, clipB).filter { !map!.covers($0) }.count
    print("  구간 안에서 조각 밖으로 나가는 자리: \(uncovered)곳" + (uncovered == 0 ? " (맞음)" : " ⚠︎"))
    if let tiff = first.image.tiffRepresentation,
       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try png.write(to: outDir.appendingPathComponent("map.png"))
        print("  저장: \(outDir.appendingPathComponent("map.png").path)")
    }
} else if centers.isEmpty {
    print("  구간에 좌표가 없습니다")
} else {
    print("  ⚠︎ 지도를 받지 못했습니다 (네트워크?)")
}

// ---------- 8. 주소 (CLGeocoder) ----------

print("\n■ 주소")
let samples = driveSamples(tele, clipA - 1, clipB + 1)
let t1 = Date()
let track = await AddressFinder.shared.track(for: samples, street: clip.event?.street)
print("  표본 \(samples.count)개, \(String(format: "%.1f", Date().timeIntervalSince(t1)))초 걸림")
if let track {
    if track.isEmpty { print("  주소를 찾지 못함") }
    for x in track.prefix(6) { print(String(format: "  · %6.1f초  %@", x.time, x.address)) }
} else {
    print("  ⚠︎ 조회 실패 (네트워크?) — 차량이 적어 둔 도로명: \(clip.event?.street ?? "없음")")
}

// ---------- 9. 오버레이 한 장 그려 보기 ----------

let feed = OverlayFeed(clipStart: clip.start, telemetry: tele, options: OverlayOptions(),
                       map: map, addressTrack: track ?? [], note: "신호위반", plate: nil)
let stillURL = outDir.appendingPathComponent("overlay.jpg")
let fix = tele.fix(after: clipA)
let meta = ExportMeta(date: comp.timeline.wallTime(center),
                      latitude: fix?.latitude ?? clip.event?.latitude,
                      longitude: fix?.longitude ?? clip.event?.longitude)
let t2 = Date()
try await Exporter.still(comp, at: center, feed: feed, meta: meta, to: stillURL)
print("\n■ 오버레이 정지 화면")
print("  \(String(format: "%.1f", Date().timeIntervalSince(t2)))초, "
      + "\(((try? stillURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1000) KB")
print("  저장: \(stillURL.path)")

// ---------- 10. 저장 (mp4) ----------

if args.contains("--export") {
    for mode in ExportMode.allCases {
        let url = outDir.appendingPathComponent("export-\(mode.rawValue).mp4")
        // --cap <MB> 로 한도를 낮춰 '넘으면 다시 굽기' 를 시험할 수 있다
        let cap = args.firstIndex(of: "--cap").flatMap { args.count > $0 + 1 ? Int(args[$0 + 1]) : nil }
            .map { $0 * 1_000_000 } ?? reportCapBytes
        let t = Date()
        do {
            var how = ""
            if mode == .original {
                try await Exporter.exportOriginal(comp, from: range.a, to: range.b, meta: meta, to: url,
                                                  onProgress: { _ in })
            } else {
                switch try await Exporter.exportOverlay(comp, from: range.a, to: range.b, feed: feed,
                                                        capBytes: cap, meta: meta, to: url, onProgress: { _ in }) {
                case .quality(let q): how = ", 품질 \(q)"
                case .bitrate(let b): how = ", 한도 \(cap / 1_000_000) MB 넘어 \(b / 1_000_000) Mbps 로 다시"
                }
            }
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            print("\n■ 저장 — \(mode.label)")
            print("  \(String(format: "%.1f", Double(bytes) / 1e6)) MB (\(String(format: "%.1f", Double(bytes) * 8 / (range.b - range.a) / 1e6)) Mbps)"
                  + "\(how), \(String(format: "%.1f", Date().timeIntervalSince(t)))초")
            print("  \(url.path)")
            let saved = AVURLAsset(url: url)
            let d = try await saved.load(.duration)
            print(String(format: "  길이 %.2f초", d.seconds))
            if let created = try? await saved.load(.creationDate), let v = try? await created.load(.stringValue) {
                print("  촬영 시각 메타데이터: \(v)")
            }
            let meta = try await saved.load(.metadata)
            for m in meta where m.commonKey == .commonKeyLocation {
                print("  좌표 메타데이터: \(try await m.load(.stringValue) ?? "-")")
            }
        } catch {
            print("\n■ 저장 — \(mode.label): ⚠︎ \(error.localizedDescription)")
        }
    }
}

// ---------- 11. 번호판 (Vision) ----------

if let i = args.firstIndex(of: "--plate"), args.count > i + 1 {
    let n = args[i + 1].split(separator: ",").compactMap { Double($0) }
    guard n.count == 4 else { print("\n■ 번호판: --plate x,y,w,h (화면 비율)"); exit(2) }
    let region = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
    print("\n■ 번호판 — 구역 \(region), \(String(format: "%.1f", center))초")
    let t = Date()
    do {
        let r = try await PlateReader.read(comp, at: center, region: region) { _ in }
        print("  읽은 번호: \(r.text.isEmpty ? "(못 읽음)" : r.text)\(r.uncertain ? "  (? 자리는 확실하지 않음)" : "")")
        print("  \(String(format: "%.1f", Date().timeIntervalSince(t)))초 걸림")
        if let crop = r.crop, let tiff = crop.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let u = outDir.appendingPathComponent("plate.png")
            try png.write(to: u)
            print("  확대 그림: \(Int(crop.size.width))×\(Int(crop.size.height))  \(u.path)")
        }
        // 번호판을 입힌 정지 화면도 한 장
        var feed2 = feed
        feed2.plate = PlateOverlay(text: r.text, crop: r.crop)
        let u = outDir.appendingPathComponent("overlay-plate.jpg")
        try await Exporter.still(comp, at: center, feed: feed2, meta: meta, to: u)
        print("  번호판 넣은 화면: \(u.path)")
    } catch {
        print("  ⚠︎ \(error.localizedDescription)")
    }
}

print("\n완료")
