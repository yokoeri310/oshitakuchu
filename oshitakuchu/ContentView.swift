//
//  ContentView.swift
//  oshitakuchu
//
//  Created by chan-eri on 2026/03/03.
//

import SwiftUI
import UIKit
import Combine
import UserNotifications

struct OshitakuTask: Identifiable, Codable, Equatable {
    let id: String
    var emoji: String
    var name: String
    var completed: Bool
}

struct TaskGroup: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var tasks: [OshitakuTask]
    var notificationsEnabled: Bool
    var notificationTime: Date

    init(
        id: String = UUID().uuidString,
        name: String,
        tasks: [OshitakuTask],
        notificationsEnabled: Bool = false,
        notificationTime: Date = TaskGroup.defaultNotificationTime()
    ) {
        self.id = id
        self.name = name
        self.tasks = tasks
        self.notificationsEnabled = notificationsEnabled
        self.notificationTime = notificationTime
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case tasks
        case notificationsEnabled
        case notificationTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "おしたく"
        tasks = try container.decodeIfPresent([OshitakuTask].self, forKey: .tasks) ?? []
        notificationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? false
        notificationTime = try container.decodeIfPresent(Date.self, forKey: .notificationTime) ?? Self.defaultNotificationTime()
    }

    static func defaultNotificationTime() -> Date {
        var components = DateComponents()
        components.hour = 19
        components.minute = 0
        return Calendar.current.date(from: components) ?? Date()
    }
}

enum NotificationScheduler {
    private static let identifierPrefix = "oshitaku.group."

