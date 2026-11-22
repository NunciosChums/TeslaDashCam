// 테슬라가 대시캠 영상에 프레임마다 심어 두는 주행 정보.
// (teslamotors/dashcam 의 `dashcam.proto`, message SeiMetadata — H.264 의
//  user-data-unregistered SEI NAL 에 실려 온다.)
//
// 여기에는 절대 시각이 없다. 시계는 파일 이름이 알려 준다.
//
// macOS 에는 SEI 를 꺼내 주는 기본 API 가 없으므로(AVFoundation 은 디코딩만 한다)
// 이 부분만 원본 웹 버전의 sei.js 를 그대로 옮겼다. 파일은 다시 인코딩하지 않고
// 압축 샘플만 지나가며 읽으므로 1분 파일 하나가 수십 밀리초면 끝난다.

import Foundation

let gears = ["P", "D", "R", "N"]

struct SeiFrame: Sendable, Equatable {
    var gear = 0
    var frameSeqNo = 0
    var speedMps: Float = 0
    var acceleratorPedal: Float = 0
    /// 핸들을 돌린 각도(도). 음수가 왼쪽이다 — 음수일 때 방위가 줄어드는 것으로 확인했다.
    var steeringAngle: Float = 0
    var blinkerLeft = false
    var blinkerRight = false
    var brake = false
    var autopilot = 0
    var latitude: Double = 0
    var longitude: Double = 0
    var heading: Double = 0

    /// 좌표가 쓸 만한가. (0, 0) 은 아직 위치를 못 잡은 상태다.
    var hasLocation: Bool {
        latitude.isFinite && longitude.isFinite && !(latitude == 0 && longitude == 0)
    }

    var gearLabel: String { gears.indices.contains(gear) ? gears[gear] : "P" }

    /// 가속 페달을 밟은 정도 0…1. 이름은 'position' 이지만 차는 0…100 (%) 으로 적는다
    /// (실제 클립 다섯 편에서 0…44 가 나왔다).
    var acceleratorFraction: Double { min(1, max(0, Double(acceleratorPedal) / 100)) }

    /// 차가 핸들을 잡고 있는가 (FSD 나 오토스티어). TACC 는 속도만 맞추므로 아니다.
    var autosteering: Bool { autopilot == 1 || autopilot == 2 }

    /// 오토파일럿 상태 (dashcam.proto 의 AutopilotState). 꺼져 있으면 nil.
    var autopilotLabel: String? {
        switch autopilot {
        case 1: return "FSD (감독형)"
        case 2: return "오토스티어"
        case 3: return "TACC"
        default: return nil
        }
    }
}

extension Optional where Wrapped == SeiFrame {
    var hasLocation: Bool { self?.hasLocation ?? false }
}

// MARK: - NAL 쪼개기

enum SEI {
    /// 길이 접두 방식(AVCC) 샘플을 NAL 단위로 쪼갠다. 길이가 샘플을 넘으면 그 자리에서 멈춘다.
    /// 복사를 피하려고 샘플 안의 범위만 돌려준다.
    static func nalRanges(_ sample: UnsafeRawBufferPointer, lengthSize: Int = 4) -> [Range<Int>] {
        var out: [Range<Int>] = []
        guard lengthSize >= 1, lengthSize <= 4 else { return out }
        var i = 0
        while i + lengthSize <= sample.count {
            var len = 0
            for k in 0..<lengthSize { len = len * 256 + Int(sample[i + k]) }
            i += lengthSize
            if len <= 0 || i + len > sample.count { break }
            out.append(i..<(i + len))
            i += len
        }
        return out
    }

    /// 영상이 H.264 인지 HEVC 인지. NAL 머리 길이와 SEI 종류 번호가 다르다.
    enum Codec: Sendable {
        case h264, hevc
        var headerSize: Int { self == .h264 ? 1 : 2 }
    }

