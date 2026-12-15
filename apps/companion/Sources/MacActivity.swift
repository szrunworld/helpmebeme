#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MacActivity: NSObject, ObservableObject {
    @Published private(set) var deadline: Date?
    private var session: ActivitySession?
    private var pulse: Task<Void, Never>?
    private var status: NSStatusItem?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private weak var model: AudioJournal?

    func start(_ applications: [String: String], minutes: Int, model: AudioJournal) {
        guard !applications.isEmpty, session == nil, model.ready else { return }
        self.model = model
        session = ActivitySession(applications: applications, start: Date(), minutes: minutes)
        deadline = session?.deadline
        let workspace = NSWorkspace.shared.notificationCenter
        watch(workspace, NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            let active = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.observe(active?.bundleIdentifier)
        }
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            watch(workspace, event) { [weak self] _ in self?.stop() }
        }
        watch(.default, NSApplication.willTerminateNotification) { [weak self] _ in self?.stop() }
        let indicator = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        indicator.button?.title = "● 记录应用"
        indicator.button?.toolTip = "HelpMeBe.Me 正在记录所选应用的前台时段"
        let menu = NSMenu()
        let action = menu.addItem(withTitle: "停止记录应用", action: #selector(stop), keyEquivalent: "")
        action.target = self
        indicator.menu = menu
        status = indicator
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.session != nil else { return }
                self.observe(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
            }
        }
        observe(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name,
                       handler: @escaping @MainActor (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { handler(note) }
        }
        observers.append((center, token))
    }

    private func observe(_ id: String?, ending: Bool = false) {
        guard var state = session else { return }
        let completed = state.observe(id, at: Date(), ending: ending)
        session = state
        if state.stopped { clear() }
        if let completed {
            do { try model?.save(completed) }
            catch {
                clear()
                model?.message = "这段应用记录未能保存，已停止记录。请检查本机存储。"
            }
        }
    }

    @objc func stop() { observe(nil, ending: true) }

    private func clear() {
        session = nil
        deadline = nil
        pulse?.cancel()
        pulse = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        if let status { NSStatusBar.system.removeStatusItem(status) }
        status = nil
    }
}

struct ActivitySetup: View {
    @Environment(\.dismiss) private var dismiss
    @State private var applications = [String: String]()
    @State private var minutes = 60
    @State private var issue = ""
    let start: ([String: String], Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("记录所选应用的前台时段", systemImage: "macwindow").font(.title2)
            Text("只保存应用名称、开始时间和时长，保留 7 天。不会保存窗口标题、网页、按键或屏幕内容。")
            Text("切换到未选应用时留空。前台时长可能包含离开电脑的时间。短于 10 秒的片段不保存。")
                .foregroundStyle(.secondary)
            HStack {
                Button("选择应用…") { choose() }
                Picker("记录时长", selection: $minutes) {
                    ForEach([30, 60, 120, 240], id: \.self) { Text("\($0) 分钟").tag($0) }
                }.frame(width: 175)
            }
            if applications.isEmpty {
                Text("本次还没有选择应用。").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    ForEach(applications.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text(applications[key] ?? "")
                            Spacer()
                            Button("移除") { applications.removeValue(forKey: key) }
                        }
                    }
                }.frame(height: 90)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
            Text("可从菜单栏随时停止。睡眠或关闭主窗口会结束本次记录，应用选择不会保留到下次。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("开始本次记录") { start(applications, minutes); dismiss() }
                    .buttonStyle(.borderedProminent).disabled(applications.isEmpty)
            }
        }.padding(24).frame(width: 430).fixedSize(horizontal: false, vertical: true)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        issue = ""
        for url in panel.urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else {
                issue = "已跳过本应用或无法识别的项目。"
                continue
            }
            applications[id] = url.deletingPathExtension().lastPathComponent
        }
    }
}
#endif
