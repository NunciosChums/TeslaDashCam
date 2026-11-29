// 시간 계산. 플레이어와 내보내기가 같이 쓴다.

import Foundation

// MARK: - 이어 붙인 시간 ↔ 실제 시각

/// 한 카메라의 1분 파일들을 이어 붙인 시간(합성 초)과 실제 시각을 옮겨 준다.
/// 파일마다 자기 시작 시각을 기준점으로 삼기 때문에, 짧거나 빠진 파일이 뒤쪽 파일의 시계를 밀지 않는다.
struct Timeline: Sendable {
    var starts: [Date] = []
    var offsets: [Double] = []
    var duration: Double = 0
    /// 열지 못해 건너뛴 파일 이름
    var skipped: [String] = []

    func wallTime(_ t: Double) -> Date {
        guard let first = starts.first else { return Date(timeIntervalSince1970: 0) }
        let t = min(max(t, 0), duration)
        var i = 0
        for k in offsets.indices where offsets[k] <= t { i = k }
        guard i < starts.count else { return first }
        return starts[i].addingTimeInterval(t - offsets[i])
    }

    /// `wallTime` 의 역. 파일 사이 빈틈에 떨어지면 다음 파일 시작으로, 클립 밖이면 끝으로 당긴다.
    func time(at date: Date) -> Double {
        guard let first = starts.first else { return 0 }
        if date <= first { return 0 }
        for i in starts.indices.reversed() {
            if starts[i] > date { continue }
            let end = i + 1 < offsets.count ? offsets[i + 1] : duration
            let t = offsets[i] + date.timeIntervalSince(starts[i])
            return t <= end ? t : end
        }
        return 0
    }

    /// 앞 파일이 끝나고 다음 파일이 `minGap` 초 넘게 지나서야 시작하는 자리(합성 초).
    /// 이어 붙인 시간에서는 그 빈 시간을 건너뛰므로 시간 막대에 끊긴 자리로 보여 준다.
    func breaks(minGap: Double = 2) -> [Double] {
        guard starts.count > 1 else { return [] }
        var out: [Double] = []
        for i in 1..<starts.count where i < offsets.count {
            let ended = starts[i - 1].addingTimeInterval(offsets[i] - offsets[i - 1])
            if starts[i].timeIntervalSince(ended) > minGap { out.append(offsets[i]) }
        }
        return out
    }

    /// 클립 시작(origin)부터 흐른 실제 시각 초. 텔레메트리 열쇠이며 모든 카메라에서 같다.
    func clipSeconds(_ t: Double, origin: Date) -> Double {
        wallTime(t).timeIntervalSince(origin)
    }
}

// MARK: - 텔레메트리

/// 클립 시작부터의 초를 열쇠로 둔 SEI 프레임들.
struct Telemetry: Sendable {
    var times: [Double] = []
    var frames: [SeiFrame] = []

    var isEmpty: Bool { frames.isEmpty }

    /// t 이전(또는 같은 시각)의 가장 최근 프레임. 1초보다 묵은 것은 nil.
    func frame(at t: Double) -> SeiFrame? {
        var lo = 0, hi = times.count
        while lo < hi {
            let m = (lo + hi) / 2
            if times[m] <= t { lo = m + 1 } else { hi = m }
        }
        guard lo > 0, t - times[lo - 1] <= 1 else { return nil }
        return frames[lo - 1]
    }

    /// a 와 b 사이(순서 무관)의 좌표. 못 믿을 값과 연속으로 같은 값은 뺀다.
    func route(_ a: Double, _ b: Double) -> [Coordinate] {
        let lo = min(a, b), hi = max(a, b)
        var out: [Coordinate] = []
        for i in times.indices {
            let f = frames[i]
            guard times[i] >= lo, times[i] <= hi, f.hasLocation else { continue }
            if let l = out.last, l.latitude == f.latitude, l.longitude == f.longitude { continue }
            out.append(Coordinate(latitude: f.latitude, longitude: f.longitude))
        }
        return out
    }

