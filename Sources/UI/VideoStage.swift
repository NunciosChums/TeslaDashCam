// 영상과 그 위에 겹친 오버레이.
//
// AVPlayerLayer 는 CALayer 라서 그 위에 직접 그릴 수 없다. 그래서 재생 레이어를 가진 뷰와
// 오버레이를 그리는 뷰를 위아래로 두고, 오버레이 뷰가 Overlay.render 를 그대로 부른다.
// 내보내기와 같은 함수이므로 화면에서 본 그대로 저장된다.

import AVFoundation
import AppKit
import SwiftUI

struct VideoStage: NSViewRepresentable {
    let player: AVPlayer
    let state: OverlayState
    let videoSize: CGSize
    /// 번호판을 읽을 차를 끌어서 고르는 중인지
    var selecting = false
    /// 고른 자리 (화면 비율 0…1)
    var onSelect: ((CGRect) -> Void)?

    func makeNSView(context: Context) -> StageView { StageView() }

    func updateNSView(_ view: StageView, context: Context) {
        view.attach(player)
        view.selecting = selecting
        view.onSelect = onSelect
        view.update(state: state, videoSize: videoSize)
    }
}

final class StageView: NSView {
    private let video = PlayerLayerView()
    private let overlay = OverlayView()

    var selecting: Bool {
        get { overlay.selecting }
        set { overlay.selecting = newValue }
    }
    var onSelect: ((CGRect) -> Void)? {
        get { overlay.onSelect }
        set { overlay.onSelect = newValue }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        for sub in [video, overlay] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
            NSLayoutConstraint.activate([
                sub.leadingAnchor.constraint(equalTo: leadingAnchor),
                sub.trailingAnchor.constraint(equalTo: trailingAnchor),
                sub.topAnchor.constraint(equalTo: topAnchor),
                sub.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func attach(_ player: AVPlayer) {
        if video.playerLayer.player !== player { video.playerLayer.player = player }
    }

    func update(state: OverlayState, videoSize: CGSize) {
        overlay.state = state
        overlay.videoSize = videoSize
        overlay.needsDisplay = true
    }
}

/// 백킹 레이어가 AVPlayerLayer 인 뷰.
final class PlayerLayerView: NSView {
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override func makeBackingLayer() -> CALayer {
        let l = AVPlayerLayer()
        l.videoGravity = .resizeAspect
        return l
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// 오버레이를 그리고, 번호판 고르기 드래그를 받는 뷰.
final class OverlayView: NSView {
    var state: OverlayState?
    var videoSize: CGSize = .zero
    var selecting = false { didSet { window?.invalidateCursorRects(for: self) } }
    var onSelect: ((CGRect) -> Void)?

    private var dragStart: CGPoint?
    private var dragNow: CGPoint?

    /// 영상이 실제로 그려지는 네모. AVPlayerLayer 의 resizeAspect 와 같은 셈을 한다.
    private var videoRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return bounds }
        let k = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let w = videoSize.width * k, h = videoSize.height * k
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let state, videoSize.width > 0,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = videoRect
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / videoSize.width, y: rect.height / videoSize.height)
        Overlay.render(state, size: videoSize, in: ctx)
        ctx.restoreGState()

        // 끌고 있는 네모
        if let a = dragStart, let b = dragNow {
            let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            Overlay.amber.withAlphaComponent(0.12).setFill()
            box.fill()
            Overlay.amber.setStroke()
            let path = NSBezierPath(rect: box)
            path.lineWidth = 2
            path.stroke()
        }
    }

    // MARK: 차 고르기

    override func resetCursorRects() {
        if selecting { addCursorRect(bounds, cursor: .crosshair) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        selecting ? super.hitTest(point) : nil      // 고르는 중이 아니면 클릭을 통과시킨다
    }

    override func mouseDown(with event: NSEvent) {
        guard selecting else { return }
        dragStart = convert(event.locationInWindow, from: nil)
        dragNow = dragStart
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragNow = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; dragNow = nil; needsDisplay = true }
        guard let a = dragStart, let b = dragNow else { return }
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return }
        func unit(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, (p.x - rect.minX) / rect.width)),
                    // 영상 좌표는 위가 0 이므로 뒤집는다
                    y: min(1, max(0, 1 - (p.y - rect.minY) / rect.height)))
        }
        let p = unit(a), q = unit(b)
        let box = CGRect(x: min(p.x, q.x), y: min(p.y, q.y),
                         width: abs(p.x - q.x), height: abs(p.y - q.y))
        guard box.width > 0.02, box.height > 0.02 else { return }
        onSelect?(box)
    }
}
