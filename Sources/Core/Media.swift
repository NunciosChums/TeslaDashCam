// 파일 → 재생할 수 있는 합성과 텔레메트리.
//
// 웹 버전은 MP4 상자를 직접 뜯어 1분 파일들을 이어 붙였다. macOS 에서는
// AVMutableComposition 한 줄이 그 일을 하고, 재생·탐색·무손실 자르기까지
// 같은 객체로 처리된다. 직접 읽어야 하는 것은 테슬라의 SEI 뿐이다.

import AVFoundation
import Foundation

enum MediaError: LocalizedError {
    case unreadable
    case emptyRange
    case noVideoTrack

    var errorDescription: String? {
        switch self {
        case .unreadable: return "영상을 열 수 없습니다."
        case .emptyRange: return "구간에 영상이 없습니다."
        case .noVideoTrack: return "영상 트랙이 없습니다."
        }
    }
}

/// 합성 안의 1분 파일 한 칸.
struct CompSegment: Sendable {
    var start: Date
    var record: FileRecord
    var offset: Double
    var duration: Double
}

/// 한 카메라의 1분 파일들을 이어 붙인 것. 재생·내보내기가 모두 이걸 쓴다.
final class Composition {
    let camera: Camera
    let segments: [CompSegment]
    let timeline: Timeline
    let asset: AVComposition
    let size: CGSize
    let frameRate: Float

    init(camera: Camera, segments: [CompSegment], timeline: Timeline,
         asset: AVComposition, size: CGSize, frameRate: Float) {
        self.camera = camera
        self.segments = segments
        self.timeline = timeline
        self.asset = asset
        self.size = size
        self.frameRate = frameRate
    }

    /// 한 프레임의 길이(초). 프레임 단위로 넘길 때 쓴다.
    var frameStep: Double { frameRate > 0 ? 1 / Double(frameRate) : 1.0 / 36 }

    /// [a, b] 구간이 차지하는 원본 바이트. '원본 그대로' 저장의 크기 어림값.
    func sourceBytes(_ a: Double, _ b: Double) -> Int {
        var n = 0.0
        for s in segments where s.duration > 0 {
            let overlap = max(0, min(s.offset + s.duration, b) - max(s.offset, a))
            guard overlap > 0 else { continue }
            let size = (try? s.record.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            n += Double(size) * overlap / s.duration
        }
        return Int(n)
    }
}

// MARK: - 합성 만들기

enum Media {
    /// 한 카메라의 1분 파일들을 차례로 이어 붙인다. 열리지 않는 파일은 건너뛴다.
    static func compose(clip: Clip, camera: Camera) async throws -> Composition {
        let comp = AVMutableComposition()
        guard let dest = comp.addMutableTrack(withMediaType: .video,
                                             preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MediaError.noVideoTrack
        }
        var segments: [CompSegment] = []
        var skipped: [String] = []
        var size = CGSize.zero
        var fps: Float = 36

        for seg in clip.segments {
            guard let rec = seg.files[camera] else { continue }
            do {
                let asset = AVURLAsset(url: rec.url,
                                       options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                guard let src = try await asset.loadTracks(withMediaType: .video).first else {
                    throw MediaError.unreadable
                }
                let duration = try await asset.load(.duration)
                guard duration.isNumeric, duration.seconds > 0 else { throw MediaError.unreadable }

                let offset = comp.duration
                try dest.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: src, at: offset)
                let placed = comp.duration - offset

                if size == .zero {
                    size = try await src.load(.naturalSize)
                    let rate = try await src.load(.nominalFrameRate)
                    if rate > 1 { fps = rate }
                }
                segments.append(CompSegment(start: seg.start, record: rec,
                                            offset: offset.seconds, duration: placed.seconds))
            } catch {
                skipped.append(rec.name)
            }
        }
        guard !segments.isEmpty, size != .zero else { throw MediaError.unreadable }

        let timeline = Timeline(starts: segments.map(\.start),
                                offsets: segments.map(\.offset),
                                duration: comp.duration.seconds,
                                skipped: skipped)
        return Composition(camera: camera, segments: segments, timeline: timeline,
                           asset: comp, size: size, frameRate: fps)
    }

    // MARK: - 텔레메트리 읽기

    struct TeleEntry: Sendable {
        /// 파일 안에서의 초
        var time: Double
        var frame: SeiFrame
    }

    /// 압축 샘플을 그대로 지나가며 SEI 만 꺼낸다. 디코딩하지 않으므로 빠르다.
    static func readTelemetry(_ url: URL) async -> [TeleEntry] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let formats = try? await track.load(.formatDescriptions),
              let fd = formats.first else { return [] }