    /// a~b 사이에서 `step` 초마다 한 점씩 찍은 좌표(시간 순). 지도 조각을 미리 받을 자리를 고를 때 쓴다.
    func positions(_ a: Double, _ b: Double, every step: Double = 1) -> [Coordinate] {
        let lo = min(a, b), hi = max(a, b)
        var i = 0, j = times.count
        while i < j {                                        // lo 이상인 첫 프레임
            let m = (i + j) / 2
            if times[m] < lo { i = m + 1 } else { j = m }
        }
        var out: [Coordinate] = []
        var next = lo
        while i < times.count, times[i] <= hi {
            let f = frames[i]
            if times[i] >= next, f.hasLocation {
                out.append(Coordinate(latitude: f.latitude, longitude: f.longitude))
                next = times[i] + step
            }
            i += 1
        }
        return out
    }

    /// t 이후 5초 안에서 처음 잡힌 좌표. 파일 메타데이터에 넣을 위치로 쓴다.
    func fix(after t: Double) -> SeiFrame? {
        for i in times.indices {
            if times[i] < t { continue }
            if times[i] > t + 5 { break }
            if frames[i].hasLocation { return frames[i] }
        }
        return nil
    }
}

struct Coordinate: Hashable, Sendable {
    var latitude: Double
    var longitude: Double
}

/// 주행 한 구간을 1초에 한 점씩. 지도와 주소 조회가 같이 쓴다.
struct DriveSample: Sendable {
    var time: Double
    var latitude: Double
    var longitude: Double
    var heading: Double
    var speedMps: Float
}

func driveSamples(_ telemetry: Telemetry, _ a: Double, _ b: Double) -> [DriveSample] {
    let lo = min(a, b), hi = max(a, b)
    var out: [DriveSample] = []
    var next = lo
    for i in telemetry.times.indices {
        let t = telemetry.times[i], f = telemetry.frames[i]
        guard t >= lo, t <= hi, t >= next, f.hasLocation else { continue }
        next = t + 1
        out.append(DriveSample(time: t, latitude: f.latitude, longitude: f.longitude,
                               heading: f.heading, speedMps: f.speedMps))
    }
    return out
}

/// 주소가 바뀌는 자리마다 한 칸.
struct AddressStamp: Sendable {
    var time: Double
    var address: String
}

/// t 이전의 가장 최근 주소. 첫 칸보다 앞이면 첫 칸을 쓴다.
func address(in track: [AddressStamp], at t: Double) -> String? {
    guard let first = track.first else { return nil }
    var a = first.address
    for x in track {
        if x.time <= t { a = x.address } else { break }
    }
    return a
}

// MARK: - 내보내기 계획

/// 안전신문고가 받는 한 편 크기(약 130 MB)
let reportCapBytes = 125_000_000

/// 오버레이를 입혀 다시 인코딩할 때의 H.264 품질 (AVVideoQualityKey).
/// 원본(H.264 약 10.5 Mbps)에서 20초씩 재어 본 값: 고정 24 Mbps 와 화질이 같으면서
/// 숲길 23.9 · 시내 11.6 · 밤 고속도로 6.6 Mbps 로 장면에 맞춰 비트를 쓴다.
/// 고정 비트레이트는 쉬운 장면에 비트를 버리고, 12 Mbps 로 낮추면 어려운 장면이 뭉개졌다.
let overlayQuality = 0.55
/// 위 품질로 재어 본 비트레이트의 폭. 예상 크기를 보여 줄 때만 쓴다.
let overlayQualityRates = 6_000_000...24_000_000
/// 품질 기준으로 구운 것이 한도를 넘어 다시 구울 때 쓰는 평균 비트레이트의 위, 그리고 쓸 만한 아래
let maxBitrate = 24_000_000
let minGoodBitrate = 12_000_000

