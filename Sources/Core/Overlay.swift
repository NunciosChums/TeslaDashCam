// 영상에 입히는 것들. 미리보기(영상 위에 겹친 뷰)와 내보내기(비트맵)가 같은 함수를 부르므로
// 화면에서 본 그대로 저장된다.
//
// 기본 크기에서는 모든 것이 화면 위쪽 15 % / 아래쪽 35 % 안에 머문다.
// 다른 차의 번호판이 있는 가운데는 가리지 않는다. 위쪽 가운데의 주행 정보(차량 화면과 같은
// 기어·페달·깜빡이·핸들 표시)는 `DriveHUD.swift` 가 그린다.
//
// 좌표계는 왼쪽 위가 (0, 0) 이고 y 는 아래로 간다(웹 canvas 와 같게). 부르는 쪽이
// 뒤집힌 NSGraphicsContext 를 깔아 두어야 한다 — `Overlay.render` 가 그 일을 해 준다.

import AppKit

// MARK: - 설정

struct OverlayOptions: Codable, Equatable, Sendable {
    var timestamp = true
    var speed = true
    var drive = true
    var map = true
    var location = true
    var plate = true
    var textScale = 1.0
    var mapScale = 1.0
    var plateScale = 1.0
    var driveScale = 1.0

    private static let key = "dashcam.overlay"

    init() {}

    /// 예전에 저장된 설정에 없는 항목은 기본값으로 둔다. (자동 생성된 디코더는 하나라도 빠지면
    /// 통째로 실패해서, 항목을 늘릴 때마다 사용자가 맞춰 둔 설정이 날아간다.)
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OverlayOptions()
        timestamp = try c.decodeIfPresent(Bool.self, forKey: .timestamp) ?? d.timestamp
        speed = try c.decodeIfPresent(Bool.self, forKey: .speed) ?? d.speed
        drive = try c.decodeIfPresent(Bool.self, forKey: .drive) ?? d.drive
        map = try c.decodeIfPresent(Bool.self, forKey: .map) ?? d.map
        location = try c.decodeIfPresent(Bool.self, forKey: .location) ?? d.location
        plate = try c.decodeIfPresent(Bool.self, forKey: .plate) ?? d.plate
        textScale = try c.decodeIfPresent(Double.self, forKey: .textScale) ?? d.textScale
        mapScale = try c.decodeIfPresent(Double.self, forKey: .mapScale) ?? d.mapScale
        plateScale = try c.decodeIfPresent(Double.self, forKey: .plateScale) ?? d.plateScale
        driveScale = try c.decodeIfPresent(Double.self, forKey: .driveScale) ?? d.driveScale
    }

    static func load() -> OverlayOptions {
        guard let data = UserDefaults.standard.data(forKey: key),
              let o = try? JSONDecoder().decode(OverlayOptions.self, from: data) else { return OverlayOptions() }
        return o
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    /// 켜고 끄는 것들. UI 가 이 목록으로 단추를 만든다.
    enum Toggle: String, CaseIterable, Identifiable {
        case timestamp, speed, drive, map, location, plate
        var id: String { rawValue }
        var label: String {
            switch self {
            case .timestamp: return "시각"
            case .speed: return "속도"
            case .drive: return "주행 정보"
            case .map: return "지도"
            case .location: return "위치"
            case .plate: return "번호판"
            }
        }
        var help: String {
            switch self {
            case .speed: return "왼쪽 위에 속도만 적습니다. 주행 정보를 켜 두면 그 안에 속도가 들어갑니다."
            case .drive: return "차량 화면처럼 위쪽 가운데에 기어·브레이크·가속 페달·방향지시등·핸들·오토파일럿을 보여 줍니다."
            default: return label
            }
        }
    }

    subscript(toggle: Toggle) -> Bool {
        get {
            switch toggle {
            case .timestamp: return timestamp
            case .speed: return speed
            case .drive: return drive
            case .map: return map
            case .location: return location
            case .plate: return plate
            }
        }
        set {
            switch toggle {
            case .timestamp: timestamp = newValue
            case .speed: speed = newValue
            case .drive: drive = newValue
            case .map: map = newValue
            case .location: location = newValue
            case .plate: plate = newValue
            }
        }
    }

    enum Scale: String, CaseIterable, Identifiable {
        case text, drive, map, plate
        var id: String { rawValue }
        var label: String {
            switch self {
            case .text: return "글자"
            case .drive: return "주행"
            case .map: return "지도"
            case .plate: return "번호판"
            }
        }
    }

    subscript(scale: Scale) -> Double {
        get {
            switch scale {
            case .text: return textScale
            case .drive: return driveScale
            case .map: return mapScale
            case .plate: return plateScale
            }
        }
        set {
            switch scale {
            case .text: textScale = newValue
            case .drive: driveScale = newValue
            case .map: mapScale = newValue
            case .plate: plateScale = newValue
            }
        }
    }
}