    static func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await currentNotificationSettings(center)

        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return await requestAuthorization(center)
        @unknown default:
            return false
        }
    }

    static func sync(groups: [TaskGroup]) async {
        let center = UNUserNotificationCenter.current()
        let existing = await pendingRequests(center)
        let managedIdentifiers = existing.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: managedIdentifiers)

        let permissionGranted = await requestAuthorizationIfNeeded()
        guard permissionGranted else { return }

        for group in groups where group.notificationsEnabled {
            var components = Calendar.current.dateComponents([.hour, .minute], from: group.notificationTime)
            components.second = 0

            let content = UNMutableNotificationContent()
            content.title = "おしたくの時間"
            content.body = "「\(group.name)」をチェックしよう！"
            content.sound = .default

            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
            let request = UNNotificationRequest(
                identifier: identifier(for: group.id),
                content: content,
                trigger: trigger
            )

            try? await addRequest(center, request: request)
        }
    }

    private static func identifier(for groupID: String) -> String {
        "\(identifierPrefix)\(groupID)"
    }

    private static func currentNotificationSettings(_ center: UNUserNotificationCenter) async -> UNNotificationSettings {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: settings)
            }
        }
    }

    private static func pendingRequests(_ center: UNUserNotificationCenter) async -> [UNNotificationRequest] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                continuation.resume(returning: requests)
            }
        }
    }

    private static func requestAuthorization(_ center: UNUserNotificationCenter) async -> Bool {
        await withCheckedContinuation { continuation in
            center.requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    private static func addRequest(_ center: UNUserNotificationCenter, request: UNNotificationRequest) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            center.add(request) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
}

final class TaskStore: ObservableObject {
    @Published private(set) var groups: [TaskGroup]
    @Published private(set) var selectedGroupID: String
    @Published var notificationAlertMessage: String?

    private let storageKey = "oshitaku.groups.v1"
    private let legacyStorageKey = "oshitaku.tasks.v1"
    private var isBootstrapping = true

    private struct PersistedState: Codable {
        let groups: [TaskGroup]
        let selectedGroupID: String
    }

    init() {
        let loaded = Self.loadState(storageKey: storageKey, legacyStorageKey: legacyStorageKey)
        groups = loaded.groups
        selectedGroupID = loaded.selectedGroupID
        normalizeSelection()

        isBootstrapping = false
        saveState(syncNotifications: true)
    }

    var selectedGroup: TaskGroup? {
        groups.first(where: { $0.id == selectedGroupID })
    }

    var selectedGroupName: String {
        selectedGroup?.name ?? "おしたく"
    }

    var selectedTasks: [OshitakuTask] {
        selectedGroup?.tasks ?? []
    }

    var selectedGroupNotificationsEnabled: Bool {
        selectedGroup?.notificationsEnabled ?? false
    }

    var selectedGroupNotificationTime: Date {
        selectedGroup?.notificationTime ?? TaskGroup.defaultNotificationTime()
    }

    func clearNotificationAlert() {
        notificationAlertMessage = nil
    }

    func selectGroup(id: String) {
        guard groups.contains(where: { $0.id == id }) else { return }
        selectedGroupID = id
    }

    func addGroup(name: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        let group = TaskGroup(name: trimmedName, tasks: [])
        groups.append(group)
        selectedGroupID = group.id
        saveState(syncNotifications: true)
    }

    func renameGroup(id: String, name: String) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        groups[index].name = trimmedName
        saveState(syncNotifications: true)
    }

    func deleteGroup(id: String) {
        guard groups.count > 1 else { return }
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }

        groups.remove(at: index)
        normalizeSelection()
        saveState(syncNotifications: true)
    }

    func setSelectedGroupNotificationEnabled(_ enabled: Bool) {
        guard let index = selectedGroupIndex else { return }

        if !enabled {
            groups[index].notificationsEnabled = false
            saveState(syncNotifications: true)
            return
        }

        let groupID = groups[index].id

        Task {
            let granted = await NotificationScheduler.requestAuthorizationIfNeeded()
            await MainActor.run {
                guard let idx = self.groups.firstIndex(where: { $0.id == groupID }) else { return }

                if granted {
                    self.groups[idx].notificationsEnabled = true
                    self.saveState(syncNotifications: true)
                } else {
                    self.groups[idx].notificationsEnabled = false
                    self.notificationAlertMessage = "通知を使うには、iPhoneの設定でこのアプリの通知を許可してください。"
                    self.saveState(syncNotifications: true)
                }
            }
        }
    }

    func setSelectedGroupNotificationTime(_ date: Date) {
        guard let index = selectedGroupIndex else { return }
        groups[index].notificationTime = date
        saveState(syncNotifications: true)
    }

    func toggleTask(id: String) {
        guard let groupIndex = selectedGroupIndex,
              let taskIndex = groups[groupIndex].tasks.firstIndex(where: { $0.id == id }) else {
            return
        }

        groups[groupIndex].tasks[taskIndex].completed.toggle()
        saveState(syncNotifications: false)
    }

    func resetAllInSelectedGroup() {
        guard let groupIndex = selectedGroupIndex else { return }

        groups[groupIndex].tasks = groups[groupIndex].tasks.map { task in
            var updated = task
            updated.completed = false
            return updated
        }

        saveState(syncNotifications: false)
    }

    func addTask(emoji: String, name: String) {
        guard let groupIndex = selectedGroupIndex else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        groups[groupIndex].tasks.append(
            OshitakuTask(
                id: UUID().uuidString,
                emoji: normalizedEmoji(emoji),
                name: trimmedName,
                completed: false
            )
        )

        saveState(syncNotifications: false)
    }

    func updateTask(id: String, emoji: String, name: String) {
        guard let groupIndex = selectedGroupIndex,
              let taskIndex = groups[groupIndex].tasks.firstIndex(where: { $0.id == id }) else {
            return
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        groups[groupIndex].tasks[taskIndex].emoji = normalizedEmoji(emoji)
        groups[groupIndex].tasks[taskIndex].name = trimmedName

        saveState(syncNotifications: false)
    }

    func deleteTask(id: String) {
        guard let groupIndex = selectedGroupIndex else { return }
        groups[groupIndex].tasks.removeAll(where: { $0.id == id })
        saveState(syncNotifications: false)
    }

    func moveTaskUp(id: String) {
        guard let groupIndex = selectedGroupIndex,
              let index = groups[groupIndex].tasks.firstIndex(where: { $0.id == id }),
              index > 0 else {
            return
        }

        groups[groupIndex].tasks.swapAt(index, index - 1)
        saveState(syncNotifications: false)
    }

    func moveTaskDown(id: String) {
        guard let groupIndex = selectedGroupIndex,
              let index = groups[groupIndex].tasks.firstIndex(where: { $0.id == id }),
              index < groups[groupIndex].tasks.count - 1 else {
            return
        }

        groups[groupIndex].tasks.swapAt(index, index + 1)
        saveState(syncNotifications: false)
    }

    func deleteTasks(at offsets: IndexSet) {
        guard let groupIndex = selectedGroupIndex else { return }
        groups[groupIndex].tasks.remove(atOffsets: offsets)
        saveState(syncNotifications: false)
    }

    func moveTasks(from source: IndexSet, to destination: Int) {
        guard let groupIndex = selectedGroupIndex else { return }
        groups[groupIndex].tasks.move(fromOffsets: source, toOffset: destination)
        saveState(syncNotifications: false)
    }

    func restoreSelectedGroupDefaults() {
        guard let groupIndex = selectedGroupIndex else { return }

        let groupName = groups[groupIndex].name
        groups[groupIndex].tasks = Self.defaultTasks(forGroupName: groupName)
        saveState(syncNotifications: false)
    }

    private var selectedGroupIndex: Int? {
        groups.firstIndex(where: { $0.id == selectedGroupID })
    }

    private func normalizeSelection() {
        guard !groups.isEmpty else {
            groups = Self.makeDefaultGroups()
            selectedGroupID = groups[0].id
            return
        }

        if !groups.contains(where: { $0.id == selectedGroupID }) {
            selectedGroupID = groups[0].id
        }
    }

    private func normalizedEmoji(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "⭐" : trimmed
    }

    private func saveState(syncNotifications: Bool) {
        guard !isBootstrapping else { return }
        normalizeSelection()

        do {
            let payload = PersistedState(groups: groups, selectedGroupID: selectedGroupID)
            let data = try JSONEncoder().encode(payload)
            UserDefaults.standard.set(data, forKey: storageKey)
        } catch {
            assertionFailure("Failed to save groups: \(error.localizedDescription)")
        }

        if syncNotifications {
            let snapshot = groups
            Task {
                await NotificationScheduler.sync(groups: snapshot)
            }
        }
    }

    private static func loadState(storageKey: String, legacyStorageKey: String) -> (groups: [TaskGroup], selectedGroupID: String) {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) {
            let sanitized = sanitizeGroups(decoded.groups)
            let selected = sanitized.contains(where: { $0.id == decoded.selectedGroupID })
                ? decoded.selectedGroupID
                : sanitized[0].id
            return (sanitized, selected)
        }

        if let legacyData = UserDefaults.standard.data(forKey: legacyStorageKey),
           let legacyTasks = try? JSONDecoder().decode([OshitakuTask].self, from: legacyData) {
            var groups = makeDefaultGroups()
            groups[0].tasks = legacyTasks.map { task in
                OshitakuTask(
                    id: task.id.isEmpty ? UUID().uuidString : task.id,
                    emoji: task.emoji.isEmpty ? "⭐" : task.emoji,
                    name: task.name.isEmpty ? "おしたく" : task.name,
                    completed: task.completed
                )
            }
            return (groups, groups[0].id)
        }

        let defaults = makeDefaultGroups()
        return (defaults, defaults[0].id)
    }

    private static func sanitizeGroups(_ rawGroups: [TaskGroup]) -> [TaskGroup] {
        let sanitized = rawGroups.map { group in
            let trimmedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let sanitizedTasks = group.tasks.map { task in
                OshitakuTask(
                    id: task.id.isEmpty ? UUID().uuidString : task.id,
                    emoji: task.emoji.isEmpty ? "⭐" : task.emoji,
                    name: task.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "おしたく" : task.name,
                    completed: task.completed
                )
            }

            return TaskGroup(
                id: group.id.isEmpty ? UUID().uuidString : group.id,
                name: trimmedName.isEmpty ? "おしたく" : trimmedName,
                tasks: sanitizedTasks,
                notificationsEnabled: group.notificationsEnabled,
                notificationTime: group.notificationTime
            )
        }

        return sanitized.isEmpty ? makeDefaultGroups() : sanitized
    }

    private static func makeDefaultGroups() -> [TaskGroup] {
        [
            TaskGroup(name: "朝の準備", tasks: defaultTasks(forGroupName: "朝の準備")),
            TaskGroup(name: "休日", tasks: defaultTasks(forGroupName: "休日")),
            TaskGroup(name: "明日の準備", tasks: defaultTasks(forGroupName: "明日の準備"))
        ]
    }

    private static func defaultTasks(forGroupName groupName: String) -> [OshitakuTask] {
        switch groupName {
        case "朝の準備":
            return [
                OshitakuTask(id: "morning-1", emoji: "☀️", name: "おきる", completed: false),
                OshitakuTask(id: "morning-2", emoji: "🚽", name: "トイレ", completed: false),
                OshitakuTask(id: "morning-3", emoji: "💧", name: "かおをあらう", completed: false),
                OshitakuTask(id: "morning-4", emoji: "👕", name: "きがえる", completed: false),
                OshitakuTask(id: "morning-5", emoji: "🍚", name: "あさごはん", completed: false),
                OshitakuTask(id: "morning-6", emoji: "🪥", name: "はみがき", completed: false),
                OshitakuTask(id: "morning-7", emoji: "🌡️", name: "けんおん", completed: false),
                OshitakuTask(id: "morning-8", emoji: "🎒", name: "もちものチェック", completed: false)
            ]
        case "休日":
            return [
                OshitakuTask(id: "holiday-1", emoji: "🧺", name: "せんたく", completed: false),
                OshitakuTask(id: "holiday-2", emoji: "🧹", name: "そうじ", completed: false),
                OshitakuTask(id: "holiday-3", emoji: "📚", name: "しゅくだい", completed: false),
                OshitakuTask(id: "holiday-4", emoji: "⚽", name: "あそびのじゅんび", completed: false)
            ]
        case "明日の準備":
            return [
                OshitakuTask(id: "tomorrow-1", emoji: "🎒", name: "もちものをそろえる", completed: false),
                OshitakuTask(id: "tomorrow-2", emoji: "👕", name: "ふくをようい", completed: false),
                OshitakuTask(id: "tomorrow-3", emoji: "📖", name: "しゅくだいをいれる", completed: false),
                OshitakuTask(id: "tomorrow-4", emoji: "⏰", name: "めざましセット", completed: false)
            ]
        default:
            return []
        }
    }
}

