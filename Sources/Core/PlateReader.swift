// 앞차 번호판 읽기.
//
// 웹 버전은 ONNX 글자 검출·인식 모델 두 개를 내려받아 WASM 으로 돌리고, 한글 자모 점수를
// 따로 매기고, 여러 프레임을 서브픽셀로 겹쳐 올리는 400여 줄짜리 공정이었다.
// macOS 에는 Vision 이 들어 있고 한국어(ko-KR) 를 지원한다. 모델을 내려받지 않고,
// 영상은 이 Mac 밖으로 나가지 않는다.
//
// 읽는 차례:
//   ① 고른 자리 앞뒤 0.6초를 한 번에 디코딩한다 (AVAssetReader — 프레임마다 되감지 않는다)
//   ② 차를 잘라 키워 Vision 에 주고, 번호판을 찾으면 그 자리만 다시 크게 잘라 한 번 더 읽는다
//   ③ 프레임마다 나온 답을 글자 자리별로 투표한다. 갈리는 자리는 '?' 로 두고 사람이 고치게 한다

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
    /// 읽지 못해 '?' 로 남긴 자리가 있는지
    var uncertain: Bool = false
}

enum PlateError: LocalizedError {
    case noFrames
    case notFound

    var errorDescription: String? {
        switch self {
        case .noFrames: return "그 자리의 영상을 읽지 못했습니다."
        case .notFound: return "번호를 읽지 못했습니다. 확대 화면을 보고 직접 입력하세요."
        }
    }
}

enum PlateReader {
    /// 고른 자리 앞뒤로 이만큼 훑는다
    private static let span = 0.6
    /// 이만큼 건너뛰며 본다 (36 fps 에서 3 → 초당 12장)
    private static let stride = 3
    /// 차를 잘라 이 너비까지 키워 Vision 에 준다
    private static let carWidth = 1200.0
    /// 찾아낸 번호판만 다시 이 너비까지 키워 읽는다
    private static let plateWidth = 760.0

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 한국 번호판 모양: (지역 2자) + 숫자 2~3 + 한글 1 + 숫자 4
    private static let plateShape = try! NSRegularExpression(
        pattern: #"^([가-힣]{2})?\d{2,3}[가-힣]\d{4}$"#)

    /// 번호판에 실제로 쓰이는 한글. 비사업용·사업용·렌터카 용도 글자들이다.
    /// 여기에 없는 글자가 나오면 잘못 읽었을 가능성이 크므로 '?' 로 남긴다.
    static let plateHangul: Set<Character> = Set(
        "가나다라마거너더러머버서어저고노도로모보소오조구누두루무부수우주바사아자배하허호")

    static func looksLikePlate(_ text: String) -> Bool {
        let t = text as NSString
        return plateShape.firstMatch(in: text, range: NSRange(location: 0, length: t.length)) != nil
    }

    /// 읽은 글자에서 번호판에 올 수 없는 것을 떼어 낸다.
    static func normalize(_ text: String) -> String {
        String(text.unicodeScalars.filter {
            ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0xAC00 && $0.value <= 0xD7A3)
        }.map(Character.init))
    }

    // MARK: - 읽기

    private struct Sighting {
        var time: Double
        var text: String
        var confidence: Float
        /// 화면 비율, 왼쪽 위 기준
        var box: CGRect
        var sharpness: Double
        var crop: CGImage
    }