/// 어떻게 압축할지
enum VideoRate: Sendable, Equatable {
    /// 장면에 맞춰 비트를 쓴다. 크기는 미리 알 수 없다.
    case quality(Double)
    /// 평균 비트레이트 고정
    case bitrate(Int)
}

/// 한도 안에 들도록 맞춘 평균 비트레이트 (15% 는 여유)
func fallbackBitrate(durationSec: Double, capBytes: Int = reportCapBytes) -> Int {
    min(maxBitrate, Int(Double(capBytes) * 8 * 0.85 / max(durationSec, 0.1)))
}

struct ExportPlan: Sendable {
    enum Warning: Sendable { case exceedsCap, lowBitrate }
    /// 다시 인코딩하는가 (원본 그대로면 false)
    var reencodes: Bool
    /// 다시 인코딩하면 장면에 따라 크기가 달라서 폭으로 잡는다
    var estimatedBytes: ClosedRange<Int>
    var warning: Warning?

    var warningText: String? {
        switch warning {
        case .exceedsCap: return "130 MB를 넘습니다. 구간을 줄이세요."
        case .lowBitrate: return "구간이 길어 화질이 떨어질 수 있습니다. 80초 이하를 권합니다."
        case nil: return nil
        }
    }

    /// "17–60 MB", 폭이 없으면 "60 MB"
    var estimatedText: String {
        let lo = estimatedBytes.lowerBound / 1_000_000, hi = estimatedBytes.upperBound / 1_000_000
        return lo == hi ? "\(hi) MB" : "\(lo)–\(hi) MB"
    }
}

enum ExportMode: String, CaseIterable, Sendable {
    case overlay, original
    var label: String { self == .overlay ? "시각·지도 입히기" : "원본 그대로" }
}

func exportPlan(_ mode: ExportMode, durationSec: Double, sourceBytes: Int,
                capBytes: Int = reportCapBytes) -> ExportPlan {
    if mode == .original {
        return ExportPlan(reencodes: false, estimatedBytes: sourceBytes...sourceBytes,
                          warning: sourceBytes > capBytes ? .exceedsCap : nil)
    }
    // 품질 기준으로 굽다가 한도를 넘으면 한도에 맞춘 비트레이트로 다시 굽는다 (Exporter.exportOverlay)
    let d = max(durationSec, 0.1)
    let worst = Int(Double(overlayQualityRates.upperBound) * d / 8)
    let hi = min(worst, capBytes)
    let lo = min(Int(Double(overlayQualityRates.lowerBound) * d / 8), hi)
    let mayFallBack = worst > capBytes
    return ExportPlan(reencodes: true, estimatedBytes: lo...hi,
                      warning: mayFallBack && fallbackBitrate(durationSec: d, capBytes: capBytes) < minGoodBitrate
                          ? .lowBitrate : nil)
}

// MARK: - 글자 만들기

private let stampFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

private let fileStampFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd_HHmmss"
    return f
}()

/// `yyyy-MM-dd HH:mm:ss`, 현지 시각. 영상에 입히고 신고 정보에 복사하는 바로 그 글자.
func stamp(_ d: Date) -> String { stampFormatter.string(from: d) }

/// 저장 파일 이름에 쓰는 `yyyyMMdd_HHmmss`
func fileStamp(_ d: Date) -> String { fileStampFormatter.string(from: d) }

/// `0:00` 꼴. 재생 위치와 구간 길이에 쓴다.
func clock(_ t: Double) -> String {
    let s = max(0, Int(t.rounded(.down)))
    return String(format: "%d:%02d", s / 60, s % 60)
}

func speedText(_ mps: Float) -> String { "\(Int((abs(Double(mps)) * 3.6).rounded())) km/h" }

func coordText(_ lat: Double, _ lon: Double) -> String {
    String(format: "%.5f, %.5f", lat, lon)
}
