// 오버레이에 들어가는 작은 지도.
//
// 웹 버전은 OpenStreetMap 벡터 타일을 받아 도로·건물·글자를 직접 그렸다(약 200줄).
// macOS 에는 MKMapSnapshotter 가 있어서 애플 지도를 한 장으로 받아 오고,
// 좌표 → 그림 위 점 변환도 같이 해 준다. 어두운 모양새도 기본으로 지원한다.

import AppKit
import MapKit

/// 지도 한 장과 그 위에 얹을 경로.
final class MapBackdrop {
    let image: NSImage
    /// 그림 한 변의 길이(포인트). 그릴 때 이 값으로 비례를 잡는다.
    let side: CGFloat
    /// 주행 경로를 그림 좌표로 옮긴 점들 (왼쪽 위 기준, y 는 아래로)
    let routePoints: [CGPoint]
    private let snapshot: MKMapSnapshotter.Snapshot

    init(image: NSImage, side: CGFloat, routePoints: [CGPoint], snapshot: MKMapSnapshotter.Snapshot) {
        self.image = image
        self.side = side
        self.routePoints = routePoints
        self.snapshot = snapshot
    }

    /// 좌표 → 그림 좌표(왼쪽 위 기준).
    func project(_ latitude: Double, _ longitude: Double) -> CGPoint {
        MapMaker.flip(snapshot.point(for: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)),
                      side: side)
    }
}

enum MapMaker {
    /// MKMapSnapshot 은 macOS 의 NSImage 와 같은 왼쪽 **아래** 기준 좌표를 돌려준다.
    /// 오버레이는 전부 왼쪽 위 기준이라 여기서 한 번 뒤집어 준다.
    static func flip(_ p: CGPoint, side: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: side - p.y)
    }

    /// 경로를 감싸는 정사각 영역. 30 % 여유를 두고 최소 300 m 는 보이게 한다.
    static func region(for route: [Coordinate]) -> MKCoordinateRegion? {
        guard !route.isEmpty else { return nil }
        let lats = route.map(\.latitude), lons = route.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2,
                                            longitude: (lons.min()! + lons.max()!) / 2)
        let cos = Foundation.cos(center.latitude * .pi / 180)
        let across = max((lats.max()! - lats.min()!) * 111_320,
                         (lons.max()! - lons.min()!) * 111_320 * cos) * 1.3
        let side = max(300, across)
        return MKCoordinateRegion(center: center, latitudinalMeters: side, longitudinalMeters: side)
    }

    /// 경로 주변 지도를 받아 온다. 경로가 비었거나 지도를 못 받으면 nil.
    /// `side` 는 포인트 단위이고 실제 그림은 2배(레티나)로 받는다.
    static func make(route: [Coordinate], side: CGFloat = 320) async -> MapBackdrop? {
        guard let region = region(for: route) else { return nil }

        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = CGSize(width: side, height: side)
        options.mapType = .mutedStandard                 // 경로가 묻히지 않는 차분한 모양
        // 애플이 아는 장소(상호·병원·주유소 등)를 같이 보여 준다. 어디였는지 알아보는 데
        // 도로명보다 빠를 때가 많다. 표시 밀도는 애플이 지도 크기에 맞춰 알아서 줄인다.
        options.pointOfInterestFilter = .includingAll
        options.showsBuildings = true
        options.appearance = NSAppearance(named: .darkAqua)

        let snapshotter = MKMapSnapshotter(options: options)
        let snapshot: MKMapSnapshotter.Snapshot
        do {
            snapshot = try await withCheckedThrowingContinuation { k in
                snapshotter.start(with: .global(qos: .userInitiated)) { shot, error in
                    if let shot { k.resume(returning: shot) }
                    else { k.resume(throwing: error ?? MediaError.unreadable) }
                }
            }
        } catch {
            return nil
        }
        let points = route.map { flip(snapshot.point(for: CLLocationCoordinate2D(latitude: $0.latitude,
                                                                                longitude: $0.longitude)),
                                      side: side) }
        return MapBackdrop(image: snapshot.image, side: side, routePoints: points, snapshot: snapshot)
    }
}