private enum TaskEditorMode: Identifiable {
    case add
    case edit(OshitakuTask)

    var id: String {
        switch self {
        case .add:
            return "task-add"
        case .edit(let task):
            return "task-edit-\(task.id)"
        }
    }
}

private enum GroupEditorMode: Identifiable {
    case add
    case edit(TaskGroup)

    var id: String {
        switch self {
        case .add:
            return "group-add"
        case .edit(let group):
            return "group-edit-\(group.id)"
        }
    }
}

struct ContentView: View {
    var body: some View {
        HomeView()
    }
}

struct HomeView: View {
    @EnvironmentObject private var store: TaskStore

    @State private var showResetAlert = false
    @State private var showCelebration = false
    @State private var showSettings = false

    private var selectedGroupBinding: Binding<String> {
        Binding(
            get: { store.selectedGroupID },
            set: { store.selectGroup(id: $0) }
        )
    }

    private var selectedTasks: [OshitakuTask] {
        store.selectedTasks
    }

    private var completedCount: Int {
        selectedTasks.filter(\.completed).count
    }

    private var totalCount: Int {
        selectedTasks.count
    }

    private var allDone: Bool {
        totalCount > 0 && completedCount == totalCount
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                header

                if selectedTasks.isEmpty {
                    Spacer()
                    ContentUnavailableView(
                        "\(store.selectedGroupName) のおしたくがありません",
                        systemImage: "list.bullet.rectangle",
                        description: Text("右上の歯車からタスクを追加できます")
                    )
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(selectedTasks.enumerated()), id: \.element.id) { index, task in
                                TaskStepRow(order: index + 1, task: task) {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                        store.toggleTask(id: task.id)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    }

                    if completedCount > 0 {
                        Button {
                            showResetAlert = true
                        } label: {
                            Text("🔄 このリストをリセット")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    }
                }
            }
            .padding(.top, 8)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("設定")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(store)
            }
            .alert("リセット", isPresented: $showResetAlert) {
                Button("やめる", role: .cancel) {}
                Button("リセット", role: .destructive) {
                    store.resetAllInSelectedGroup()
                }
            } message: {
                Text("\(store.selectedGroupName) のチェックをすべて外します。")
            }
            .overlay {
                if showCelebration {
                    CelebrationOverlay {
                        showCelebration = false
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: showCelebration)
            .onChange(of: allDone) { _, newValue in
                if newValue {
                    showCelebration = true
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } else {
                    showCelebration = false
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                Text("グループ")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("グループ", selection: selectedGroupBinding) {
                    ForEach(store.groups) { group in
                        Text(group.name).tag(group.id)
                    }
                }
                .pickerStyle(.menu)
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

            Text(encouragementMessage(completed: completedCount, total: totalCount))
                .font(allDone ? .title2.weight(.bold) : .headline.weight(.semibold))
                .foregroundStyle(allDone ? Color.green : Color.accentColor)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.75)

            VStack(alignment: .leading, spacing: 6) {
                Text("いま: \(store.selectedGroupName)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                ProgressView(value: totalCount == 0 ? 0 : Double(completedCount) / Double(totalCount))
                    .tint(allDone ? .green : .blue)

                Text("\(completedCount) / \(totalCount)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        }
        .padding(.horizontal, 16)
    }

    private func encouragementMessage(completed: Int, total: Int) -> String {
        let encouragements = ["がんばってるね！", "いいかんじ！", "あとすこし！", "もうちょっと！", "すごいね！"]

        guard total > 0 else { return "おしたくをはじめよう！" }
        if completed == 0 { return "おしたくをはじめよう！" }
        if completed == total { return "🎉 すごい！ぜんぶできたね！ 🎉" }

        let progress = Double(completed) / Double(total)
        let index = min(Int(progress * Double(encouragements.count)), encouragements.count - 1)
        return encouragements[index]
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: TaskStore
    @Environment(\.dismiss) private var dismiss

    @State private var taskSheet: TaskEditorMode?
    @State private var groupSheet: GroupEditorMode?
    @State private var showRestoreAlert = false
    @State private var groupToDelete: TaskGroup?
    @State private var taskToDelete: OshitakuTask?

    var body: some View {
        NavigationStack {
            List {
                groupSection
                notificationSection
                tasksSection
                actionsSection
            }
            .navigationTitle("せってい")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("とじる") {
                        dismiss()
                    }
                }
            }
            .alert("もとにもどす", isPresented: $showRestoreAlert) {
                Button("やめる", role: .cancel) {}
                Button("もどす", role: .destructive) {
                    store.restoreSelectedGroupDefaults()
                }
            } message: {
                Text("\(store.selectedGroupName) のリストを初期状態に戻します。")
            }
            .alert(
                "通知設定",
                isPresented: Binding(
                    get: { store.notificationAlertMessage != nil },
                    set: { newValue in
                        if !newValue {
                            store.clearNotificationAlert()
                        }
                    }
                )
            ) {
                Button("OK", role: .cancel) {
                    store.clearNotificationAlert()
                }
            } message: {
                Text(store.notificationAlertMessage ?? "")
            }
            .confirmationDialog(
                "グループを削除",
                isPresented: Binding(
                    get: { groupToDelete != nil },
                    set: { newValue in
                        if !newValue {
                            groupToDelete = nil
                        }
                    }
                ),
                presenting: groupToDelete
            ) { group in
                Button("削除", role: .destructive) {
                    store.deleteGroup(id: group.id)
                    groupToDelete = nil
                }
                Button("キャンセル", role: .cancel) {
                    groupToDelete = nil
                }
            } message: { group in
                Text("「\(group.name)」を削除します。")
            }
            .confirmationDialog(
                "タスクを削除",
                isPresented: Binding(
                    get: { taskToDelete != nil },
                    set: { newValue in
                        if !newValue {
                            taskToDelete = nil
                        }
                    }
                ),
                presenting: taskToDelete
            ) { task in
                Button("削除", role: .destructive) {
                    store.deleteTask(id: task.id)
                    taskToDelete = nil
                }
                Button("キャンセル", role: .cancel) {
                    taskToDelete = nil
                }
            } message: { task in
                Text("「\(task.name)」を削除します。")
            }
            .sheet(item: $taskSheet) { sheet in
                switch sheet {
                case .add:
                    TaskEditorSheet(
                        title: "あたらしいおしたく",
                        saveLabel: "ついか"
                    ) { emoji, name in
                        store.addTask(emoji: emoji, name: name)
                    }
                case .edit(let task):
                    TaskEditorSheet(
                        title: "おしたくをへんしゅう",
                        initialEmoji: task.emoji,
                        initialName: task.name,
                        saveLabel: "ほぞん"
                    ) { emoji, name in
                        store.updateTask(id: task.id, emoji: emoji, name: name)
                    }
                }
            }
            .sheet(item: $groupSheet) { sheet in
                switch sheet {
                case .add:
                    GroupEditorSheetView(
                        title: "あたらしいグループ",
                        saveLabel: "ついか"
                    ) { groupName in
                        store.addGroup(name: groupName)
                    }
                case .edit(let group):
                    GroupEditorSheetView(
                        title: "グループ名をへんこう",
                        initialName: group.name,
                        saveLabel: "ほぞん"
                    ) { groupName in
                        store.renameGroup(id: group.id, name: groupName)
                    }
                }
            }
        }
    }

    private var indexedTasks: [(offset: Int, element: OshitakuTask)] {
        Array(store.selectedTasks.enumerated())
    }

    @ViewBuilder
    private var groupSection: some View {
        Section("おしたくグループ") {
            ForEach(store.groups) { group in
                HStack(spacing: 10) {
                    Button {
                        store.selectGroup(id: group.id)
                    } label: {
                        HStack(spacing: 8) {
                            Text(group.name)
                                .foregroundStyle(.primary)
                            if store.selectedGroupID == group.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        groupSheet = .edit(group)
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.blue)

                    if store.groups.count > 1 {
                        Button(role: .destructive) {
                            groupToDelete = group
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Button("＋ グループを追加") {
                groupSheet = .add
            }
            .font(.headline)
        }
    }

    @ViewBuilder
    private var notificationSection: some View {
        Section("\(store.selectedGroupName) の通知") {
            Toggle(
                "通知する",
                isOn: Binding(
                    get: { store.selectedGroupNotificationsEnabled },
                    set: { store.setSelectedGroupNotificationEnabled($0) }
                )
            )

            if store.selectedGroupNotificationsEnabled {
                DatePicker(
                    "通知時間",
                    selection: Binding(
                        get: { store.selectedGroupNotificationTime },
                        set: { store.setSelectedGroupNotificationTime($0) }
                    ),
                    displayedComponents: .hourAndMinute
                )
                Text("毎日この時間に、\(store.selectedGroupName) を通知します。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var tasksSection: some View {
        Section("\(store.selectedGroupName) のタスク") {
            if indexedTasks.isEmpty {
                Text("タスクがありません")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(indexedTasks, id: \.element.id) { item in
                    taskRow(index: item.offset, task: item.element)
                }
            }
        }
    }

    @ViewBuilder
    private var actionsSection: some View {
        Section {
            Button("＋ タスクを追加") {
                taskSheet = .add
            }
            .font(.headline)

            Button("🔄 このリストを初期状態に戻す", role: .destructive) {
                showRestoreAlert = true
            }
        }
    }

    @ViewBuilder
    private func taskRow(index: Int, task: OshitakuTask) -> some View {
        HStack(spacing: 10) {
            Text("\(index + 1).")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)

            Text(task.emoji)
                .font(.title3)

            Text(task.name)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer()

            Button {
                store.moveTaskUp(id: task.id)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)

            Button {
                store.moveTaskDown(id: task.id)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(index == indexedTasks.count - 1)

            Button {
                taskSheet = .edit(task)
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.blue)

            Button(role: .destructive) {
                taskToDelete = task
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
    }
}

struct TaskStepRow: View {
    let order: Int
    let task: OshitakuTask
    let onToggle: () -> Void

    var body: some View {
        Button {
            onToggle()
        } label: {
            HStack(spacing: 12) {
                Text("\(order)")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(
                        Circle().fill(task.completed ? Color.green : Color.blue)
                    )

                Text(task.emoji)
                    .font(.system(size: 34))

                Text(task.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(task.completed ? Color.green : Color.primary)
                    .strikethrough(task.completed)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 4) {
                    Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(task.completed ? Color.green : Color.secondary)

                    if task.completed {
                        Text("できた")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.red)
                    }
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 14)
            .background(
                task.completed ? Color.green.opacity(0.14) : Color(.secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(task.completed ? Color.green.opacity(0.6) : Color(.separator).opacity(0.35), lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: task.completed)
    }
}

struct CelebrationOverlay: View {
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture {
                    onDismiss()
                }

            VStack(spacing: 10) {
                Text("🎉")
                    .font(.system(size: 78))
                Text("ぜんぶできたね！")
                    .font(.largeTitle.weight(.black))
                    .foregroundStyle(.white)
                Text("おしたくかんりょう！ 🌟")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.yellow)

                Button("とじる") {
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .padding(.top, 8)
            }
            .padding(24)
        }
    }
}

struct TaskEditorSheet: View {
    let title: String
    let initialEmoji: String
    let initialName: String
    let saveLabel: String
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var emoji: String
    @State private var name: String

    private let emojiCandidates: [String] = [
        "☀️", "🚽", "💧", "👕", "🍚", "🪥", "🌡️", "🎒",
        "📝", "📚", "🔑", "🧢", "🏫", "🏠", "⭐", "🎉",
        "⚽", "🎨", "🎵", "🌈", "🧹", "🧺", "🍀", "🚗"
    ]

    init(
        title: String,
        initialEmoji: String = "⭐",
        initialName: String = "",
        saveLabel: String,
        onSave: @escaping (String, String) -> Void
    ) {
        self.title = title
        self.initialEmoji = initialEmoji
        self.initialName = initialName
        self.saveLabel = saveLabel
        self.onSave = onSave
        _emoji = State(initialValue: initialEmoji)
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("なまえ") {
                    TextField("なまえをいれてね", text: $name)
                        .textInputAutocapitalization(.never)
                }

                Section("アイコン") {
                    TextField("絵文字", text: $emoji)
                        .textInputAutocapitalization(.never)

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 10) {
                        ForEach(emojiCandidates, id: \.self) { candidate in
                            Button {
                                emoji = candidate
                            } label: {
                                Text(candidate)
                                    .font(.title2)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(emoji == candidate ? Color.blue.opacity(0.18) : Color(.secondarySystemBackground))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("やめる") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saveLabel) {
                        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedName.isEmpty else { return }
                        onSave(emoji, trimmedName)
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct GroupEditorSheetView: View {
    let title: String
    let initialName: String
    let saveLabel: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(
        title: String,
        initialName: String = "",
        saveLabel: String,
        onSave: @escaping (String) -> Void
    ) {
        self.title = title
        self.initialName = initialName
        self.saveLabel = saveLabel
        self.onSave = onSave
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("グループ名") {
                    TextField("例: 朝の準備", text: $name)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("やめる") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saveLabel) {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onSave(trimmed)
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

#Preview {
    ContentView()
        .environmentObject(TaskStore())
}