    /// `region`(화면 비율) 안의 차를 `at` 전후로 훑어 번호를 읽는다.
    static func read(_ comp: Composition, at: Double, region: CGRect, camera: Camera,
                     onProgress: @Sendable @escaping (Double) -> Void) async throws -> PlateResult {
        let from = max(0, at - span)
        let to = min(comp.timeline.duration, at + span)
        guard to > from else { throw PlateError.noFrames }

        var sightings: [Sighting] = []
        var fallbackCrop: CGImage?

        try await frames(comp, from: from, to: to) { time, frame, progress in
            onProgress(progress * 0.95)
            guard let (car, carRect, carScale) = enlarge(frame, region: region, to: carWidth) else { return }
            if fallbackCrop == nil { fallbackCrop = car }

            for found in recognise(car) {
                // 찾아낸 번호판 자리를 원본 화소로 되돌린다
                let plateRect = CGRect(x: carRect.minX + found.box.minX / carScale,
                                       y: carRect.minY + found.box.minY / carScale,
                                       width: found.box.width / carScale,
                                       height: found.box.height / carScale)
                let w = Double(frame.extent.width), h = Double(frame.extent.height)
                let box = CGRect(x: plateRect.minX / w, y: plateRect.minY / h,
                                 width: plateRect.width / w, height: plateRect.height / h)

                // 번호판만 크게 잘라 한 번 더 읽는다 — 글자가 훨씬 커져 한글이 잘 잡힌다.
                // 이 그림이 패널의 '확대 보정' 칸에도 들어간다.
                var best = found
                var crop = car
                if let (tight, _, _) = enlarge(frame, region: box.insetBy(dx: -box.width * 0.10,
                                                                          dy: -box.height * 0.40),
                                               to: plateWidth) {
                    crop = tight
                    if let closer = recognise(tight).max(by: { $0.confidence < $1.confidence }) {
                        best = closer
                    }
                }
                sightings.append(Sighting(time: time, text: best.text, confidence: best.confidence,
                                          box: box, sharpness: sharpness(crop), crop: crop))
            }
        }

        guard !sightings.isEmpty else {
            // 글자는 못 읽었어도 확대 그림은 보여 준다 — 눈으로 보고 직접 치면 된다
            guard let crop = fallbackCrop else { throw PlateError.notFound }
            onProgress(1)
            return PlateResult(text: "", crop: image(polish(crop)),
                               track: [(time: at, box: region)], camera: camera)
        }

        let decided = decide(sightings.map { (text: $0.text, confidence: $0.confidence) })
        // 뽑힌 번호와 같은 자리를 읽은 프레임들만 추적에 쓴다
        let matching = sightings.filter { agree($0.text, decided.text) }
        let used = matching.isEmpty ? sightings : matching
        let sharpest = used.max { $0.sharpness < $1.sharpness }!

        onProgress(1)
        return PlateResult(text: decided.text,
                           crop: image(polish(sharpest.crop)),
                           track: used.map { (time: $0.time, box: $0.box) }.sorted { $0.time < $1.time },
                           camera: camera,
                           uncertain: decided.uncertain)
    }

    /// '?' 자리를 뺀 나머지가 같은가.
    private static func agree(_ text: String, _ decided: String) -> Bool {
        guard text.count == decided.count else { return false }
        return zip(text, decided).allSatisfy { $1 == "?" || $0 == $1 }
    }

    // MARK: 프레임 모으기

