// 앞차 번호판 읽기.
//
// 웹 버전은 ONNX 글자 검출·인식 모델 두 개를 내려받아 WASM 으로 돌리고, 한글 자모 점수를
// 따로 매기고, 여러 프레임을 서브픽셀로 겹쳐 올리는 400여 줄짜리 공정이었다.
// macOS 에는 Vision 이 들어 있고 한국어(ko-KR) 를 지원하므로, 여기서는
//   ① 고른 자리를 잘라 크게 키우고 ② Vision 으로 읽고 ③ 여러 프레임의 결과를 표로 모은다.
// 모델을 내려받지 않고, 영상은 이 Mac 밖으로 나가지 않는다.

import AVFoundation
import AppKit
import CoreImage
import Vision

/// 읽어 낸 번호판.
struct PlateResult {
    var text: String
    /// 가장 또렷한 프레임을 키우고 다듬은 그림
    var crop: NSImage?
    /// 시간별 번호판 자리 (화면 비율, 왼쪽 위 기준)
    var track: [(time: Double, box: CGRect)]
    var camera: Camera
}

enum PlateError: LocalizedError {
    case cancelled
    case noFrames
    case notFound

    var errorDescription: String? {
        switch self {
        case .cancelled: return nil
        case .noFrames: return "그 자리의 영상을 읽지 못했습니다."
        case .notFound: return "번호를 읽지 못했습니다. 확대 화면을 보고 직접 입력하세요."
        }
    }
}

enum PlateReader {
    /// 앞뒤로 이만큼 훑는다
    private static let span = 0.6
    /// 표본 간격(초)
    private static let step = 0.08
    /// 자른 그림을 이 너비까지 키워 Vision 에 준다
    private static let workWidth = 1100.0

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 한국 번호판 모양: (지역 2자) + 숫자 2~3 + 한글 1 + 숫자 4
    private static let plateShape = try! NSRegularExpression(
        pattern: #"^([가-힣]{2})?\d{2,3}[가-힣]\d{4}$"#)

    static func looksLikePlate(_ text: String) -> Bool {
        let t = normalize(text)
        return plateShape.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) != nil
    }

    /// 읽은 글자에서 번호판에 올 수 없는 것을 떼어 낸다.
    static func normalize(_ text: String) -> String {
        text.unicodeScalars.filter { s in
            (s.value >= 0x30 && s.value <= 0x39) || (s.value >= 0xAC00 && s.value <= 0xD7A3)
        }.map(String.init).joined()
    }

    /// `region`(화면 비율) 안의 차를 `at` 전후로 훑어 번호를 읽는다.
    static func read(_ comp: Composition, at: Double, region: CGRect, camera: Camera,
                     onProgress: @Sendable @escaping (Double) -> Void) async throws -> PlateResult {
        let duration = comp.timeline.duration
        let from = max(0, at - span), to = min(duration, at + span)
        var times: [CMTime] = []
        var t = from
        while t <= to {
            times.append(CMTime(seconds: t, preferredTimescale: 600))
            t += step
        }
        guard !times.isEmpty else { throw PlateError.noFrames }

        let generator = AVAssetImageGenerator(asset: comp.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        struct Sighting {
            var time: Double
            var text: String
            var confidence: Float
            var box: CGRect            // 화면 비율, 왼쪽 위 기준
            var sharpness: Double
            var crop: CGImage
        }
        var sightings: [Sighting] = []
        var done = 0

        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            done += 1
            onProgress(Double(done) / Double(times.count) * 0.9)
            guard case let .success(requestedTime: asked, image: frame, actualTime: _) = result else { continue }

            // 고른 자리를 잘라 Vision 이 읽기 좋은 크기로 키운다
            guard let (crop, cropRect, scale) = enlarge(frame, region: region) else { continue }
            for found in recognise(crop) {
                let box = CGRect(x: (cropRect.minX + found.box.minX / scale) / Double(frame.width),
                                 y: (cropRect.minY + found.box.minY / scale) / Double(frame.height),
                                 width: found.box.width / scale / Double(frame.width),
                                 height: found.box.height / scale / Double(frame.height))
                sightings.append(Sighting(time: asked.seconds, text: found.text,
                                          confidence: found.confidence, box: box,
                                          sharpness: sharpness(crop), crop: crop))
            }
        }
        try Task.checkCancellation()
        onProgress(0.95)

        guard !sightings.isEmpty else {
            // 글자는 못 읽었어도 확대 그림은 보여 준다 — 눈으로 보고 직접 치면 된다
            guard let still = try? await Exporter.frame(comp, at: at),
                  let crop = enlarge(still, region: region)?.0 else { throw PlateError.notFound }
            onProgress(1)
            return PlateResult(text: "",
                               crop: NSImage(cgImage: polish(crop),
                                             size: CGSize(width: crop.width, height: crop.height)),
                               track: [(time: at, box: region)],
                               camera: camera)
        }

        // 가장 많이 나온 번호를 고르고, 같은 값이면 또렷한 쪽을 쓴다
        var score: [String: Double] = [:]
        for s in sightings { score[s.text, default: 0] += Double(s.confidence) + 0.5 }
        let text = score.max { a, b in a.value == b.value ? a.key < b.key : a.value < b.value }!.key
        let agreeing = sightings.filter { $0.text == text }
        let best = agreeing.max { $0.sharpness < $1.sharpness }!

        onProgress(1)
        return PlateResult(text: text,
                           crop: NSImage(cgImage: polish(best.crop), size: CGSize(width: best.crop.width,
                                                                                  height: best.crop.height)),
                           track: agreeing.map { (time: $0.time, box: $0.box) }.sorted { $0.time < $1.time },
                           camera: camera)
    }

