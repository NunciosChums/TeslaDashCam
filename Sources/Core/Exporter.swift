// 구간 저장.
//
// '원본 그대로' 는 압축된 프레임을 그대로 옮긴다(화질 손실 0). 웹 버전은 이걸 하려고
// MP4 상자를 손으로 썼지만, 여기서는 AVAssetExportSession 의 passthrough 가 해 준다.
//
// '시각·지도 입히기' 는 디코딩 → 오버레이 → 다시 인코딩이다. 웹 버전의 WebCodecs 자리에
// AVAssetReader/AVAssetWriter 가 들어가고, 인코딩은 VideoToolbox 가 하드웨어로 한다.
//
// 저장 형식은 둘 다 mp4 이고, 촬영 시각과 좌표를 메타데이터로 심는다.
// 파일 자체의 생성·수정 날짜도 촬영 시각으로 맞춘다. 안전신문고 같은 신고 사이트는
// 올린 파일의 날짜(브라우저가 읽는 수정 날짜)로 발생 일시를 미리 채워 주기 때문이다.

import AVFoundation
import AppKit
import CoreLocation
import UniformTypeIdentifiers

struct ExportMeta: Sendable {
    var date: Date
    var latitude: Double?
    var longitude: Double?

    /// 메타데이터에 넣는 ISO 6709 좌표 ("+37.5856+127.1570/")
    var iso6709: String? {
        guard let lat = latitude, let lon = longitude else { return nil }
        func f(_ v: Double, _ width: Int) -> String {
            String(format: "%@%0\(width).4f", v < 0 ? "-" : "+", abs(v))
        }
        return f(lat, 7) + f(lon, 8) + "/"
    }
}

/// 스레드를 넘겨도 괜찮다고 내가 보증하는 값. AVFoundation 객체 몇 개가 Sendable 표시를
/// 달고 있지 않아 쓴다.
struct Unsafe<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

enum ExportError: LocalizedError {
    case cancelled
    case failed(String)
    case noFrames
    /// 쓰는 중에 크기 한도를 넘었다 (exportOverlay 가 받아 비트레이트를 낮춰 다시 굽는다)
    case overBudget

    var errorDescription: String? {
        switch self {
        case .cancelled: return nil
        case .failed(let m): return m
        case .noFrames: return "구간에 영상이 없습니다."
        case .overBudget: return "크기 한도를 넘었습니다."
        }
    }
}

/// 한 프레임마다 오버레이가 필요한 것들. 내보내기가 돌기 전에 한 번 모아 둔다.
struct OverlayFeed {
    var clipStart: Date
    var telemetry: Telemetry
    var options: OverlayOptions
    var map: MapTrack?
    var addressTrack: [AddressStamp]
    /// 사람이 직접 적은 주소. 있으면 지오코더가 찾은 것 대신 이것을 쓴다.
    var addressOverride: String?
    var note: String
    /// 고른 차의 번호판 표시. 구간 내내 같은 값이라 시각에 따라 달라지지 않는다.
    var plate: PlateOverlay?

    func state(at t: Double, timeline: Timeline) -> OverlayState {
        let clipSec = timeline.clipSeconds(t, origin: clipStart)
        return OverlayState(wallTime: timeline.wallTime(t),
                            sei: telemetry.frame(at: clipSec),
                            options: options,
                            map: map,
                            address: options.location
                                ? (addressOverride ?? address(in: addressTrack, at: clipSec)) : nil,
                            note: note,
                            plate: plate)
    }
}

enum Exporter {

    // MARK: - 원본 그대로 (무손실)

    static func exportOriginal(_ comp: Composition, from a: Double, to b: Double,
                               meta: ExportMeta, to url: URL,
                               onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: comp.asset,
                                                 presetName: AVAssetExportPresetPassthrough) else {
            throw ExportError.failed("원본 복사를 시작할 수 없습니다.")
        }
        let types = session.supportedFileTypes
        session.outputFileType = types.contains(.mp4) ? .mp4 : .mov
        try? FileManager.default.removeItem(at: url)       // 대치를 골랐을 때. 내보내기는 있는 파일에 쓰지 못한다.
        session.outputURL = url
        session.shouldOptimizeForNetworkUse = true
        session.timeRange = CMTimeRange(start: CMTime(seconds: a, preferredTimescale: 600),
                                        end: CMTime(seconds: b, preferredTimescale: 600))
        session.metadata = metadata(meta)

