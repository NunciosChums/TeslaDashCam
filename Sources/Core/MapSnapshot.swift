// 오버레이에 들어가는 작은 지도.
//
// 웹 버전은 OpenStreetMap 벡터 타일을 받아 도로·건물·글자를 직접 그렸다(약 200줄).
// macOS 에는 MKMapSnapshotter 가 있어서 애플 지도를 한 장으로 받아 오고,
// 좌표 → 그림 위 점 변환도 같이 해 준다. 어두운 모양새도 기본으로 지원한다.
//
// 지도는 영상 속 차를 따라간다. 화면에는 지금 자리를 가운데 둔 `MapMaker.view` 미터 네모만
// 보여 주고, 그 세 배 넓이를 덮는 조각을 받아 두었다가 잘라 쓴다. 차가 조각 가장자리로
// 다가가면 그 앞쪽을 가운데 둔 새 조각을 받는다.

import AppKit
import MapKit

/// 지도 조각 한 장. 가운데 둘레 `MapMaker.cover` 미터를 덮는다.
final class MapTile {
    let image: NSImage
    /// 그림 한 변의 길이(포인트)
    let side: CGFloat
    let center: Coordinate
    /// 1 m 가 그림에서 몇 포인트인지
    let pointsPerMeter: CGFloat
    /// 클립 전체 경로를 이 그림 좌표로 옮긴 점들 (왼쪽 위 기준, y 는 아래로)
    let routePoints: [CGPoint]
    private let snapshot: MKMapSnapshotter.Snapshot

    init(snapshot: MKMapSnapshotter.Snapshot, side: CGFloat, center: Coordinate, route: [Coordinate]) {
        self.snapshot = snapshot
        self.image = snapshot.image
        self.side = side
        self.center = center
        func at(_ c: Coordinate) -> CGPoint {
            MapMaker.flip(snapshot.point(for: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)),
                          side: side)
        }
        // 애플이 영역을 그림 비율에 맞춰 조금 고칠 수 있어서, 축척은 넣은 값이 아니라 실제로 재 본다
        let north = Coordinate(latitude: center.latitude + 100 / MapMaker.metersPerDegree, longitude: center.longitude)
        self.pointsPerMeter = max(0.01, abs(at(center).y - at(north).y) / 100)
        self.routePoints = route.map(at)
    }

    /// 좌표 → 그림 좌표(왼쪽 위 기준). 그림 밖 좌표도 같은 축척으로 이어서 옮긴다.
    func project(_ latitude: Double, _ longitude: Double) -> CGPoint {
        MapMaker.flip(snapshot.point(for: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)),
                      side: side)
    }
}

/// 영상을 따라가는 지도: 클립 전체 경로와 지금까지 받아 둔 조각들.
/// 조각이 늘 때마다 통째로 바꿔 끼우므로, 내보내기가 들고 가는 동안 바뀌지 않는다.
struct MapTrack {
    var route: [Coordinate] = []
    var tiles: [MapTile] = []

    /// 이 자리를 그리기에 가장 알맞은 조각. 아직 덮는 조각이 없으면(받는 중) 가장 가까운 것을 준다.
    func tile(near c: Coordinate) -> MapTile? {
        tiles.min { MapMaker.distance($0.center, c) < MapMaker.distance($1.center, c) }
    }

    /// 이 자리를 가운데 둔 창이 어느 조각 안에 온전히 들어가는가
    func covers(_ c: Coordinate) -> Bool {
        tiles.contains { MapMaker.distance($0.center, c) <= MapMaker.reach }
    }
}

enum MapMaker {
    /// 화면에 보이는 지도 한 변(m)
    static let view = 400.0
    /// 조각 하나가 덮는 한 변(m)
    static let cover = view * 3
    /// 조각 가운데에서 이만큼(m)까지는 창이 조각 밖으로 나가지 않는다
    static let reach = (cover - view) / 2
    /// 화면 지도 한 변의 기준 크기(포인트). 조각은 같은 밀도로 세 배 크기로 받는다.
    static let viewPoints: CGFloat = 320

