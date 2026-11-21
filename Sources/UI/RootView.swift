// 창 전체 짜임: 왼쪽에 클립 목록, 오른쪽에 플레이어.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @ObservedObject var model: AppModel
    @Local private var dropping = false

    var body: some View {
        NavigationSplitView {
            ClipList(model: model)
                .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
        } detail: {
            if let player = model.player {
                PlayerView(model: player)
                    .id(player.clip.id)
            } else {
                EmptyState(model: model)
            }
        }
        .navigationTitle(model.player.map { stamp($0.clip.start) } ?? "테슬라 대시캠")
        .navigationSubtitle(model.player?.clip.subtitle ?? "")
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { await model.open(await urls(from: providers)) }
            return true
        }
        .sheet(isPresented: $model.showsShortcuts) { ShortcutsView() }
    }

    private func urls(from providers: [NSItemProvider]) async -> [URL] {
        var out: [URL] = []
        for p in providers {
            guard let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) else { continue }
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                out.append(url)
            } else if let url = item as? URL {
                out.append(url)
            }
        }
        return out
    }
}

// MARK: - 클립 목록

struct ClipList: View {
    @ObservedObject var model: AppModel
    @Local private var hovered: Clip.ID?

    private var selection: Binding<Clip.ID?> {
        Binding(get: { model.selection },
                set: { id in Task { await model.select(id) } })
    }

    var body: some View {
        List(selection: selection) {
            if !model.notes.isEmpty {
                Section {
                    ForEach(model.notes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            ForEach(model.sortedClips) { clip in
                ClipRow(clip: clip,
                        showsRemove: hovered == clip.id || model.selection == clip.id,
                        remove: { Task { await model.remove(clip.id) } })
                    .tag(clip.id)
                    .onHover { inside in
                        if inside { hovered = clip.id }
                        else if hovered == clip.id { hovered = nil }
                    }
                    .contextMenu {
                        Button("목록에서 제거") { Task { await model.remove(clip.id) } }
                    }
            }
            if model.removedCount > 0 {
                Text("목록에서 뺀 클립 \(model.removedCount)개 — 폴더를 다시 열면 돌아옵니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.isScanning {
                ProgressView("읽는 중…").controlSize(.small)
            } else if model.library.clips.isEmpty && model.notes.isEmpty {
                ContentUnavailableView("클립 없음", systemImage: "film.stack",
                                       description: Text(model.removedCount > 0
                                                         ? "폴더를 다시 열면 돌아옵니다."
                                                         : "TeslaCam 폴더를 여세요."))
            }
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("순서", selection: $model.oldestFirst) {
                        Text("오래된 것부터").tag(true)
                        Text("최신 것부터").tag(false)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("순서", systemImage: "arrow.up.arrow.down")
                }
                .help("목록 순서")
            }
            ToolbarItem {
                Button { model.pickFolder() } label: {
                    Label("폴더 열기", systemImage: "folder")
                }
                .help("TeslaCam 폴더 열기 (⌘O)")
            }
        }
    }
}

struct ClipRow: View {
    let clip: Clip
    var showsRemove = false
    var remove: () -> Void = {}

    private var icon: String {
        switch clip.kind {
        case .saved: return "bookmark.fill"
        case .sentry: return "eye.fill"
        case .recent: return "clock"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .foregroundStyle(clip.kind == .recent ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: 16)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(stamp(clip.start).prefix(16))
                    .font(.system(.body, design: .default).monospacedDigit())
                Text(clip.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let ev = clip.event?.timestamp {
                    Text(([String(stamp(ev).suffix(8)), clip.event?.reasonLabel].compactMap { $0 }).joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            // 목록에서만 뺀다. 영상 파일은 그대로 둔다.
            Button(action: remove) {
                Image(systemName: "trash")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(showsRemove ? 1 : 0)
            .help("목록에서 제거 (영상 파일은 지우지 않습니다)")
            .padding(.top, 1)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 빈 화면

struct EmptyState: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "car.side.rear.and.exclamationmark.and.car.side.front")
                .font(.system(size: 46))
                .foregroundStyle(.tertiary)
            VStack(spacing: 6) {
                Text("TeslaCam 폴더나 영상을 여세요")
                    .font(.title3.weight(.semibold))
                Text("창 안으로 끌어다 놓아도 됩니다. 영상은 이 Mac 밖으로 나가지 않습니다.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("폴더 열기…") { model.pickFolder() }
                    .keyboardShortcut("o")
                Button("파일 열기…") { model.pickFiles() }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

// MARK: - 단축키 도움말

struct ShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    private let rows: [(String, String)] = [
        ("Space", "재생 · 정지"),
        ("← / →", "한 프레임 뒤 · 앞"),
        ("⇧← / ⇧→", "5초 뒤 · 앞"),
        ("I / O", "구간 시작 · 끝 지점"),
        ("E", "이벤트로 이동"),
        ("⌘1 … ⌘6", "카메라 바꾸기"),
        ("⌘S", "영상 저장"),
        ("⇧⌘S", "정지 화면 저장"),
        ("⌘R", "원본을 Finder 에서 보기"),
        ("⌘O", "폴더 열기"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("단축키").font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                ForEach(rows, id: \.0) { key, what in
                    GridRow {
                        Text(key)
                            .font(.system(.body, design: .monospaced))
                            .gridColumnAlignment(.trailing)
                        Text(what).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}
