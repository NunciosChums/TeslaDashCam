// 위쪽 가운데의 주행 정보 패널. 테슬라 차량(과 앱)의 대시캠 뷰어가 영상 위에 띄우는 것과
// 같은 짜임이다 (2025 홀리데이 업데이트):
//
//   ┌──────────────────────────────┐
//   │ (D)          37          (◎) │   기어            핸들 (돌린 만큼 돈다)
//   │      ◀              ▶        │   방향지시등 (켜지면 초록)
//   │ (브)         km/h        (가) │   브레이크 (밟으면 빨강)   가속 페달 (밟은 만큼 차오른다)
//   ├──────────────────────────────┤
//   │          오토스티어           │   오토파일럿 상태 (켜져 있을 때만)
//   └──────────────────────────────┘
//
// 차량 화면은 깜빡이를 깜빡이지 않고 켜진 동안 계속 초록으로 보여 준다. 여기서도 그렇게 한다 —
// 정지 화면 한 장만 떼어 봐도 깜빡이를 켰는지 알 수 있어야 하기 때문이다.
// (SEI 의 값도 램프가 아니라 레버 상태라서 켜진 동안 줄곧 참이다.)
//
// 모든 길이는 1920 폭 영상을 기준으로 한 값에 `u` 를 곱해 쓴다. 좌표는 왼쪽 위가 (0, 0).

import AppKit

extension Overlay {
    static let signalGreen = NSColor(srgbRed: 0.18, green: 0.78, blue: 0.33, alpha: 1)
    static let brakeRed = NSColor(srgbRed: 0.91, green: 0.13, blue: 0.15, alpha: 1)
    static let gearBlue = NSColor(srgbRed: 0.24, green: 0.52, blue: 1, alpha: 1)

    private static let hudWidth = 400.0
    private static let hudBody = 116.0
    private static let hudStrip = 40.0

    /// 패널 크기. 다른 것과 겹치는지 따질 때 쓴다.
    static func driveSize(_ sei: SeiFrame, frameScale: Double, scale: Double) -> CGSize {
        let u = frameScale * scale
        return CGSize(width: hudWidth * u,
                      height: (hudBody + (sei.autopilotLabel == nil ? 0 : hudStrip)) * u)
    }

    static func drawDrive(_ sei: SeiFrame, width: Double, frameScale: Double, scale: Double) {
        let u = frameScale * scale
        let size = driveSize(sei, frameScale: frameScale, scale: scale)
        let x0 = (width - size.width) / 2, y0 = 24 * frameScale
        let panelRect = CGRect(x: x0, y: y0, width: size.width, height: size.height)

        NSGraphicsContext.saveGraphicsState()
        let panel = NSBezierPath(roundedRect: panelRect, xRadius: 16 * u, yRadius: 16 * u)
        NSColor(white: 0.11, alpha: 0.82).setFill()
        panel.fill()
        panel.addClip()

        // 오토파일럿 띠 — 패널보다 한 단 어둡게
        if let ap = sei.autopilotLabel {
            NSColor(white: 0, alpha: 0.35).setFill()
            CGRect(x: x0, y: y0 + hudBody * u, width: size.width, height: hudStrip * u).fill()
            centered(ap, cx: x0 + size.width / 2, cy: y0 + (hudBody + hudStrip / 2) * u,
                     attrs: attrs(24 * u, gearBlue, weight: .bold))
        }
        NSGraphicsContext.restoreGraphicsState()

        let left = x0 + 46 * u, right = x0 + size.width - 46 * u
        let top = y0 + 34 * u, bottom = y0 + 84 * u
        let mid = x0 + size.width / 2

        // 속도와 단위
        centered("\(Int((abs(Double(sei.speedMps)) * 3.6).rounded()))", cx: mid, cy: y0 + 46 * u,
                 attrs: attrs(62 * u, .white, weight: .medium))
        centered("km/h", cx: mid, cy: y0 + 96 * u,
                 attrs: attrs(20 * u, NSColor(white: 1, alpha: 0.65), weight: .semibold))

        // 깜빡이
        drawArrow(pointingLeft: true, cx: x0 + 118 * u, cy: y0 + 58 * u, u: u, on: sei.blinkerLeft)
        drawArrow(pointingLeft: false, cx: x0 + size.width - 118 * u, cy: y0 + 58 * u, u: u, on: sei.blinkerRight)

        // 왼쪽: 기어, 브레이크
        badge(cx: left, cy: top, u: u, fill: NSColor(white: 1, alpha: 0.14))
        centered(sei.gearLabel, cx: left, cy: top,
                 attrs: attrs(26 * u, sei.gearLabel == "D" ? gearBlue : .white, weight: .bold))

        badge(cx: left, cy: bottom, u: u, fill: sei.brake ? brakeRed : NSColor(white: 1, alpha: 0.14))
        drawBrakePedal(cx: left, cy: bottom, u: u,
                       color: sei.brake ? .white : NSColor(white: 1, alpha: 0.8))

        // 오른쪽: 핸들, 가속 페달
        badge(cx: right, cy: top, u: u, fill: NSColor(white: 1, alpha: 0.14))
        drawWheel(cx: right, cy: top, u: u, degrees: Double(sei.steeringAngle))

        badge(cx: right, cy: bottom, u: u, fill: NSColor(white: 1, alpha: 0.14))
        drawAccelerator(cx: right, cy: bottom, u: u, level: sei.acceleratorFraction)
    }

