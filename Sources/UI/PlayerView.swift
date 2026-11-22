// 플레이어 화면: 왼쪽에 영상과 조종 막대, 오른쪽에 설정과 저장.

import AVFoundation
import AppKit
import SwiftUI

struct PlayerView: View {
    @ObservedObject var model: PlayerModel
    @Local private var keyMonitor: Any?

    private var aspect: CGFloat {
        guard let size = model.comp?.size, size.height > 0 else { return 1.544 }
        return size.width / size.height
    }

    var body: some View {
        HStack(spacing: 0) {
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            SidePanel(model: model)
                .frame(width: 348)
        }
        .background(.background)
        .onAppear(perform: watchKeys)
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    // MARK: 영상 쪽

    private var stage: some View {
        VStack(spacing: 10) {
            if model.clip.cameras.count > 1 {
                Picker("", selection: Binding(get: { model.camera },
                                              set: { model.select(camera: $0) })) {
                    ForEach(model.clip.cameras, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 520)
                .padding(.top, 10)
            }

            ZStack {
                if let comp = model.comp {
                    VideoStage(player: model.player, state: model.overlayState, videoSize: comp.size,
                               selecting: model.selectingPlate,
                               onSelect: { model.readPlate(region: $0) })
                        .aspectRatio(aspect, contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.black)
                        .aspectRatio(aspect, contentMode: .fit)
                        .overlay {
                            if model.isLoading {
                                ProgressView()
                            } else if let error = model.loadError {
                                Text(error).foregroundStyle(.secondary)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let comp = model.comp {
                controls(comp)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private func controls(_ comp: Composition) -> some View {
        VStack(spacing: 7) {
            if !comp.timeline.skipped.isEmpty {
                Label("\(comp.timeline.skipped.count)개 파일을 읽지 못해 건너뛰었습니다",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Scrubber(duration: comp.timeline.duration,
                     position: model.position,
                     rangeA: model.rangeA, rangeB: model.rangeB,
                     eventTime: model.eventTime,
                     onScrub: { model.isScrubbing = $0 }) { t in
                Task { await model.seek(to: t) }
            }

            HStack {
                Text(clock(model.position))
                Spacer()
                Text("구간 \(clock(model.rangeA))–\(clock(model.rangeB)) · \(Int(model.rangeLength.rounded()))초")
                Spacer()
                Text(clock(comp.timeline.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            if let ev = model.eventTime {
                HStack(spacing: 8) {
                    Image(systemName: "triangle.fill").font(.system(size: 8)).foregroundStyle(.red)
                    Text(([
                        "이벤트 " + String(stamp(comp.timeline.wallTime(ev)).suffix(8)),
                        model.clip.event?.reasonLabel,
                    ].compactMap { $0 }).joined(separator: " · "))
                        .font(.caption)
                    Button("이동") { model.goToEvent() }
                        .buttonStyle(.link)
                        .font(.caption)
                    Spacer()
                }
            }

            HStack(spacing: 14) {
                Spacer()
                Button { model.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                    .help("이전 프레임 (←)")
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 22)
                }
                .help("재생 · 정지 (Space)")
                Button { model.step(1) } label: { Image(systemName: "forward.frame.fill") }
                    .help("다음 프레임 (→)")
                Spacer()
            }
            .controlSize(.large)
            .buttonStyle(.bordered)
            .padding(.top, 2)
        }
    }

    // MARK: 맨 키 (입력란에 있을 때는 넘긴다)

    private func watchKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if NSApp.keyWindow?.firstResponder is NSText { return event }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            let shift = event.modifierFlags.contains(.shift)

            switch event.keyCode {
            case 49: model.togglePlay()                                   // Space
            case 123: shift ? model.skip(-5) : model.step(-1)             // ←
            case 124: shift ? model.skip(5) : model.step(1)               // →
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "i": model.markStart()
                case "o": model.markEnd()
                case "e": model.goToEvent()
                default: return event
                }
            }
            return nil
        }
    }
}

// MARK: - 시간 막대

struct Scrubber: View {
    let duration: Double
    let position: Double
    let rangeA: Double
    let rangeB: Double
    let eventTime: Double?
    /// 끌기 시작(true)과 끝(false)
    let onScrub: (Bool) -> Void
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x = { (t: Double) in duration > 0 ? CGFloat(t / duration) * w : 0 }
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 8)
                Capsule().fill(Color.accentColor.opacity(0.55))
                    .frame(width: max(0, x(rangeB) - x(rangeA)), height: 8)
                    .offset(x: x(rangeA))
                if let ev = eventTime {
                    RoundedRectangle(cornerRadius: 1).fill(.red)
                        .frame(width: 4, height: 18)
                        .offset(x: x(ev) - 2)
                }
                RoundedRectangle(cornerRadius: 1.5).fill(.white)
                    .frame(width: 3, height: 24)
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .offset(x: x(position) - 1.5)
            }
            .frame(width: w, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard w > 0 else { return }
                    onScrub(true)
                    onSeek(min(max(0, v.location.x / w), 1) * duration)
                }
                .onEnded { _ in onScrub(false) })
        }
        .frame(height: 26)
    }
}
