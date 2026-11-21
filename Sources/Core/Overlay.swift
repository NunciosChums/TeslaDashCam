// 영상에 입히는 것들. 미리보기(영상 위에 겹친 뷰)와 내보내기(비트맵)가 같은 함수를 부르므로
// 화면에서 본 그대로 저장된다.
//
// 기본 크기에서는 모든 것이 화면 위쪽 15 % / 아래쪽 35 % 안에 머문다.
// 다른 차의 번호판이 있는 가운데는 가리지 않는다.
//
// 좌표계는 왼쪽 위가 (0, 0) 이고 y 는 아래로 간다(웹 canvas 와 같게). 부르는 쪽이
// 뒤집힌 NSGraphicsContext 를 깔아 두어야 한다 — `Overlay.render` 가 그 일을 해 준다.

import AppKit

// MARK: - 설정

struct OverlayOptions: Codable, Equatable, Sendable {
    var timestamp = true
    var speed = true
    var map = true
    var location = true
    var plate = true
    var textScale = 1.0
    var mapScale = 1.0
    var plateScale = 1.0

    private static let key = "dashcam.overlay"

    static func load() -> OverlayOptions {
        guard let data = UserDefaults.standard.data(forKey: key),
              let o = try? JSONDecoder().decode(OverlayOptions.self, from: data) else { return OverlayOptions() }
        return o
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    /// 켜고 끄는 다섯 가지. UI 가 이 목록으로 단추를 만든다.
    enum Toggle: String, CaseIterable, Identifiable {
        case timestamp, speed, map, location, plate
        var id: String { rawValue }
        var label: String {
            switch self {
            case .timestamp: return "시각"
            case .speed: return "속도"
            case .map: return "지도"
            case .location: return "위치"
            case .plate: return "번호판"
            }
        }
    }

    subscript(toggle: Toggle) -> Bool {
        get {
            switch toggle {
            case .timestamp: return timestamp
            case .speed: return speed
            case .map: return map
            case .location: return location
            case .plate: return plate
            }
        }
        set {
            switch toggle {
            case .timestamp: timestamp = newValue
            case .speed: speed = newValue
            case .map: map = newValue
            case .location: location = newValue
            case .plate: plate = newValue
            }
        }
    }

    enum Scale: String, CaseIterable, Identifiable {
        case text, map, plate
        var id: String { rawValue }
        var label: String {
            switch self {
            case .text: return "글자"
            case .map: return "지도"
            case .plate: return "번호판"
            }
        }
    }

    subscript(scale: Scale) -> Double {
        get {
            switch scale {
            case .text: return textScale
            case .map: return mapScale
            case .plate: return plateScale
            }
        }
        set {
            switch scale {
            case .text: textScale = newValue
            case .map: mapScale = newValue
            case .plate: plateScale = newValue
            }
        }
    }
}

// MARK: - 그릴 내용

/// 고른 차에 대해 오버레이가 보여 줄 것.
struct PlateOverlay {
    var text: String
    /// 여러 프레임을 겹쳐 또렷하게 만든 확대 그림
    var crop: NSImage?
    /// 지금 프레임에서 바로 떠 온 확대 그림
    var live: NSImage?
    /// 화면 비율로 나타낸 번호판 자리 (0…1)
    var box: CGRect?
}

struct OverlayState {
    var wallTime: Date?
    var sei: SeiFrame?
    var options: OverlayOptions
    var map: MapBackdrop?
    var address: String?
    var note: String = ""
    var plate: PlateOverlay?
}

// MARK: - 그리기

enum Overlay {
    static let amber = NSColor(srgbRed: 1, green: 0.839, blue: 0.039, alpha: 1)
    static let blue = NSColor(srgbRed: 0.039, green: 0.518, blue: 1, alpha: 1)

    private static func attrs(_ size: Double, _ color: NSColor,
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
        if o.speed, let sei = state.sei {
            label(speedText(sei.speedMps), x: pad, y: y, s: ts)
        }

        var mapLeft = width - pad
        if o.map, let map = state.map, let sei = state.sei, sei.hasLocation {
            let side = min(340 * s * o.mapScale, height - 48 * s)
            drawMap(map, sei: sei, x: width - pad - side, y: height - pad - side, side: side, s: s)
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

    private static func drawMap(_ map: MapBackdrop, sei: SeiFrame,
                                x: Double, y: Double, side: Double, s: Double) {
        let k = side / map.side
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: x + p.x * k, y: y + p.y * k) }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: side, height: side),
                     xRadius: 12 * s, yRadius: 12 * s).addClip()
        map.image.draw(in: CGRect(x: x, y: y, width: side, height: side),
                       from: .zero, operation: .sourceOver, fraction: 0.92)

        if map.routePoints.count > 1 {
            let path = NSBezierPath()
            for (i, p) in map.routePoints.enumerated() {
                let q = place(p)
                if i == 0 { path.move(to: q) } else { path.line(to: q) }
            }
            path.lineWidth = 4 * s
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            blue.setStroke()
            path.stroke()
        }