    // MARK: Vision

    private struct Reading {
        var text: String
        var confidence: Float
        /// 잘라 키운 그림 안의 자리 (왼쪽 위 기준, 픽셀)
        var box: CGRect
    }

    private static func recognise(_ image: CGImage) -> [Reading] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.usesLanguageCorrection = false            // 번호판은 낱말이 아니다
        request.minimumTextHeight = 0.04

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])

        var out: [Reading] = []
        let w = Double(image.width), h = Double(image.height)
        for observation in request.results ?? [] {
            for candidate in observation.topCandidates(3) {
                let text = normalize(candidate.string)
                guard looksLikePlate(text) else { continue }
                // Vision 의 좌표는 왼쪽 **아래** 기준 0…1 이다
                let b = observation.boundingBox
                out.append(Reading(text: text, confidence: candidate.confidence,
                                   box: CGRect(x: b.minX * w, y: (1 - b.maxY) * h,
                                               width: b.width * w, height: b.height * h)))
                break
            }
        }
        return out
    }

    // MARK: 그림 다루기

    /// 고른 자리를 잘라 Vision 이 읽기 좋은 크기로 키운다.
    /// 돌려주는 것: 키운 그림, 원본 안에서 자른 네모(픽셀), 키운 배율.
    private static func enlarge(_ frame: CGImage, region: CGRect) -> (CGImage, CGRect, Double)? {
        let w = Double(frame.width), h = Double(frame.height)
        var rect = CGRect(x: region.minX * w, y: region.minY * h,
                          width: region.width * w, height: region.height * h)
            .insetBy(dx: -region.width * w * 0.08, dy: -region.height * h * 0.08)
        rect = rect.intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard rect.width >= 16, rect.height >= 12, let cropped = frame.cropping(to: rect) else { return nil }

        let scale = min(5, max(1, workWidth / rect.width))
        guard scale > 1.05 else { return (cropped, rect, 1) }

        let input = CIImage(cgImage: cropped)
        let scaled = input.applyingFilter("CILanczosScaleTransform",
                                          parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        guard let out = ciContext.createCGImage(scaled, from: scaled.extent) else { return (cropped, rect, 1) }
        return (out, rect, scale)
    }

    /// 사람이 보기 좋게 조금 다듬는다 (글자를 바꾸지는 않는다).
    private static func polish(_ image: CGImage) -> CGImage {
        let out = CIImage(cgImage: image)
            .applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.015, "inputSharpness": 0.4])
            .applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 2.0, kCIInputIntensityKey: 0.7])
        return ciContext.createCGImage(out, from: out.extent) ?? image
    }

    /// 또렷한 정도. 이웃 화소와의 차이가 클수록 크다.
    private static func sharpness(_ image: CGImage) -> Double {
        let w = min(200, image.width), h = max(1, image.height * w / max(1, image.width))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return 0 }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h)
        var total = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let dx = Double(p[i + 1]) - Double(p[i - 1])
                let dy = Double(p[i + w]) - Double(p[i - w])
                total += dx * dx + dy * dy
            }
        }
        return total / Double(max(1, (w - 2) * (h - 2)))
    }

    // MARK: 화면에 보여 줄 것

    /// 시각 t 의 번호판 자리. 표본 사이는 이어서 어림한다. 1.5초보다 멀면 nil.
    static func box(in track: [(time: Double, box: CGRect)], at t: Double, maxGap: Double = 1.5) -> CGRect? {
        guard !track.isEmpty else { return nil }
        guard let i = track.firstIndex(where: { $0.time >= t }) else {
            let last = track[track.count - 1]
            return t - last.time <= maxGap ? last.box : nil
        }
        if i == 0 { return track[0].time - t <= maxGap ? track[0].box : nil }
        let a = track[i - 1], b = track[i]
        guard b.time - a.time <= maxGap else { return nil }
        let k = (t - a.time) / max(0.0001, b.time - a.time)
        func mix(_ p: Double, _ q: Double) -> Double { p + (q - p) * k }
        return CGRect(x: mix(a.box.minX, b.box.minX), y: mix(a.box.minY, b.box.minY),
                      width: mix(a.box.width, b.box.width), height: mix(a.box.height, b.box.height))
    }

    /// 지금 프레임에서 번호판 둘레를 떠서 크게 보여 준다 ("실시간" 칸).
    /// `box` 는 화면 비율(왼쪽 위 기준), source 는 CIImage 라 재생 중에도 복사 없이 쓸 수 있다.
    static func liveView(_ source: CIImage, box: CGRect, targetWidth: Double = 480) -> NSImage? {
        let extent = source.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let w = extent.width, h = extent.height
        // 번호판보다 가로 3배, 세로 2배쯤 넓게 떠야 차를 알아볼 수 있다
        let left = (box.midX - box.width * 1.5) * w
        let top = (box.midY - box.height) * h
        // CIImage 는 왼쪽 아래가 (0, 0) 이라 y 를 뒤집는다
        var rect = CGRect(x: extent.minX + left,
                          y: extent.minY + h - top - box.height * 2 * h,
                          width: box.width * 3 * w, height: box.height * 2 * h)
        rect = rect.intersection(extent).integral
        guard rect.width >= 12, rect.height >= 8 else { return nil }

        let scale = min(6, max(1, targetWidth / rect.width))
        let image = source.cropped(to: rect)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let out = ciContext.createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: out, size: CGSize(width: out.width, height: out.height))
    }
}