// MARK: - 그릴 내용

/// 고른 차에 대해 오버레이가 보여 줄 것: 번호와, 읽어 낸 자리를 크게 키운 그림.
struct PlateOverlay {
    var text: String
    var crop: NSImage?
}

struct OverlayState {
    var wallTime: Date?
    var sei: SeiFrame?
    var options: OverlayOptions
    var map: MapTrack?
    var address: String?
    var note: String = ""
    var plate: PlateOverlay?
}

// MARK: - 그리기

enum Overlay {
    static let amber = NSColor(srgbRed: 1, green: 0.839, blue: 0.039, alpha: 1)
    static let blue = NSColor(srgbRed: 0.039, green: 0.518, blue: 1, alpha: 1)

    static func attrs(_ size: Double, _ color: NSColor,
                              weight: NSFont.Weight = .bold) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
    }

    /// 뒤집힌 문맥을 깔고 그린다. 미리보기 뷰와 내보내기가 모두 이걸 지나간다.
    static func render(_ state: OverlayState, size: CGSize, in cg: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        cg.saveGState()
        cg.translateBy(x: 0, y: size.height)                 // 왼쪽 위 기준으로 바꾼다
        cg.scaleBy(x: 1, y: -1)
        draw(state, size: size)
        cg.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 뒤집힌 문맥(왼쪽 위 기준)에 그림을 똑바로 그린다.
    ///
    /// 그냥 NSImage 에 맡기면 안 된다. 같은 문맥에서 `draw(in:)` 은 똑바로 나오는데
    /// `draw(in:from:operation:fraction:)` 은 위아래가 뒤집혀 나온다 (확인함). 투명도를 주려면
    /// 뒤집히는 쪽을 써야 해서, 아예 CGImage 를 직접 그리고 뒤집기를 여기서 한 번만 한다.
    static func drawImage(_ image: NSImage, in rect: CGRect, alpha: CGFloat = 1) {
        guard let cg = NSGraphicsContext.current?.cgContext,
              let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        cg.saveGState()
        cg.setAlpha(alpha)
        cg.interpolationQuality = .high
        cg.translateBy(x: rect.minX, y: rect.maxY)      // CGContext 는 y 가 위로 간다
        cg.scaleBy(x: 1, y: -1)
        cg.draw(bitmap, in: CGRect(origin: .zero, size: rect.size))
        cg.restoreGState()
    }

    /// 글자 상자 크기. 재는 방식과 그리는 방식이 어긋나지 않게 한곳에 둔다.
    static func labelSize(_ text: String, _ s: Double) -> CGSize {
        let fontSize = max(14, 34 * s)
        let w = (text as NSString).size(withAttributes: attrs(fontSize, .white)).width
        return CGSize(width: w + 24 * s, height: fontSize * 1.25 + 12 * s)
    }

    /// 70 % 검정 둥근 상자 안의 흰(또는 지정색) 글자. 상자의 아래쪽 y 를 돌려준다.
    @discardableResult
    static func label(_ text: String, x: Double, y: Double, s: Double, color: NSColor = .white) -> Double {
        let box = labelSize(text, s)
        NSColor(white: 0, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: box.width, height: box.height),
                     xRadius: 8 * s, yRadius: 8 * s).fill()
        let a = attrs(max(14, 34 * s), color)
        let th = (text as NSString).size(withAttributes: a).height
        (text as NSString).draw(at: CGPoint(x: x + 12 * s, y: y + (box.height - th) / 2), withAttributes: a)
        return y + box.height
    }

    static func draw(_ state: OverlayState, size: CGSize) {
        let width = size.width, height = size.height
        let s = width / 1920                                 // 1920 폭을 기준으로 비례
        let pad = 24 * s
        let o = state.options
        let ts = s * o.textScale

        var y = pad
        if o.timestamp, let wall = state.wallTime {
            y = label(stamp(wall), x: pad, y: y, s: ts) + 8 * ts
        }
        // 주행 정보 패널에 속도가 들어 있으므로, 그게 보이는 동안에는 속도를 따로 적지 않는다
        if o.drive, let sei = state.sei {
            drawDrive(sei, width: width, frameScale: s, scale: o.driveScale)
        } else if o.speed, let sei = state.sei {
            label(speedText(sei.speedMps), x: pad, y: y, s: ts)
        }

        var mapLeft = width - pad
        if o.map, let sei = state.sei, sei.hasLocation,
           let tile = state.map?.tile(near: Coordinate(latitude: sei.latitude, longitude: sei.longitude)) {
            let side = min(340 * s * o.mapScale, height - 48 * s)
            drawMap(tile, sei: sei, x: width - pad - side, y: height - pad - side, side: side, s: s)
            mapLeft -= side + 12 * s
        }

        // 주소를 좌표 위에, 지도 옆에 아래쪽으로 붙인다 (지도 위는 번호판이 있는 자리라 비워 둔다)
        var locLeft = mapLeft, locTop = height - pad
        if o.location, let sei = state.sei, sei.hasLocation {
            let lines = [state.address, coordText(sei.latitude, sei.longitude)].compactMap { $0 }
            var bottom = height - pad
            for line in lines.reversed() {
                let b = labelSize(line, ts * 0.8)
                let x = max(pad, mapLeft - b.width)
                label(line, x: x, y: bottom - b.height, s: ts * 0.8)
                locLeft = min(locLeft, x)
                locTop = bottom - b.height
                bottom -= b.height + 6 * ts
            }
        }

        let note = state.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty {
            let t = "위반: " + note
            let b = labelSize(t, ts * 0.9)
            let collides = pad + b.width + 12 * s > locLeft
            label(t, x: pad, y: (collides ? locTop - 6 * ts : height - pad) - b.height, s: ts * 0.9, color: amber)
        }

        if o.plate, let plate = state.plate {
            drawPlate(plate, width: width, height: height, frameScale: s, scale: o.plateScale)
        }
    }

    // MARK: 지도

    /// 지금 자리를 가운데 두고 조각에서 `MapMaker.view` 미터 네모를 잘라 그린다.
    private static func drawMap(_ tile: MapTile, sei: SeiFrame,
                                x: Double, y: Double, side: Double, s: Double) {
        let here = tile.project(sei.latitude, sei.longitude)
        let k = side / (MapMaker.view * tile.pointsPerMeter)
        let c = CGPoint(x: x + side / 2, y: y + side / 2)
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: c.x + (p.x - here.x) * k, y: c.y + (p.y - here.y) * k) }
        let box = CGRect(x: x, y: y, width: side, height: side)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: box, xRadius: 12 * s, yRadius: 12 * s).addClip()

        // 새 조각을 받는 사이 창 일부가 조각 밖으로 나가면 그 자리는 어두운 바탕으로 둔다.
        // 바탕과 지도를 한 겹으로 묶어 투명도를 한 번만 준다.
        if let cg = NSGraphicsContext.current?.cgContext {
            cg.saveGState()
            cg.setAlpha(0.92)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).setFill()
            box.fill()
            let origin = place(.zero)
            drawImage(tile.image, in: CGRect(x: origin.x, y: origin.y,
                                             width: tile.side * k, height: tile.side * k))
            cg.endTransparencyLayer()
            cg.restoreGState()
        }

        // 클립 전체 경로 중 창 둘레에 걸치는 마디만 잇는다
        let near = box.insetBy(dx: -side, dy: -side)
        let path = NSBezierPath()
        var prev: CGPoint?
        var prevIn = false
        for p in tile.routePoints {
            let q = place(p)
            let inside = near.contains(q)
            if let prev, inside || prevIn {
                if path.isEmpty || path.currentPoint != prev { path.move(to: prev) }
                path.line(to: q)
            }
            prev = q
            prevIn = inside
        }
        if !path.isEmpty {
            path.lineWidth = 4 * s
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            blue.setStroke()
            path.stroke()
        }

        drawUserLocation(at: c, heading: sei.heading, s: s)

        // 애플 지도 표기
        let credit = "지도 © Apple"
        let ca = attrs(max(8, 11 * s), NSColor(white: 0.13, alpha: 1), weight: .medium)
        let cs = (credit as NSString).size(withAttributes: ca)
        NSColor(white: 1, alpha: 0.75).setFill()
        CGRect(x: x + side - cs.width - 8 * s, y: y + side - cs.height - 3 * s,
               width: cs.width + 8 * s, height: cs.height + 3 * s).fill()
        (credit as NSString).draw(at: CGPoint(x: x + side - cs.width - 4 * s, y: y + side - cs.height - 2 * s),
                                  withAttributes: ca)

        NSGraphicsContext.restoreGraphicsState()
    }

    /// 지금 자리와 바라보는 쪽: 가는 쪽을 가리키는 흰 테두리 파란 삼각형 하나.
    /// 삼각형의 무게중심이 지금 자리에 오도록 놓는다.
    /// 지도가 정지 그림(스냅샷)이라 MapKit 의 내 위치 뷰를 얹을 수 없어서 직접 그린다.
    private static func drawUserLocation(at c: CGPoint, heading: Double, s: Double) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }

        // 방위는 북쪽부터 시계 방향, 그림 좌표는 y 가 아래로
        let a = (heading - 90) * .pi / 180
        func at(_ ahead: Double, _ side: Double) -> CGPoint {   // 앞쪽으로 ahead, 옆으로 side
            CGPoint(x: c.x + cos(a) * ahead - sin(a) * side, y: c.y + sin(a) * ahead + cos(a) * side)
        }
        // 꼭짓점: 앞 (20, 0), 뒤 (-10, ±9) → 무게중심이 (0, 0). 길쭉해야 앞뒤가 한눈에 보인다.
        let arrow = CGMutablePath()
        arrow.move(to: at(20 * s, 0))
        arrow.addLine(to: at(-10 * s, 9 * s))
        arrow.addLine(to: at(-10 * s, -9 * s))
        arrow.closeSubpath()

        cg.saveGState()
        cg.setShadow(offset: .zero, blur: 5 * s, color: NSColor(white: 0, alpha: 0.45).cgColor)
        cg.addPath(arrow)
        cg.setFillColor(blue.cgColor)
        cg.setStrokeColor(NSColor.white.cgColor)
        cg.setLineWidth(3 * s)
        cg.setLineJoin(.round)
        cg.drawPath(using: .fillStroke)
        cg.restoreGState()
    }

    // MARK: 번호판

    /// 오른쪽 위 패널: 번호와, 읽어 낸 자리를 크게 키운 그림 한 장.
    /// 영상 가운데(차가 있는 자리)에는 아무것도 그리지 않는다 — 화면을 가리지 않기 위해서다.
    private static func drawPlate(_ plate: PlateOverlay, width: Double, height: Double,
                                  frameScale: Double, scale: Double) {
        let s = frameScale * scale
        let pad = 24 * frameScale
        let inset = 8 * s

        let title = plate.text.isEmpty ? "번호 미입력" : plate.text
        let fontSize = max(16, 30 * s)
        let ta = attrs(fontSize, .white)
        let th = fontSize * 1.2

        let w = 300.0 * s
        let slotW = w - inset * 2
        let slotH = plate.crop.map {
            min(96 * s, slotW * $0.size.height / max(1, $0.size.width))
        } ?? 0
        let x = width - pad - w
        let h = inset + th + (plate.crop == nil ? 0 : 4 * s + slotH) + inset

        let panel = NSBezierPath(roundedRect: CGRect(x: x, y: pad, width: w, height: h),
                                 xRadius: 8 * s, yRadius: 8 * s)
        NSColor(white: 0, alpha: 0.7).setFill()
        panel.fill()
        panel.lineWidth = 2 * s
        amber.setStroke()
        panel.stroke()

        let tw = (title as NSString).size(withAttributes: ta).width
        (title as NSString).draw(at: CGPoint(x: x + (w - tw) / 2, y: pad + inset),
                                 withAttributes: ta)

        guard let crop = plate.crop else { return }
        let size = crop.size
        let k = min(slotW / size.width, slotH / size.height)
        let iw = size.width * k, ih = size.height * k
        drawImage(crop, in: CGRect(x: x + inset + (slotW - iw) / 2,
                                   y: pad + inset + th + 4 * s + (slotH - ih) / 2,
                                   width: iw, height: ih))
    }
}
