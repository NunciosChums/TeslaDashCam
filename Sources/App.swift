// 앱 뼈대와 메뉴 막대.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct TeslaDashCamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .frame(minWidth: 1040, minHeight: 660)
                .onAppear { delegate.model = model }
        }
        .windowToolbarStyle(.unified)
        .commands { AppCommands(model: model) }

        Settings { PreferencesView(model: model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 창이 뜨면 App 쪽에서 넣어 준다. Finder 에서 끌어다 놓은 것을 받으려면 필요하다.
    weak var model: AppModel?
    private var pending: [URL] = []

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Finder 에서 "다음으로 열기" 하거나 앱 아이콘에 끌어다 놓은 경우
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let model else { pending = urls; return }
        Task { await model.open(urls) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.checkOnLaunch()
        guard !pending.isEmpty, let model else { return }
        let urls = pending
        pending = []
        Task { await model.open(urls) }
    }
}

// MARK: - 메뉴

struct AppCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("업데이트 확인…") { Updater.shared.checkManually() }
        }

        CommandGroup(replacing: .newItem) {
            Button("폴더 열기…") { model.pickFolder() }
                .keyboardShortcut("o")
            Button("파일 열기…") { model.pickFiles() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Menu("최근 폴더") {
                if model.recentFolders.isEmpty {
                    Text("없음")
                } else {
                    ForEach(model.recentFolders, id: \.self) { url in
                        Button(url.lastPathComponent) { Task { await model.open([url]) } }
                    }
                    Divider()
                    Button("목록 지우기") { model.clearRecents() }
                }
            }
        }

        CommandGroup(after: .saveItem) {
            Button("영상 저장") { model.player?.saveVideo() }
                .keyboardShortcut("s")
                .disabled(model.player == nil || model.player?.isExporting == true)
            Button("정지 화면 저장") { model.player?.saveStill() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.player == nil)
            Divider()
            Button("Finder 에서 보기") { model.player?.revealSource() }
                .keyboardShortcut("r")
                .disabled(model.player == nil)
        }

        // 메뉴에는 ⌘ 가 붙은 것만 둔다. Space·방향키·I·O 같은 맨 키는 글자를 입력하는 중에
        // 가로채이면 안 되므로 PlayerView 가 직접(입력란에 있지 않을 때만) 받는다.
        CommandMenu("재생") {
            Button(model.player?.isPlaying == true ? "일시 정지" : "재생") { model.player?.togglePlay() }
                .keyboardShortcut("p")
                .disabled(model.player == nil)
            Divider()
            Button("한 프레임 뒤로") { model.player?.step(-1) }
                .keyboardShortcut(.leftArrow)
            Button("한 프레임 앞으로") { model.player?.step(1) }
                .keyboardShortcut(.rightArrow)
            Button("5초 뒤로") { model.player?.skip(-5) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
            Button("5초 앞으로") { model.player?.skip(5) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
            Divider()
            Button("시작 지점") { model.player?.markStart() }
                .keyboardShortcut("[")
            Button("끝 지점") { model.player?.markEnd() }
                .keyboardShortcut("]")
            // 이벤트 시각은 플레이어가 영상을 연 뒤에야 정해져서 이 메뉴가 알아채지 못한다.
            // 막아 두면 이벤트가 있어도 꺼진 채로 남으므로 늘 켜 둔다 (없으면 아무 일도 안 한다).
            Button("이벤트로 이동") { model.player?.goToEvent() }
                .keyboardShortcut("e")
                .disabled(model.player == nil)
        }

        CommandMenu("클립") {
            Button("고른 클립 이어 보기") { Task { await model.merge(model.picked) } }
                .keyboardShortcut("j")
                .disabled(model.picked.count < 2)
            Button("나누기") {
                if let id = model.player?.clip.id { Task { await model.split(id) } }
            }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(model.player?.clip.isMerged != true)
        }

        CommandMenu("카메라") {
            ForEach(model.player?.clip.cameras ?? [], id: \.self) { camera in
                Button(camera.label) { model.player?.select(camera: camera) }
                    .keyboardShortcut(KeyEquivalent(Character("\(camera.order + 1)")))
            }
        }

        CommandGroup(replacing: .help) {
            Button("단축키 도움말") { model.showsShortcuts = true }
        }
    }
}

// MARK: - 환경설정

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @AppStorage("autoCheckUpdates") private var autoCheckUpdates = true

    var body: some View {
        Form {
            Section("저장") {
                LabeledContent("저장 위치") {
                    HStack {
                        Text(model.saveFolder?.lastPathComponent ?? "다운로드 (기본)")
                            .foregroundStyle(.secondary)
                        Button("고르기…") { model.pickSaveFolder() }
                        if model.saveFolder != nil {
                            Button("지우기") { model.saveFolder = nil }
                        }
                    }
                }
                Text("파일 이름은 묻지 않고 기본 이름으로 바로 저장합니다. 같은 이름이 있으면 새 파일로 할지 대치할지만 묻습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("업데이트") {
                Toggle("열 때 새 버전 확인", isOn: $autoCheckUpdates)
                Text("새 버전이 있으면 GitHub 에서 받아 바꿔 끼우고 다시 시작할지 묻습니다. 영상이나 개인 정보는 보내지 않습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }
}