        let codec: SEI.Codec
        switch CMFormatDescriptionGetMediaSubType(fd) {
        case kCMVideoCodecType_H264: codec = .h264
        case kCMVideoCodecType_HEVC: codec = .hevc
        default: return []                               // SEI 모양을 모르는 코덱
        }
        let lengthSize = nalLengthSize(fd)
        let origin = ((try? await track.load(.timeRange))?.start ?? .zero).seconds

        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)   // nil = 그대로
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var out: [TeleEntry] = []
        out.reserveCapacity(2200)
        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds - origin
            if let block = CMSampleBufferGetDataBuffer(sample) {
                var total = 0
                var pointer: UnsafeMutablePointer<Int8>?
                if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                               totalLengthOut: &total, dataPointerOut: &pointer) == noErr,
                   let p = pointer, total > 0 {
                    let raw = UnsafeRawBufferPointer(start: p, count: total)
                    if let f = SEI.frame(fromSample: raw, lengthSize: lengthSize, codec: codec) {
                        out.append(TeleEntry(time: pts, frame: f))
                    }
                } else {
                    // 조각난 블록 버퍼: 어쩔 수 없이 한 번 복사한다
                    let total = CMBlockBufferGetDataLength(block)
                    var bytes = [UInt8](repeating: 0, count: total)
                    if CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total,
                                                  destination: &bytes) == noErr,
                       let f = bytes.withUnsafeBytes({ SEI.frame(fromSample: $0, lengthSize: lengthSize, codec: codec) }) {
                        out.append(TeleEntry(time: pts, frame: f))
                    }
                }
            }
        }
        reader.cancelReading()
        out.sort { $0.time < $1.time }
        return out
    }

    /// avcC/hvcC 의 길이 접두 바이트 수. 보통 4.
    static func nalLengthSize(_ fd: CMFormatDescription) -> Int {
        guard let atoms = CMFormatDescriptionGetExtension(
                fd, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                as? [String: Any] else { return 4 }
        if let avcC = atoms["avcC"] as? Data, avcC.count > 4 {
            return Int(avcC[4] & 3) + 1
        }
        if let hvcC = atoms["hvcC"] as? Data, hvcC.count > 21 {
            return Int(hvcC[21] & 3) + 1
        }
        return 4
    }

    /// 사진 앱 등을 거쳐 테슬라 이름을 잃은 파일에, 영상 안에 적힌 촬영 시각으로 이름을 되돌려 준다.
    /// 되돌릴 수 없으면 nil (그 파일은 건너뛴다).
    static func adopt(_ rec: FileRecord) async -> FileRecord? {
        if parseName(rec.name) != nil { return rec }
        let asset = AVURLAsset(url: rec.url)
        guard let item = try? await asset.load(.creationDate),
              let date = try? await item.load(.dateValue) else { return nil }

        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = f.string(from: date) + "-front.mp4"
        var out = rec
        out.name = name
        out.path = rec.path.split(separator: "/").dropLast().joined(separator: "/")
        out.path = out.path.isEmpty ? name : out.path + "/" + name
        out.guessed = true
        return out
    }
}

// MARK: - 텔레메트리 모음

/// 파일마다 한 번만 읽고 담아 둔다. 한 파일이 약 2천 칸, 100 KB 정도라 넉넉히 들고 있어도 된다.
actor TelemetryStore {
    static let shared = TelemetryStore()

    private var cache: [URL: [Media.TeleEntry]] = [:]
    private var order: [URL] = []
    private let limit = 72                                // 카메라 6대 × 12분

    private func entries(for url: URL) async -> [Media.TeleEntry] {
        if let hit = cache[url] { return hit }
        let read = await Media.readTelemetry(url)
        cache[url] = read
        order.append(url)
        while order.count > limit, let old = order.first {
            order.removeFirst()
            cache[old] = nil
        }
        return read
    }

    /// [fromSec, toSec] (클립 시작부터의 초)에 걸치는 1분 파일들의 텔레메트리.
    /// 전방 카메라를 먼저 쓴다. 열쇠는 클립 시작부터의 초이므로 모든 카메라에서 맞아떨어진다.
    func telemetry(for clip: Clip, from: Double, to: Double) async -> Telemetry {
        let origin = clip.start
        var times: [Double] = []
        var frames: [SeiFrame] = []

        for seg in clip.segments {
            let base = seg.start.timeIntervalSince(origin)
            if base > to + 1 || base + 90 < from { continue }
            guard let rec = seg.files[.front] ?? Camera.allCases.compactMap({ seg.files[$0] }).first else { continue }
            for x in await entries(for: rec.url) {
                times.append(base + x.time)
                frames.append(x.frame)
            }
        }
        return Telemetry(times: times, frames: frames)
    }
}