    static let metersPerDegree = 111_320.0

    /// MKMapSnapshot 은 macOS 의 NSImage 와 같은 왼쪽 **아래** 기준 좌표를 돌려준다.
    /// 오버레이는 전부 왼쪽 위 기준이라 여기서 한 번 뒤집어 준다.
    static func flip(_ p: CGPoint, side: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: side - p.y)
    }

    /// 두 좌표의 동서·남북 거리 중 큰 쪽(m). 네모 창이 들어가는지 볼 때 쓴다.
    static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let cos = Foundation.cos((a.latitude + b.latitude) / 2 * .pi / 180)
        return max(abs(a.latitude - b.latitude) * metersPerDegree,
                   abs(a.longitude - b.longitude) * metersPerDegree * cos)
    }

    /// 경로를 `meters` 간격 정도로 솎는다. 매 프레임 그리는 선이 쓸데없이 길어지지 않게.
    static func thinned(_ route: [Coordinate], meters: Double = 3) -> [Coordinate] {
        var out: [Coordinate] = []
        for c in route {
            if let l = out.last, distance(l, c) < meters { continue }
            out.append(c)
        }
        if let last = route.last, out.last != last { out.append(last) }
        return out
    }

    /// 지나갈 자리들(시간 순)을 덮으려면 새로 받아야 할 조각의 가운데들.
    /// 조각은 차가 들어선 자리보다 조금 앞을 가운데 두어 한 장으로 더 오래 쓴다.
    static func plan(along positions: [Coordinate], having tiles: [MapTile]) -> [Coordinate] {
        var centers = tiles.map(\.center)
        var out: [Coordinate] = []
        for (i, p) in positions.enumerated() {
            if centers.contains(where: { distance($0, p) <= reach }) { continue }
            let ahead = positions[i...].first { distance(p, $0) >= reach * 0.8 } ?? positions.last!
            let center = distance(p, ahead) <= reach ? ahead : p
            centers.append(center)
            out.append(center)
        }
        return out
    }

    /// `center` 둘레 조각 한 장을 받아 온다. 못 받으면 nil.
    static func tile(center: Coordinate, route: [Coordinate]) async -> MapTile? {
        let side = viewPoints * cover / view
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
            latitudinalMeters: cover, longitudinalMeters: cover)
        options.size = CGSize(width: side, height: side)
        options.mapType = .mutedStandard                 // 경로가 묻히지 않는 차분한 모양
        // 애플이 아는 장소(상호·병원·주유소 등)를 같이 보여 준다. 어디였는지 알아보는 데
        // 도로명보다 빠를 때가 많다. 표시 밀도는 애플이 지도 크기에 맞춰 알아서 줄인다.
        options.pointOfInterestFilter = .includingAll
        options.showsBuildings = true
        options.appearance = NSAppearance(named: .darkAqua)

        let snapshotter = MKMapSnapshotter(options: options)
        do {
            let snapshot: MKMapSnapshotter.Snapshot = try await withCheckedThrowingContinuation { k in
                snapshotter.start(with: .global(qos: .userInitiated)) { shot, error in
                    if let shot { k.resume(returning: shot) }
                    else { k.resume(throwing: error ?? MediaError.unreadable) }
                }
            }
            return MapTile(snapshot: snapshot, side: side, center: center, route: route)
        } catch {
            return nil
        }
    }

    /// 여러 조각을 차례로 받는다. 못 받은 것은 건너뛴다.
    static func tiles(centers: [Coordinate], route: [Coordinate]) async -> [MapTile] {
        var out: [MapTile] = []
        for c in centers {
            if Task.isCancelled { break }
            if let t = await tile(center: c, route: route) { out.append(t) }
        }
        return out
    }
}