    /// [from, to] 를 한 번에 디코딩하며 `stride` 장마다 넘겨 준다.
    /// 프레임마다 되감는 AVAssetImageGenerator 보다 20배 넘게 빠르다.
    private static func frames(_ comp: Composition, from: Double, to: Double,
                               body: (Double, CIImage, Double) throws -> Void) async throws {
        guard let track = try await comp.asset.loadTracks(withMediaType: .video).first else {
            throw PlateError.noFrames
        }
        let start = CMTime(seconds: from, preferredTimescale: 600)
        let reader = try AVAssetReader(asset: comp.asset)
        reader.timeRange = CMTimeRange(start: start, end: CMTime(seconds: to, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        guard reader.canAdd(output) else { throw PlateError.noFrames }
        reader.add(output)
        guard reader.startReading() else { throw PlateError.noFrames }
        defer { reader.cancelReading() }

        let span = max(0.001, to - from)
        var index = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            defer { index += 1 }
            guard index % stride == 0, let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            try body(time, CIImage(cvPixelBuffer: buffer), min(1, (time - from) / span))
        }
    }

    // MARK: Vision

    private struct Reading {
        var text: String
        var confidence: Float
        /// 넘겨준 그림 안의 자리 (왼쪽 위 기준, 픽셀)
        var box: CGRect
    }

    private static func recognise(_ image: CGImage) -> [Reading] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.usesLanguageCorrection = false            // 번호판은 낱말이 아니다
        request.minimumTextHeight = 0.02

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])

        var out: [Reading] = []
        let w = Double(image.width), h = Double(image.height)
        for observation in request.results ?? [] {
            var picked: (text: String, confidence: Float)?
            for candidate in observation.topCandidates(6) {
                let text = normalize(candidate.string)
                guard looksLikePlate(text) else { continue }
                // 번호판에 쓰이는 한글이면 그대로 채택하고, 아니면 더 나은 후보를 찾아본다
                if text.contains(where: plateHangul.contains) {
                    picked = (text, candidate.confidence)
                    break
                }
                if picked == nil { picked = (text, candidate.confidence * 0.6) }
            }
            guard let picked else { continue }
            // Vision 의 좌표는 왼쪽 **아래** 기준 0…1 이다
            let b = observation.boundingBox
            out.append(Reading(text: picked.text, confidence: picked.confidence,
                               box: CGRect(x: b.minX * w, y: (1 - b.maxY) * h,
                                           width: b.width * w, height: b.height * h)))
        }
        return out
    }

    // MARK: 여러 프레임의 답 모으기

    /// 글자 자리마다 따로 투표한다. 한 프레임이 한글을 틀려도 나머지가 바로잡는다.
    /// 뚜렷하게 앞서는 글자가 없으면 그 자리는 '?' 로 둔다.
    static func decide(_ readings: [(text: String, confidence: Float)]) -> (text: String, uncertain: Bool) {
        guard !readings.isEmpty else { return ("", true) }

        // 가장 많이 나온 길이를 기준으로 삼는다 (7자리와 8자리가 섞이면 안 된다)
        var lengths: [Int: Double] = [:]
        for r in readings { lengths[r.text.count, default: 0] += Double(r.confidence) + 0.5 }
        let length = lengths.max { a, b in a.value == b.value ? a.key < b.key : a.value < b.value }!.key
        let same = readings.filter { $0.text.count == length }

        var text = ""
        var uncertain = false
        for i in 0..<length {
            var votes: [Character: Double] = [:]
            for r in same {
                let ch = Array(r.text)[i]
                var weight = Double(r.confidence) + 0.3
                // 한글 자리는 번호판에 쓰이는 글자에 무게를 더 준다
                if !ch.isNumber && !plateHangul.contains(ch) { weight *= 0.35 }
                votes[ch, default: 0] += weight
            }
            let ranked = votes.sorted { a, b in a.value == b.value ? a.key < b.key : a.value > b.value }
            guard let top = ranked.first else { continue }
            let runnerUp = ranked.count > 1 ? ranked[1].value : 0
            // 1위가 2위를 1.3배 넘게 앞서야 믿는다. 번호판에 없는 한글이면 그대로 믿지 않는다
            let clear = top.value > runnerUp * 1.3
            let plausible = top.key.isNumber || plateHangul.contains(top.key)
            if clear && plausible {
                text.append(top.key)
            } else {
                text.append("?")
                uncertain = true
            }
        }
        return (text, uncertain)
    }

    // MARK: 그림 다루기

    /// 고른 자리를 잘라 Vision 이 읽기 좋은 크기로 키운다.
    /// 돌려주는 것: 키운 그림, 원본 안에서 자른 네모(픽셀), 키운 배율.
    private static func enlarge(_ frame: CIImage, region: CGRect, to width: Double) -> (CGImage, CGRect, Double)? {
        let extent = frame.extent
        let w = extent.width, h = extent.height
        guard w > 0, h > 0 else { return nil }

        var rect = CGRect(x: region.minX * w, y: region.minY * h,
                          width: region.width * w, height: region.height * h)
            .insetBy(dx: -region.width * w * 0.06, dy: -region.height * h * 0.06)
        rect = rect.intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard rect.width >= 16, rect.height >= 12 else { return nil }

        // CIImage 는 왼쪽 아래가 (0, 0) 이다
        let ciRect = CGRect(x: extent.minX + rect.minX, y: extent.minY + h - rect.maxY,
                            width: rect.width, height: rect.height)
        let scale = min(6, max(1, width / rect.width))
        let image = frame.cropped(to: ciRect).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let out = ciContext.createCGImage(image, from: image.extent) else { return nil }
        return (out, rect, scale)
    }

    /// 사람이 보기 좋게 조금 다듬는다 (글자를 바꾸지는 않는다).
    private static func polish(_ image: CGImage) -> CGImage {
        let out = CIImage(cgImage: image)
            .applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.015, "inputSharpness": 0.4])
            .applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: 2.0, kCIInputIntensityKey: 0.7])
        return ciContext.createCGImage(out, from: out.extent) ?? image
    }

    private static func image(_ cg: CGImage) -> NSImage {
        NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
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
        for y in 1..<max(2, h - 1) {
            for x in 1..<max(2, w - 1) {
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
    static func liveView(_ source: CIImage, box: CGRect, targetWidth: Double = 480) -> NSImage? {
        let extent = source.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let w = extent.width, h = extent.height
        // 번호판보다 가로 3배, 세로 2배쯤 넓게 떠야 차를 알아볼 수 있다
        let left = (box.midX - box.width * 1.5) * w
        let top = (box.midY - box.height) * h
        var rect = CGRect(x: extent.minX + left,
                          y: extent.minY + h - top - box.height * 2 * h,
                          width: box.width * 3 * w, height: box.height * 2 * h)
        rect = rect.intersection(extent).integral
        guard rect.width >= 12, rect.height >= 8 else { return nil }

        let scale = min(6, max(1, targetWidth / rect.width))
        let image = source.cropped(to: rect).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let out = ciContext.createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: out, size: CGSize(width: out.width, height: out.height))
    }
}
