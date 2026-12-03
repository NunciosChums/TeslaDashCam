// 앞차 번호판 읽기.
//
// 웹 버전은 ONNX 글자 검출·인식 모델 두 개를 내려받아 WASM 으로 돌리고, 한글 자모 점수를
// 따로 매기고, 여러 프레임을 서브픽셀로 겹쳐 올리는 400여 줄짜리 공정이었다.
// macOS 에는 Vision 이 들어 있고 한국어(ko-KR) 를 지원한다. 모델을 내려받지 않고,
// 영상은 이 Mac 밖으로 나가지 않는다.
//
// 읽는 차례:
//   ① 고른 자리 앞뒤 0.6초를 한 번에 디코딩한다 (AVAssetReader — 프레임마다 되감지 않는다)
//   ② 고른 곳을 잘라 키워 Vision 에 주고, 번호판을 찾으면 그 자리만 다시 크게 잘라 한 번 더 읽는다
//      옛 2줄 번호판은 Vision 이 두 줄을 따로 읽으므로 위아래로 붙은 줄을 이어 본다.
//      사람은 번호판을 조금 넉넉히 감싸 고른다. 글자를 못 읽으면 고른 곳 가운데에 크게 있는
//      숫자가 섞인 글자 줄이나 번호판 비율의 네모로 자리를 찾고, 그것도 없으면 고른 곳 자체를 번호판으로 본다
//   ③ 프레임마다 나온 답을 글자 자리별로 투표한다. 갈리는 자리는 '?' 로 두고 사람이 고치게 한다

import AVFoundation
import AppKit
import CoreImage
import Vision

/// 읽어 낸 번호판.
struct PlateResult {
    var text: String
    /// 가장 또렷한 프레임에서 번호판 자리를 크게 키워 다듬은 그림
    var crop: NSImage?
    /// 읽지 못해 '?' 로 남긴 자리가 있는지
    var uncertain: Bool = false
}

enum PlateError: LocalizedError {
    case noFrames

    var errorDescription: String? {
        switch self {
        case .noFrames: return "그 자리의 영상을 읽지 못했습니다."
        }
    }
}

