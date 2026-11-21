// 영상에 입히는 주소.
//
// 웹 버전은 Overpass API 로 주행 구간의 도로 모양을 받아 와서 차의 방위까지 따져
// 어느 도로 위인지 직접 맞췄다(약 120줄 + 외부 서버 의존). macOS 의 지오코더는 좌표를
// 바로 한국 주소로 바꿔 주지만, 애플 지도는 한국에서 도로명이 아니라 지번을 돌려준다
// ("경기도 구리시 교문동 260-9").
//
// 그래서 둘을 합친다. 행정 구역은 지오코더에서, 도로명은 차량이 event.json 에 적어 둔
// street 에서 가져와 "경기도 구리시 경춘로" 를 만든다. 도로명은 차량 내비게이션이 적은
// 값이라 외부 서버에 묻지 않아도 되고, 이벤트가 난 그 도로를 정확히 가리킨다.
//
// 위치 권한은 필요하지 않다 — 내 위치를 묻는 게 아니라 좌표를 주소로 바꾸는 것뿐이다.

import CoreLocation
import Foundation

/// 주소 조회가 어디까지 왔는지. 화면에 "주소 찾는 중…" 을 띄울지 고를 때 쓴다.
enum AddressState: Sendable, Equatable {
    case idle, loading, ready, failed
}

actor AddressFinder {
    static let shared = AddressFinder()

    /// 좌표를 약 110 m 격자로 묶어 담아 둔다. 같은 길을 다시 지나가면 조회하지 않는다.
    private var cache: [String: Mark?] = [:]

    /// 지오코더에서 뽑아 둔 주소 조각들.
    private struct Mark: Sendable {
        var admin: String?          // 경상남도
        var locality: String?       // 거제시
        var subLocality: String?    // 일운면
        var road: String?           // 거제대로 (도심에서는 동 이름이 온다)
        var lot: String?            // 260-9
    }

    /// 한 번에 조회할 지점 수 상한. 지오코더는 많이 부르면 막으므로 넉넉히 끊는다.
    private let maxProbes = 24
    /// 조회 지점 간격(m)
    private let probeSpacing = 120.0

    private func key(_ lat: Double, _ lon: Double) -> String {
        String(format: "%.3f,%.3f", lat, lon)
    }

    /// 주행 표본들 → 주소가 바뀔 때마다 한 칸인 목록. 한 곳도 못 얻으면 nil.
    /// `street` 는 차량이 적어 둔 도로명 (event.json).
    func track(for samples: [DriveSample], street: String?) async -> [AddressStamp]? {
        guard !samples.isEmpty else { return [] }

        // 약 120 m 마다 한 지점씩 뽑고, 너무 많으면 고르게 솎는다
        var probes: [DriveSample] = []
        for s in samples {
            if let last = probes.last, metres(last, s) < probeSpacing { continue }
            probes.append(s)
        }
        while probes.count > maxProbes {
            probes = probes.enumerated().filter { $0.offset % 2 == 0 || $0.offset == probes.count - 1 }.map(\.element)
        }

        var found: [(sample: DriveSample, address: String)] = []
        var any = false
        for p in probes {
            let k = key(p.latitude, p.longitude)
            var mark: Mark?
            if let hit = cache[k] {
                mark = hit
                any = true
            } else {
                guard let looked = await lookup(p.latitude, p.longitude) else { continue }  // 막히면 그 지점만 건너뛴다
                any = true
                cache[k] = looked
                mark = looked
            }
            if let mark, let address = compose(mark, street: street) { found.append((p, address)) }
        }
        guard any else { return nil }
        guard !found.isEmpty else { return [] }

        // 표본마다 가장 가까운 조회 지점의 주소를 쓰고, 바뀌는 자리마다 한 칸 남긴다
        var out: [AddressStamp] = []
        var shown: String?
        for s in samples {
            guard let near = found.min(by: { metres($0.sample, s) < metres($1.sample, s) }) else { continue }
            if near.address != shown {
                out.append(AddressStamp(time: s.time, address: near.address))
                shown = near.address
            }
        }
        return out
    }

    /// 애플이 주는 모양이 두 가지다.
    ///   도심: thoroughfare 가 동 이름, subThoroughfare 가 지번 → "경기도 구리시 교문동 260-9"
    ///   시외: thoroughfare 가 도로명, 지번은 없음             → "경상남도 거제시 일운면 거제대로"
    /// 겹치는 칸(동 이름이 subLocality 와 같은 경우)은 이어 붙일 때 걸러지므로 그냥 다 넣는다.
    /// 둘 다 없는 곳에서만 차량이 event.json 에 적어 둔 도로명으로 갈음한다.
    private func compose(_ mark: Mark, street: String?) -> String? {
        func join(_ parts: [String?]) -> String {
            var out: [String] = []
            for p in parts {
                guard let p, !p.isEmpty else { continue }
                // "서울특별시" 와 "서울", "교문동" 과 "교문동" 처럼 한쪽이 다른 쪽에 들어 있으면 긴 쪽만
                if let i = out.firstIndex(where: { $0.contains(p) || p.contains($0) }) {
                    if p.count > out[i].count { out[i] = p }
                    continue
                }
                out.append(p)
            }
            return out.joined(separator: " ")
        }
        let fallback = (street?.isEmpty ?? true) ? nil : street
        let known = mark.road ?? (mark.lot == nil ? fallback : nil)
        let address = join([mark.admin, mark.locality, mark.subLocality, known])
            + (mark.lot.map { " " + $0 } ?? "")
        return address.isEmpty ? nil : address
    }

    /// 좌표 하나 → 주소 조각들. 네트워크가 막히면 nil(다시 시도할 수 있게 담아 두지 않는다),
    /// 주소가 아예 없는 바다·산속이면 `.some(nil)` 로 담아 둔다.
    @available(macOS, deprecated: 26.0,
               message: "macOS 26 부터는 MapKit 의 MKReverseGeocodingRequest 로 같은 값을 얻을 수 있다")
    private func lookup(_ lat: Double, _ lon: Double) async -> Mark?? {
        let location = CLLocation(latitude: lat, longitude: lon)
        do {
            let marks = try await CLGeocoder().reverseGeocodeLocation(location,
                                                                      preferredLocale: Locale(identifier: "ko_KR"))
            guard let m = marks.first else { return .some(nil) }
            return .some(Mark(admin: m.administrativeArea, locality: m.locality,
                              subLocality: m.subLocality, road: m.thoroughfare,
                              lot: m.subThoroughfare))
        } catch let error as NSError {
            // 그 좌표에 주소가 없을 뿐이면 다시 물어도 같다
            if error.domain == kCLErrorDomain, error.code == CLError.geocodeFoundNoResult.rawValue {
                return .some(nil)
            }
            return nil
        }
    }
}

private let earthRadius = 6_371_000.0
private let rad = Double.pi / 180

/// 두 점 사이 거리(m). 짧은 거리에서는 이 평면 근사가 충분하다.
func metres(_ a: DriveSample, _ b: DriveSample) -> Double {
    let x = (b.longitude - a.longitude) * rad * cos((a.latitude + b.latitude) / 2 * rad)
    let y = (b.latitude - a.latitude) * rad
    return (x * x + y * y).squareRoot() * earthRadius
}