    /// 테슬라의 SEI: SEI NAL 안에 페이로드 종류 5, 0x42 가 여러 개 뒤에 0x69,
    /// 그다음부터 끝 바이트 앞까지가 protobuf. 그 모양이 아니면 nil.
    static func frame(fromNal nal: UnsafeRawBufferPointer, codec: Codec = .h264) -> SeiFrame? {
        let h = codec.headerSize
        guard nal.count >= h + 4 else { return nil }
        switch codec {
        case .h264: guard (nal[0] & 0x1f) == 6 else { return nil }
        case .hevc: guard ((nal[0] >> 1) & 0x3f) == 39 || ((nal[0] >> 1) & 0x3f) == 40 else { return nil }
        }
        guard nal[h] == 5 else { return nil }                    // user_data_unregistered
        var i = h + 2
        let first = i
        while i < nal.count, nal[i] == 0x42 { i += 1 }
        guard i > first, i + 1 < nal.count, nal[i] == 0x69 else { return nil }

        // emulation prevention 바이트 걷어내기 (00 00 03 → 00 00)
        var payload = [UInt8]()
        payload.reserveCapacity(nal.count - i)
        var zeros = 0
        for k in (i + 1)..<(nal.count - 1) {
            let x = nal[k]
            if zeros >= 2 && x == 3 { zeros = 0; continue }
            payload.append(x)
            zeros = x == 0 ? zeros + 1 : 0
        }
        return decode(payload)
    }

    /// 샘플 안에서 처음으로 해석되는 SEI.
    static func frame(fromSample sample: UnsafeRawBufferPointer, lengthSize: Int = 4,
                      codec: Codec = .h264) -> SeiFrame? {
        for r in nalRanges(sample, lengthSize: lengthSize) {
            let sub = UnsafeRawBufferPointer(rebasing: sample[r])
            if let f = frame(fromNal: sub, codec: codec) { return f }
        }
        return nil
    }

    // MARK: - protobuf

    /// SeiMetadata 해석. 모르는 항목은 건너뛰고, 모양이 깨지면 nil.
    static func decode(_ p: [UInt8]) -> SeiFrame? {
        var i = 0

        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < p.count, shift < 64 {
                let x = p[i]; i += 1
                v |= UInt64(x & 0x7f) << shift
                if x & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        func float64() -> Double? {
            guard i + 8 <= p.count else { return nil }
            let v = p.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt64.self) }
            i += 8
            return Double(bitPattern: UInt64(littleEndian: v))
        }
        func float32() -> Float? {
            guard i + 4 <= p.count else { return nil }
            let v = p.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt32.self) }
            i += 4
            return Float(bitPattern: UInt32(littleEndian: v))
        }

        var f = SeiFrame()
        while i < p.count {
            guard let key = varint() else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:                                              // varint
                guard let v = varint() else { return nil }
                switch field {
                case 2: f.gear = v <= 3 ? Int(v) : 0
                case 3: f.frameSeqNo = Int(truncatingIfNeeded: v)
                case 7: f.blinkerLeft = v != 0
                case 8: f.blinkerRight = v != 0
                case 9: f.brake = v != 0
                case 10: f.autopilot = v <= 3 ? Int(v) : 0
                default: break
                }
            case 1:                                              // 64비트
                guard let d = float64() else { return nil }
                switch field {
                case 11: f.latitude = d
                case 12: f.longitude = d
                case 13: f.heading = d
                default: break
                }
            case 2:                                              // 길이 지정 — 쓰지 않으므로 건너뛴다
                guard let n = varint(), Int(n) <= p.count - i else { return nil }
                i += Int(n)
            case 5:                                              // 32비트
                guard let x = float32() else { return nil }
                switch field {
                case 4: f.speedMps = x
                case 5: f.acceleratorPedal = x
                case 6: f.steeringAngle = x
                default: break
                }
            default:
                return nil
            }
        }
        return f
    }
}