    // MARK: 조각

    private static func centered(_ text: String, cx: Double, cy: Double,
                                 attrs a: [NSAttributedString.Key: Any]) {
        let t = text as NSString
        let sz = t.size(withAttributes: a)
        t.draw(at: CGPoint(x: cx - sz.width / 2, y: cy - sz.height / 2), withAttributes: a)
    }

    private static func badge(cx: Double, cy: Double, u: Double, fill: NSColor) {
        let r = 22 * u
        fill.setFill()
        NSBezierPath(ovalIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)).fill()
    }

    /// 꼬리가 짧은 굵은 화살표. 꺼져 있으면 흐린 회색으로 자리만 남긴다.
    private static func drawArrow(pointingLeft: Bool, cx: Double, cy: Double, u: Double, on: Bool) {
        let k = pointingLeft ? 1.0 : -1.0
        let pts: [(Double, Double)] = [(-14, 0), (0, -13), (0, -6), (13, -6), (13, 6), (0, 6), (0, 13)]
        let path = NSBezierPath()
        for (i, p) in pts.enumerated() {
            let q = CGPoint(x: cx + p.0 * k * u, y: cy + p.1 * u)
            if i == 0 { path.move(to: q) } else { path.line(to: q) }
        }
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 2.5 * u
        let color = on ? signalGreen : NSColor(white: 1, alpha: 0.18)
        color.setFill()
        color.setStroke()
        path.fill()
        path.stroke()
    }

    /// 넓은 발판과 위로 뻗은 팔.
    private static func drawBrakePedal(cx: Double, cy: Double, u: Double, color: NSColor) {
        color.setFill()
        color.setStroke()
        let pad = NSBezierPath()
        pad.move(to: CGPoint(x: cx - 11 * u, y: cy - 1 * u))
        pad.line(to: CGPoint(x: cx + 11 * u, y: cy - 1 * u))
        pad.line(to: CGPoint(x: cx + 8 * u, y: cy + 10 * u))
        pad.line(to: CGPoint(x: cx - 8 * u, y: cy + 10 * u))
        pad.close()
        pad.lineJoinStyle = .round
        pad.lineWidth = 3 * u
        pad.fill()
        pad.stroke()

        let arm = NSBezierPath()
        arm.move(to: CGPoint(x: cx + 4 * u, y: cy - 2 * u))
        arm.line(to: CGPoint(x: cx + 10 * u, y: cy - 13 * u))
        arm.lineWidth = 3 * u
        arm.lineCapStyle = .round
        arm.stroke()
    }

    /// 세로로 긴 페달. 밟은 만큼 아래부터 하얗게 차오르고, 둘레의 초록 고리도 그만큼 돈다.
    private static func drawAccelerator(cx: Double, cy: Double, u: Double, level: Double) {
        let rect = CGRect(x: cx - 6 * u, y: cy - 13 * u, width: 12 * u, height: 26 * u)
        let pedal = NSBezierPath(roundedRect: rect, xRadius: 4 * u, yRadius: 4 * u)
        NSColor(white: 1, alpha: 0.35).setFill()
        pedal.fill()

        if level > 0 {
            NSGraphicsContext.saveGraphicsState()
            pedal.addClip()
            NSColor.white.setFill()
            CGRect(x: rect.minX, y: rect.maxY - rect.height * level,
                   width: rect.width, height: rect.height * level).fill()
            NSGraphicsContext.restoreGraphicsState()

            // 12시에서 시계 방향으로. 뒤집힌 문맥이라 clockwise: false 가 화면에서 시계 방향이다.
            let ring = NSBezierPath()
            ring.appendArc(withCenter: CGPoint(x: cx, y: cy), radius: 20 * u,
                           startAngle: -90, endAngle: -90 + 360 * level, clockwise: false)
            ring.lineWidth = 3.5 * u
            ring.lineCapStyle = .round
            signalGreen.setStroke()
            ring.stroke()
        }

        NSColor(white: 1, alpha: 0.85).setStroke()
        pedal.lineWidth = 1.5 * u
        pedal.stroke()
    }

    /// 핸들 그림을 실제로 돌린 각도만큼 돌린다. 음수가 왼쪽(화면에서 반시계).
    private static func drawWheel(cx: Double, cy: Double, u: Double, degrees: Double) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        cg.translateBy(x: cx, y: cy)
        cg.rotate(by: degrees * .pi / 180)          // y 가 아래로 가므로 양수가 화면에서 시계 방향

        let r = 13 * u, hub = 4 * u
        NSColor(white: 1, alpha: 0.9).setStroke()
        NSColor(white: 1, alpha: 0.9).setFill()
        let ring = NSBezierPath(ovalIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        ring.lineWidth = 3 * u
        ring.stroke()

        let spokes = NSBezierPath()
        spokes.move(to: CGPoint(x: -r, y: 1 * u)); spokes.line(to: CGPoint(x: r, y: 1 * u))
        spokes.move(to: CGPoint(x: 0, y: 1 * u)); spokes.line(to: CGPoint(x: 0, y: r))
        spokes.lineWidth = 3 * u
        spokes.stroke()
        NSBezierPath(ovalIn: CGRect(x: -hub, y: 1 * u - hub, width: hub * 2, height: hub * 2)).fill()
        cg.restoreGState()
    }
}