        // 지금 자리와 바라보는 쪽 (방위는 북쪽부터 시계 방향)
        let c = place(map.project(sei.latitude, sei.longitude))
        let r = 9 * s, a = (sei.heading - 90) * .pi / 180
        let wedge = NSBezierPath()
        wedge.move(to: CGPoint(x: c.x + cos(a) * r * 2.4, y: c.y + sin(a) * r * 2.4))
        wedge.line(to: CGPoint(x: c.x + cos(a + 2.4) * r * 1.1, y: c.y + sin(a + 2.4) * r * 1.1))
        wedge.line(to: CGPoint(x: c.x + cos(a - 2.4) * r * 1.1, y: c.y + sin(a - 2.4) * r * 1.1))
        wedge.close()
        NSColor.white.setFill()
        wedge.fill()

        let dot = NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        blue.setFill()
        dot.fill()
        dot.lineWidth = 3 * s
        NSColor.white.setStroke()
        dot.stroke()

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

    // MARK: 번호판

    /// 오른쪽 위 패널(번호 + 보정한 확대 그림 + 지금 프레임의 확대 그림)과 차를 두른 모서리 표시.
    private static func drawPlate(_ plate: PlateOverlay, width: Double, height: Double,
                                  frameScale: Double, scale: Double) {
        let s = frameScale * scale
        let pad = 24 * frameScale
        let inset = 8 * s

        var crops: [(image: NSImage, name: String)] = []
        if let c = plate.crop { crops.append((c, "확대 보정")) }
        if let l = plate.live { crops.append((l, "실시간")) }

        let title = plate.text.isEmpty ? "번호 미입력" : plate.text
        let fontSize = max(16, 30 * s)
        let ta = attrs(fontSize, .white)
        let th = fontSize * 1.2

        let w = (crops.count == 2 ? 396.0 : 280.0) * s
        let slotW = crops.isEmpty ? 0 : (w - inset * Double(crops.count + 1)) / Double(crops.count)
        let slotH = crops.isEmpty ? 0
            : min(70 * s, slotW * crops[0].image.size.height / max(1, crops[0].image.size.width))
        let x = width - pad - w
        let h = inset + th + (crops.isEmpty ? 0 : 4 * s + slotH) + inset

        let panel = NSBezierPath(roundedRect: CGRect(x: x, y: pad, width: w, height: h),
                                 xRadius: 8 * s, yRadius: 8 * s)
        NSColor(white: 0, alpha: 0.7).setFill()
        panel.fill()
        panel.lineWidth = 2 * s
        amber.setStroke()
        panel.stroke()

        let tw = (title as NSString).size(withAttributes: ta).width
        (title as NSString).draw(at: CGPoint(x: x + (w - tw) / 2, y: pad + inset + (th - fontSize * 1.2) / 2),
                                 withAttributes: ta)

        for (i, crop) in crops.enumerated() {
            let sx = x + inset + (slotW + inset) * Double(i)
            let sy = pad + inset + th + 4 * s
            let size = crop.image.size
            let k = min(slotW / size.width, slotH / size.height)
            let iw = size.width * k, ih = size.height * k
            crop.image.draw(in: CGRect(x: sx + (slotW - iw) / 2, y: sy + (slotH - ih) / 2, width: iw, height: ih))
            if crops.count == 2 {
                let na = attrs(max(8, 13 * s), .white, weight: .semibold)
                let ns = (crop.name as NSString).size(withAttributes: na)
                NSColor(white: 0, alpha: 0.6).setFill()
                CGRect(x: sx, y: sy + slotH - ns.height - 2 * s,
                       width: ns.width + 6 * s, height: ns.height + 2 * s).fill()
                (crop.name as NSString).draw(at: CGPoint(x: sx + 3 * s, y: sy + slotH - ns.height - 2 * s),
                                             withAttributes: na)
            }
        }

        guard let box = plate.box else { return }
        // 번호판 자리로 어림한 차 바깥선 (너비 ≈ 번호판 3.8배, 지붕 ≈ 1.7배 위, 바퀴 ≈ 1.5배 아래)
        let pw = box.width * width
        let cx = (box.minX + box.width / 2) * width
        let cy = (box.minY + box.height / 2) * height
        let l = max(2, cx - 1.9 * pw), r = min(width - 2, cx + 1.9 * pw)
        let t = max(2, cy - 1.7 * pw), b = min(height - 2, cy + 1.5 * pw)
        guard r - l >= 8 * frameScale else { return }
        let arm = min(r - l, b - t) * 0.22

        let brackets = NSBezierPath()
        for (px, dx) in [(l, 1.0), (r, -1.0)] {
            for (py, dy) in [(t, 1.0), (b, -1.0)] {
                brackets.move(to: CGPoint(x: px + dx * arm, y: py))
                brackets.line(to: CGPoint(x: px, y: py))
                brackets.line(to: CGPoint(x: px, y: py + dy * arm))
            }
        }
        brackets.lineWidth = max(2, 4 * frameScale)
        brackets.lineCapStyle = .round
        brackets.lineJoinStyle = .round
        amber.setStroke()
        brackets.stroke()
    }
}