        let box = Unsafe(session)                    // progress 는 어느 스레드에서 읽어도 된다
        let ticker = Task {
            while !Task.isCancelled {
                onProgress(Double(box.value.progress))
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        defer { ticker.cancel() }

        await session.export()
        try Task.checkCancellation()
        switch session.status {
        case .completed:
            stampFileDates(url, meta.date)
            onProgress(1)
        case .cancelled: throw ExportError.cancelled
        default: throw ExportError.failed(session.error?.localizedDescription ?? "원본을 복사하지 못했습니다.")
        }
    }

    /// 촬영 시각과 좌표. 공통 식별자로 넣으면 AVFoundation 이 mp4 에 맞는 자리에 써 준다.
    static func metadata(_ meta: ExportMeta) -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        let date = AVMutableMetadataItem()
        date.identifier = .commonIdentifierCreationDate
        date.dataType = kCMMetadataBaseDataType_UTF8 as String
        date.value = ISO8601DateFormatter.exportFormatter.string(from: meta.date) as NSString
        date.extendedLanguageTag = "und"
        items.append(date)

        if let iso = meta.iso6709 {
            let loc = AVMutableMetadataItem()
            loc.identifier = .commonIdentifierLocation
            loc.dataType = kCMMetadataBaseDataType_UTF8 as String
            loc.value = iso as NSString
            loc.extendedLanguageTag = "und"
            items.append(loc)
        }
        return items
    }

    // MARK: - 오버레이 입혀 다시 인코딩

    /// 품질 기준(overlayQuality)으로 굽는다. 장면에 맞춰 비트를 쓰니 쉬운 장면은 훨씬 작아진다.
    /// 다만 크기를 미리 알 수 없어서, capBytes 를 넘으면 그 한도에 맞춘 평균 비트레이트로
    /// 처음부터 다시 굽는다. 실제로 쓴 방식을 돌려준다.
    @discardableResult
    static func exportOverlay(_ comp: Composition, from a: Double, to b: Double,
                              feed: OverlayFeed, capBytes: Int?, meta: ExportMeta, to url: URL,
                              onProgress: @escaping @Sendable (Double) -> Void) async throws -> VideoRate {
        let first = VideoRate.quality(overlayQuality)
        do {
            try await encodeOverlay(comp, from: a, to: b, feed: feed, rate: first, byteLimit: capBytes,
                                    meta: meta, to: url, onProgress: onProgress)
            return first
        } catch ExportError.overBudget {
            let rate = VideoRate.bitrate(fallbackBitrate(durationSec: b - a, capBytes: capBytes ?? reportCapBytes))
            onProgress(0)
            try await encodeOverlay(comp, from: a, to: b, feed: feed, rate: rate, byteLimit: nil,
                                    meta: meta, to: url, onProgress: onProgress)
            return rate
        }
    }

    /// 한 번 굽기. byteLimit 이 있으면 넘거나 넘을 게 뻔해지는 순간 멈추고 overBudget 을 던진다.
    static func encodeOverlay(_ comp: Composition, from a: Double, to b: Double,
                              feed: OverlayFeed, rate: VideoRate, byteLimit: Int?,
                              meta: ExportMeta, to url: URL,
                              onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard let track = try await comp.asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.noFrames
        }
        let width = Int(comp.size.width.rounded()), height = Int(comp.size.height.rounded())
        let start = CMTime(seconds: a, preferredTimescale: 600)
        let end = CMTime(seconds: b, preferredTimescale: 600)