enum PlateReader {
    /// 고른 자리 앞뒤로 이만큼 훑는다
    private static let span = 0.6
    /// 이만큼 건너뛰며 본다 (36 fps 에서 3 → 초당 12장)
    private static let stride = 3
    /// 고른 곳을 잘라 이 너비까지 키워 Vision 에 준다
    private static let viewWidth = 1200.0
    /// 찾아낸 번호판만 다시 이 너비까지 키워 읽는다
    private static let plateWidth = 760.0

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 한국 번호판 모양: (지역 2자) + 숫자 2~3 + 한글 1 + 숫자 4.
    /// 지역을 어느 시·도인지 못 가린 것은 '??' 로 둔다 (`unstack` 참고).
    private static let plateShape = try! NSRegularExpression(
        pattern: #"^([가-힣]{2}|\?\?)?\d{2,3}[가-힣]\d{4}$"#)

    /// 택시 등의 긴 번호판은 시·도 이름을 왼쪽 끝에 「서/울」 처럼 위아래로 쌓아 쓴다.
    /// Vision 은 이것을 한 글자(「설」)로 뭉쳐 읽어 「설33바3372」 가 된다.
    private static let stackedShape = try! NSRegularExpression(pattern: #"^[가-힣]\d{2,3}[가-힣]\d{4}$"#)

    /// 맨 앞 한 글자를 세로로 쌓인 시·도 이름으로 보고 그 자리를 '??' 로 둔다.
    /// 뭉친 글자에서 시·도를 짐작해 채우지 않는다 — 사람이 보고 고친다. 모양이 다르면 nil.
    static func unstack(_ text: String) -> String? {
        let ns = text as NSString
        guard stackedShape.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
        else { return nil }
        return "??" + text.dropFirst()
    }

    /// 번호판에 실제로 쓰이는 한글. 비사업용·사업용·렌터카 용도 글자들이다.
    /// 여기에 없는 글자가 나오면 잘못 읽었을 가능성이 크므로 '?' 로 남긴다.
    static let plateHangul: Set<Character> = Set(
        "가나다라마거너더러머버서어저고노도로모보소오조구누두루무부수우주바사아자배하허호")

    /// 옛 번호판 앞머리의 시·도 이름. 2줄 판 윗줄에 「서울 74」 처럼 붙는다.
    static let regions: Set<String> = [
        "서울", "부산", "대구", "인천", "광주", "대전", "울산", "세종", "경기",
        "강원", "충북", "충남", "전북", "전남", "경북", "경남", "제주",
    ]

    /// 번호에 쓰이는 글자가 제자리에 있는가: 용도 한글(가·나·사…)과, 있다면 시·도 이름.
    /// 길이가 9자 이상이면 앞 두 자가 시·도 이름이다 (2자 + 숫자 2~3 + 한글 + 숫자 4).
    static func plausible(_ text: String) -> Bool {
        let chars = Array(text)
        guard chars.count >= 7, plateHangul.contains(chars[chars.count - 5]) else { return false }
        return chars.count < 9 || regions.contains(String(chars[0..<2]))
    }

    /// 건설기계 영업용 판은 윗줄 시·도 앞에 동그라미 친 「영」 을 붙인다 (「㉧경기 / 04노7823」).
    /// Vision 이 이것을 「영」 으로 읽으면 시·도 앞에서 떼어 낸다.
    static func dropBusinessMark(_ text: String) -> String {
        guard text.hasPrefix("영"), regions.contains(String(text.dropFirst().prefix(2))) else { return text }
        return String(text.dropFirst())
    }

    /// 2줄 판 아랫줄이 숫자 2~3 + 한글 + 숫자 4 로 혼자서도 번호 모양인 것 (건설기계 판 「04노7823」)
    private static let fullLower = try! NSRegularExpression(pattern: #"^\d{2,3}[가-힣]\d{4}$"#)

    static func looksLikePlate(_ text: String) -> Bool {
        let t = text as NSString
        return plateShape.firstMatch(in: text, range: NSRange(location: 0, length: t.length)) != nil
    }

    /// 2줄 번호판의 아랫줄 모양: (한글 1) + 숫자 4
    private static let lowerShape = try! NSRegularExpression(pattern: #"^[가-힣]?\d{4}$"#)

    static func lowerLine(_ text: String) -> Bool { matches(lowerShape, text) }

    private static func matches(_ shape: NSRegularExpression, _ text: String) -> Bool {
        shape.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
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

    /// `region`(화면 비율, 번호판을 조금 넉넉히 감싼 곳) 안의 번호판을 `at` 전후로 훑어 읽는다.
    /// 번호판이 가운데에 크게 있다고 보고 자리를 찾고, 못 찾으면 고른 곳 자체를 번호판으로 본다.
    static func read(_ comp: Composition, at: Double, region: CGRect,
                     onProgress: @Sendable @escaping (Double) -> Void) async throws -> PlateResult {
        let from = max(0, at - span)
        let to = min(comp.timeline.duration, at + span)
        guard to > from else { throw PlateError.noFrames }

        var sightings: [Sighting] = []
        /// 글자는 못 읽었지만 번호판 자리로 보이는 곳들 — 끝에 `choose` 로 하나를 고른다
        var guesses: [Guess] = []
        /// 안쪽 자리를 못 찾았을 때 쓸, 고른 곳 그대로의 그림
        var whole: [Guess] = []

        try await frames(comp, from: from, to: to) { time, frame, progress in
            onProgress(progress * 0.95)

            guard let (view, viewRect, viewScale) = enlarge(frame, region: region, to: viewWidth) else { return }

            // 고른 곳 그림 안의 자리(픽셀)를 원본 화면 비율로 되돌린다
            func onScreen(_ r: CGRect) -> CGRect {
                let w = Double(frame.extent.width), h = Double(frame.extent.height)
                return CGRect(x: (viewRect.minX + r.minX / viewScale) / w,
                              y: (viewRect.minY + r.minY / viewScale) / h,
                              width: r.width / viewScale / w, height: r.height / viewScale / h)
            }

            let seen = recognise(view)
            for found in seen.plates {
                let box = onScreen(found.box)

                // 번호판만 크게 잘라 한 번 더 읽는다 — 글자가 훨씬 커져 한글이 잘 잡힌다.
                // 이 그림이 패널의 '확대 보정' 칸에도 들어간다.
                var best = found
                var crop = view
                if let (tight, _, _) = enlarge(frame, region: box.insetBy(dx: -box.width * 0.10,
                                                                          dy: -box.height * 0.40),
                                               to: plateWidth) {
                    crop = tight
                    if let closer = recognise(tight).plates.max(by: { $0.confidence < $1.confidence }) {
                        best = keepRegion(of: found, in: closer)
                    }
                }
                sightings.append(Sighting(time: time, text: best.text, confidence: best.confidence,
                                          box: box, sharpness: sharpness(crop), crop: crop))
            }
            guard seen.plates.isEmpty else { return }

            whole.append(Guess(clue: .chosen, box: region, score: 1, sharpness: sharpness(view), crop: view))
            guard let spot = locate(view, text: seen.loose) else { return }

            // 번호 모양으로는 못 읽었어도 번호판처럼 생긴 자리를 찾았다.
            // 그 자리만 크게 잘라 한 번 더 읽어 보고, 그래도 안 되면 그림만이라도 남긴다.
            let box = onScreen(spot.box)
            guard let (tight, _, _) = enlarge(frame, region: box.insetBy(dx: -box.width * 0.18,
                                                                         dy: -box.height * 0.45),
                                              to: plateWidth) else { return }
            let crisp = sharpness(tight)
            if let read = recognise(tight).plates.max(by: { $0.confidence < $1.confidence }) {
                sightings.append(Sighting(time: time, text: read.text, confidence: read.confidence,
                                          box: box, sharpness: crisp, crop: tight))
                return
            }
            guesses.append(Guess(clue: spot.clue, box: box, score: spot.score, sharpness: crisp, crop: tight))
        }

        guard !sightings.isEmpty else {
            // 글자는 못 읽었어도 번호판 자리를 키운 그림은 보여 준다 — 눈으로 보고 직접 치면 된다.
            // 안쪽 자리를 못 찾았으면 고른 곳을 그대로 보여 준다.
            guard let crop = (choose(guesses) ?? choose(whole))?.crop else { throw PlateError.noFrames }
            onProgress(1)
            return PlateResult(text: "", crop: image(polish(crop)))
        }

        let decided = decide(sightings.map { (text: $0.text, confidence: $0.confidence) })
        // 뽑힌 번호와 같은 자리를 읽은 프레임들만 추적에 쓴다
        let matching = sightings.filter { agree($0.text, decided.text) }
        let used = matching.isEmpty ? sightings : matching
        let sharpest = used.max { $0.sharpness < $1.sharpness }!

        onProgress(1)
        return PlateResult(text: decided.text,
                           crop: image(polish(sharpest.crop)),
                           uncertain: decided.uncertain)
    }

    /// 크게 잘라 다시 읽으면 글자는 또렷해지지만, 작은 윗줄(시·도)을 놓치기도 한다.
    /// 처음 읽은 것에 시·도 자리가 있고 다시 읽은 것에 없으면 처음 것의 시·도 자리를 붙인다.
    private static func keepRegion(of first: Reading, in closer: Reading) -> Reading {
        guard first.text.count >= 9, closer.text.count <= 8, closer.text.count >= first.text.count - 3
        else { return closer }
        var out = closer
        out.text = String(first.text.prefix(2)) + closer.text
        return out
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

    /// Vision 이 읽은 글자 줄 하나.
    private struct Line {
        /// 넘겨준 그림 안의 자리 (왼쪽 위 기준, 픽셀)
        var rect: CGRect
        /// 후보들 — 번호판에 올 수 없는 글자는 뗀 것
        var candidates: [(text: String, confidence: Float)]
        var used = false
    }

    /// 후보 가운데 번호판 모양인 것을 고른다.
    /// 번호판에 쓰이는 한글·시·도 이름이면 그대로 채택하고, 아니면 더 나은 후보를 찾아본다.
    private static func pick(_ candidates: [(text: String, confidence: Float)]) -> (text: String, confidence: Float)? {
        var picked: (text: String, confidence: Float)?
        let candidates = candidates.map { (text: unstack($0.text) ?? $0.text, confidence: $0.confidence) }
        for c in candidates where looksLikePlate(c.text) {
            if plausible(c.text) { return c }
            if picked == nil { picked = (c.text, c.confidence * 0.6) }
        }
        return picked
    }

    /// `top` 바로 아래에 `bottom` 이 붙어 있는가 — 옛 2줄 번호판(「서울 74 / 사 2104」)의 두 줄.
    /// 윗줄은 아랫줄보다 글자가 작고, 가로로는 아랫줄 안쪽에 겹쳐 있다.
    private static func stacked(_ top: CGRect, over bottom: CGRect) -> Bool {
        let overlap = min(top.maxX, bottom.maxX) - max(top.minX, bottom.minX)
        let gap = bottom.minY - top.maxY
        return overlap > min(top.width, bottom.width) * 0.5
            && top.midY < bottom.minY
            && gap < bottom.height * 0.8
            && top.height < bottom.height * 1.2
            && top.width < bottom.width * 1.5
    }

    /// plates: 번호판 모양으로 읽힌 것. loose: 모양은 안 맞지만 숫자가 섞인 글자 줄의 자리(픽셀).
    private static func recognise(_ image: CGImage) -> (plates: [Reading], loose: [CGRect]) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.usesLanguageCorrection = false            // 번호판은 낱말이 아니다
        request.minimumTextHeight = 0.02

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])

        let w = Double(image.width), h = Double(image.height)
        var lines: [Line] = (request.results ?? []).map { observation in
            // Vision 의 좌표는 왼쪽 **아래** 기준 0…1 이다
            let b = observation.boundingBox
            return Line(rect: CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h),
                        candidates: observation.topCandidates(6).map { (normalize($0.string), $0.confidence) })
        }

        var out: [Reading] = []

        // ① 2줄 번호판: Vision 은 두 줄을 따로 읽는다. 위아래로 붙은 두 줄을 이어 번호 모양이 되면 하나로 본다.
        //    「서울74」+「사2104」 처럼 한글이 아랫줄에 있는 판도, 「㉧경기」+「04노7823」 같은 건설기계 판도
        //    이어 붙이면 같은 모양이다. 건설기계 판은 아랫줄만으로도 번호 모양이라, 한 줄 판보다 먼저 본다.
        //    이어 붙인 것은 시·도 이름이 맞을 때만 받는다 — 번호판 위에 붙은 다른 글자를 시·도로 삼지 않는다.
        //    윗줄이 시·도로 읽히지 않고(「서」 한 자만) 아랫줄이 혼자 번호 모양이면 시·도 자리를 '??' 로 둔다.
        for t in lines.indices where !lines[t].used {
            for b in lines.indices where b != t && !lines[b].used && !lines[t].used {
                guard stacked(lines[t].rect, over: lines[b].rect) else { continue }
                var joined: [(text: String, confidence: Float)] = []
                for top in lines[t].candidates where !top.text.isEmpty {
                    for bottom in lines[b].candidates where !bottom.text.isEmpty {
                        joined.append((dropBusinessMark(top.text) + bottom.text,
                                       (top.confidence + bottom.confidence) / 2))
                    }
                }
                var picked = pick(joined.sorted { $0.confidence > $1.confidence })
                let alone = lines[b].candidates.first { matches(fullLower, $0.text) }
                if let bottom = alone, !(picked.map { plausible($0.text) } ?? false) {
                    // 아랫줄 혼자 번호가 되는 판은 윗줄이 시·도로 읽힐 때만 잇는다.
                    // 윗줄이 숫자 없는 1~3자(「서」, 「영서」)면 시·도를 못 읽은 것으로 보고 '??' 로 둔다.
                    let top = lines[t].candidates.first.map { dropBusinessMark($0.text) } ?? ""
                    picked = (1...3).contains(top.count) && top.allSatisfy { !$0.isNumber }
                        ? ("??" + bottom.text, bottom.confidence * 0.6) : nil
                }
                guard let picked else { continue }
                out.append(Reading(text: picked.text, confidence: picked.confidence,
                                   box: lines[t].rect.union(lines[b].rect)))
                lines[t].used = true
                lines[b].used = true
            }
        }

        // ② 한 줄 번호판
        for i in lines.indices where !lines[i].used {
            guard let picked = pick(lines[i].candidates) else { continue }
            out.append(Reading(text: picked.text, confidence: picked.confidence, box: lines[i].rect))
            lines[i].used = true
        }

        // ③ 번호로는 못 읽은, 숫자가 섞인 줄. 위아래로 붙은 두 줄은 한 자리로 묶는다 — 2줄 번호판을
        //    아랫줄만 잘라 내면 윗줄(지역·차종 번호)이 잘려 나간다.
        //    윗줄을 아예 못 찾았어도 아랫줄이 「사2104」 처럼 (한글) + 숫자 4개뿐이면 2줄 판의 아랫줄로 보고
        //    위로 넓혀 윗줄까지 담는다.
        var rest = lines.filter {
            !$0.used && ($0.candidates.first?.text.filter(\.isNumber).count ?? 0) >= 2
        }
        var loose: [CGRect] = []
        while let first = rest.first {
            rest.removeFirst()
            var rect = first.rect
            if let j = rest.firstIndex(where: { stacked($0.rect, over: rect) || stacked(rect, over: $0.rect) }) {
                rect = rect.union(rest.remove(at: j).rect)
            } else if first.candidates.contains(where: { lowerLine($0.text) }) {
                rect = CGRect(x: rect.minX, y: max(0, rect.minY - rect.height * 0.8),
                              width: rect.width, height: rect.maxY - max(0, rect.minY - rect.height * 0.8))
            }
            loose.append(rect)
        }
        return (out, loose)
    }

    // MARK: 글자 없이 번호판 자리 찾기

    /// 번호판 자리를 무엇으로 알았나. 아래에 있을수록 믿을 만하다.
    enum Clue: Int, Comparable {
        /// 번호판 비율의 네모
        case rectangle
        /// 번호 모양은 아니지만 숫자가 읽힌 글자 줄
        case text
        /// 자리를 못 찾아 사람이 고른 곳을 그대로 쓴다
        case chosen

        static func < (a: Clue, b: Clue) -> Bool { a.rawValue < b.rawValue }
    }

    private struct Guess {
        var clue: Clue
        /// 화면 비율, 왼쪽 위 기준
        var box: CGRect
        /// 이 프레임 안에서 번호판다운 정도 (자리 × 확신)
        var score: Double
        var sharpness: Double
        var crop: CGImage
    }

    /// 프레임마다 찾은 자리 가운데 하나를 고른다.
    /// 가장 또렷한 한 장을 고르면 대비가 센 후미등·반사판이 이기기 쉽다. 진짜 번호판은 여러 프레임에서
    /// 거의 같은 자리에 잡히므로, 가장 믿을 만한 단서 가운데 이웃 프레임의 지지를 가장 많이 받는 자리를 고르고
    /// 그 자리를 찍은 프레임 중 가장 또렷한 그림을 쓴다.
    private static func choose(_ guesses: [Guess]) -> Guess? {
        guard let clue = guesses.map(\.clue).max() else { return nil }
        let pool = guesses.filter { $0.clue == clue }
        func near(_ a: Guess, _ b: Guess) -> Bool {
            let reach = max(a.box.width, b.box.width) * 0.6
            return hypot(a.box.midX - b.box.midX, a.box.midY - b.box.midY) < reach
        }
        let support = pool.map { g in pool.filter { near(g, $0) }.reduce(0) { $0 + $1.score } }
        guard let top = support.indices.max(by: { support[$0] < support[$1] }) else { return nil }
        let cluster = pool.filter { near(pool[top], $0) }
        // 네모 찾기는 차체 판이나 반사판도 가끔 잡는다. 한 프레임에만 잡힌 네모는 믿지 않는다
        if clue == .rectangle && cluster.count < 2 { return nil }
        return cluster.max { $0.sharpness < $1.sharpness }
    }

    /// 고른 곳(번호판을 조금 넉넉히 감싼 곳) 안에서 번호판으로 보이는 자리(픽셀, 왼쪽 위 기준)를 찾는다.
    /// 숫자가 섞인 글자 줄을 먼저, 없으면 번호판 비율의 네모를 본다. 둘 다 없으면 nil.
    static func locate(_ image: CGImage, text: [CGRect]) -> (box: CGRect, clue: Clue, score: Double)? {
        let w = Double(image.width), h = Double(image.height)
        guard w >= 32, h >= 16 else { return nil }

        // 번호판은 고른 곳 한가운데에 있고, 고른 곳에 비해 작을 수 없다(가로 30% 넘게).
        // 그래서 고른 곳 가장자리에 걸린 후미등이나 차체의 다른 네모는 끼어들지 못한다.
        func place(_ r: CGRect) -> Double {
            if r.width < w * 0.3 { return 0 }
            let dx = (r.midX / w - 0.5) / 0.3
            let dy = (r.midY / h - 0.5) / 0.3
            return exp(-(dx * dx + dy * dy) / 2)
        }

        let lines = text.filter { $0.width > $0.height && place($0) > 0 }
        if let best = lines.max(by: { place($0) * $0.width < place($1) * $1.width }) {
            return (best, .text, place(best))
        }
        let score = { (c: (box: CGRect, confidence: Float)) in place(c.box) * Double(c.confidence) }
        if let best = rectangles(image).filter({ place($0.box) > 0 }).max(by: { score($0) < score($1) }) {
            return (best.box, .rectangle, score(best))
        }
        return nil
    }

    /// 번호판 비율(긴 판 4.7:1 ~ 옛 판 2:1)의 네모를 찾는다.
    private static func rectangles(_ image: CGImage) -> [(box: CGRect, confidence: Float)] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.16      // 짧은 변 / 긴 변
        request.maximumAspectRatio = 0.6
        request.minimumSize = 0.05
        request.minimumConfidence = 0.5
        request.quadratureTolerance = 20
        request.maximumObservations = 12
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        let w = Double(image.width), h = Double(image.height)
        return (request.results ?? []).compactMap { o in
            let b = o.boundingBox
            let r = CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
            // 가로로 누운 것만. 고른 곳을 거의 다 채우는 네모는 차체나 유리일 수 있어 뺀다
            guard r.width > r.height * 1.6, r.width > w * 0.06, r.width < w * 0.9 else { return nil }
            // 테두리는 빼고 안쪽만 잰다. 흰·노란 판은 바탕이 밝고, 흐려도 글자 자국이 남는다.
            // 초록 옛 판·주황 건설기계 판은 어둡지만 흰 글자와의 대비가 크다. 밤에 찍힌 판은 어둡고
            // 흐려도 글자 획 자리에서 밝기가 자주 바뀐다. 뒷유리처럼 고르게 칠해진 네모는 걸러 낸다.
            // 색으로는 거르지 않는다 — 주황 판이 후미등과 같은 색이다. 후미등·차체 판이 섞여 들어와도
            // 자리(`place`)와 여러 프레임의 지지(`choose`)로 밀어낸다.
            let inner = r.insetBy(dx: r.width * 0.12, dy: r.height * 0.2)
            guard let (mean, spread, strokes) = tone(image, in: inner) else { return nil }
            let bright = mean > 0.55 && spread > 0.015
            let contrasty = mean > 0.3 && spread > 0.12 && r.width < w * 0.6
            let dim = mean > 0.2 && spread > 0.03 && strokes > 0.03
            guard bright || contrasty || dim else { return nil }
            return (r, o.confidence * Float(bright ? mean : contrasty ? max(mean, 0.6) : 0.4))
        }
    }

    /// `rect`(픽셀, 왼쪽 위 기준) 안의 평균 밝기와 표준편차 (0…1), 그리고 글자 획 자국(`strokes`).
    private static func tone(_ image: CGImage, in rect: CGRect) -> (mean: Double, spread: Double, strokes: Double)? {
        guard let part = image.cropping(to: rect.integral) else { return nil }
        let w = 64, h = max(4, 64 * part.height / max(1, part.width))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let p = data.bindMemory(to: UInt8.self, capacity: w * h)
        var sum = 0.0, square = 0.0
        var luma = [Double](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let v = Double(p[i]) / 255
            luma[i] = v
            sum += v
            square += v * v
        }
        let n = Double(w * h)
        let mean = sum / n
        // 가로로 이웃한 화소의 밝기 차이. 글자 획이 지나가는 판 안쪽은 크고, 매끈한 차체는 작다.
        // 밝기에 따라 달라지지 않게 평균 밝기로 나눈다.
        var edges = 0.0
        for y in 0..<h { for x in 1..<w { edges += abs(luma[y * w + x] - luma[y * w + x - 1]) } }
        let strokes = edges / Double(h * (w - 1)) / max(0.05, mean)
        return (mean, (max(0, square / n - mean * mean)).squareRoot(), strokes)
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
        // 앞머리 시·도 이름은 두 글자를 한 덩어리로 투표한다. 시·도 이름이 아닌 것(「서올」, 못 읽은 '??')은
        // 짐작해 고치지 않고 표만 적게 준다. 이름이 뚜렷하게 이기지 못하면 '??' 로 두고 사람이 고친다.
        let regionLength = length >= 9 ? 2 : 0
        if regionLength > 0 {
            var votes: [String: Double] = [:]
            for r in same {
                let pair = String(r.text.prefix(2))
                let weight = Double(r.confidence) + 0.3
                votes[pair, default: 0] += regions.contains(pair) ? weight : weight * 0.35
            }
            let ranked = votes.sorted { a, b in a.value == b.value ? a.key < b.key : a.value > b.value }
            let runnerUp = ranked.count > 1 ? ranked[1].value : 0
            if let top = ranked.first, top.value > runnerUp * 1.3, regions.contains(top.key) {
                text = top.key
            } else {
                text = "??"
                uncertain = true
            }
        }
        for i in regionLength..<length {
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
        // 멀리 있는 차의 번호판은 몇십 화소밖에 안 된다. 너무 작으면 버리지 말고 가운데를 두고 넓힌다
        rect = rect.insetBy(dx: -max(0, 24 - rect.width) / 2, dy: -max(0, 16 - rect.height) / 2)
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

}