        let reader = try AVAssetReader(asset: comp.asset)
        reader.timeRange = CMTimeRange(start: start, end: end)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ])
        output.alwaysCopiesSampleData = true          // 이 버퍼 위에 바로 그린다
        guard reader.canAdd(output) else { throw ExportError.failed("영상을 읽을 수 없습니다.") }
        reader.add(output)

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.metadata = metadata(meta)
        // 키프레임 간격은 1초. 4초로 늘려도 같은 크기에서 화질이 1% 도 안 올라 탐색 정확도를 택했다.
        var compression: [String: Any] = [
            AVVideoMaxKeyFrameIntervalKey: max(1, Int(comp.frameRate.rounded())),
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAllowFrameReorderingKey: true,
        ]
        switch rate {
        case .quality(let q): compression[AVVideoQualityKey] = q
        case .bitrate(let b): compression[AVVideoAverageBitRateKey] = b
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else {
            throw ExportError.failed("\(width)×\(height) H.264 인코딩을 지원하지 않습니다.")
        }
        writer.add(input)
        // 읽어 온 픽셀 버퍼를 그 위에 그린 뒤 그대로 인코더에 넘긴다 (복사 없음)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                           sourcePixelBufferAttributes: nil)

        guard reader.startReading(), writer.startWriting() else {
            throw ExportError.failed(writer.error?.localizedDescription
                                     ?? reader.error?.localizedDescription ?? "저장을 시작할 수 없습니다.")
        }
        writer.startSession(atSourceTime: .zero)

        let span = max(0.001, b - a)
        var frames = 0
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        func stop(_ error: Error) async throws -> Never {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        while true {
            if Task.isCancelled { try await stop(ExportError.cancelled) }
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 4_000_000)
                if Task.isCancelled { try await stop(ExportError.cancelled) }
            }
            guard let sample = output.copyNextSampleBuffer() else { break }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }

            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let t = max(a, pts.seconds)

            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer),
               let cg = CGContext(data: base,
                                  width: CVPixelBufferGetWidth(buffer),
                                  height: CVPixelBufferGetHeight(buffer),
                                  bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) {
                let state = feed.state(at: t, timeline: comp.timeline)
                Overlay.render(state, size: CGSize(width: cg.width, height: cg.height), in: cg)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])

            let at = CMTimeMaximum(.zero, CMTimeSubtract(pts, start))
            if !adaptor.append(buffer, withPresentationTime: at) {
                try await stop(ExportError.failed(writer.error?.localizedDescription ?? "프레임을 쓰지 못했습니다."))
            }
            frames += 1
            let done = (t - a) / span
            onProgress(min(0.98, done))

            // 1초에 한 번쯤 쓴 크기를 본다. 이미 넘었거나, 1/5 을 지나서 이 속도면 한참 넘을 때 멈춘다.
            if let limit = byteLimit, frames % max(1, Int(comp.frameRate.rounded())) == 0 {
                let written = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                if written > limit || (done >= 0.2 && Double(written) / done > Double(limit) * 1.4) {
                    try await stop(ExportError.overBudget)
                }
            }
        }

        if reader.status == .failed {
            try await stop(ExportError.failed(reader.error?.localizedDescription ?? "영상을 읽지 못했습니다."))
        }
        guard frames > 0 else { try await stop(ExportError.noFrames) }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw ExportError.failed(writer.error?.localizedDescription ?? "저장을 끝내지 못했습니다.")
        }
        if let limit = byteLimit,
           let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > limit {
            try? FileManager.default.removeItem(at: url)
            throw ExportError.overBudget
        }
        stampFileDates(url, meta.date)
        onProgress(1)
    }

    /// 파일의 생성·수정 날짜를 촬영 시각으로. 화면에 찍힌 시각(초 단위)과 똑같도록 초 아래는 버린다.
    /// 날짜를 못 바꿔도 파일은 멀쩡하니 저장 자체를 실패로 만들지 않는다.
    static func stampFileDates(_ url: URL, _ date: Date) {
        let whole = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        try? FileManager.default.setAttributes([.creationDate: whole, .modificationDate: whole],
                                               ofItemAtPath: url.path)
    }

    // MARK: - 정지 화면

    /// 합성 시간 t 의 프레임 한 장. 정확히 그 시각을 집는다.
    static func frame(_ comp: Composition, at t: Double) async throws -> CGImage {
        let gen = AVAssetImageGenerator(asset: comp.asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let (image, _) = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600))
        return image
    }

    /// 지금 화면을 JPEG 으로. 촬영 시각과 좌표를 EXIF 에 넣는다.
    static func still(_ comp: Composition, at t: Double, feed: OverlayFeed?,
                      meta: ExportMeta, to url: URL) async throws {
        let source = try await frame(comp, at: t)
        let width = source.width, height = source.height

        guard let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                 bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                     | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw ExportError.failed("그림을 만들 수 없습니다.")
        }
        cg.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        if let feed {
            let state = feed.state(at: t, timeline: comp.timeline)
            Overlay.render(state, size: CGSize(width: width, height: height), in: cg)
        }
        guard let out = cg.makeImage() else { throw ExportError.failed("그림을 만들 수 없습니다.") }

        try? FileManager.default.removeItem(at: url)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ExportError.failed("파일을 만들 수 없습니다.")
        }
        CGImageDestinationAddImage(dest, out, exifProperties(meta) as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ExportError.failed("그림을 저장하지 못했습니다.") }
        stampFileDates(url, meta.date)
    }

    private static func exifProperties(_ meta: ExportMeta) -> [CFString: Any] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let seconds = TimeZone.current.secondsFromGMT(for: meta.date)
        let offset = String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+",
                            abs(seconds) / 3600, abs(seconds) % 3600 / 60)

        var props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: f.string(from: meta.date),
                kCGImagePropertyExifOffsetTimeOriginal: offset,
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFDateTime: f.string(from: meta.date),
            ],
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ]
        if let lat = meta.latitude, let lon = meta.longitude {
            props[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(lat),
                kCGImagePropertyGPSLatitudeRef: lat < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(lon),
                kCGImagePropertyGPSLongitudeRef: lon < 0 ? "W" : "E",
            ]
        }
        return props
    }
}

extension ISO8601DateFormatter {
    /// 메타데이터에 넣는 현지 시각 표기 (끝에 시간대가 붙는다)
    static let exportFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
