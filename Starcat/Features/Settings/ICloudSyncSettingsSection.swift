// 数据与存储中的 iCloud 同意、运行状态和本机笔记冲突处理。

import Foundation
import GRDB
import SwiftUI

/// 开关读取已提交的账本状态。确认过程不提前选中，也不由设置窗口直接发起推拉。
struct ICloudSyncSettingsSection: View {
    nonisolated static let navigationTarget = "storage.icloud"

    private struct ActionFailure {
        let message: LocalizedStringKey
        let accountRevision: Int
        var startingData: ICloudLocalBusinessScope.StartingData?
    }

    private struct EnableConfirmation: Identifiable {
        var id: Int { accountRevision }
        let accountRevision: Int
        let offersStartingDataChoice: Bool
    }

    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.locale) private var locale
    @Environment(\.starcatReduceMotion) private var reduceMotion
    @State private var enableConfirmation: EnableConfirmation?
    @State private var confirmedEnable: (startingData: ICloudLocalBusinessScope.StartingData, accountRevision: Int)?
    @State private var actionFailure: ActionFailure?
    @State private var busy = false
    @State private var review: ICloudNoteReview?
    @State private var showAccessWaits = false
    @State private var showDependencyWaits = false

    private var runtime: ICloudSyncRuntime { dependencies.iCloudSync }
    private var status: ICloudSyncStatus { runtime.status }
    private var changing: Bool { busy || runtime.isChangingConsent }
    private var syncing: Bool { status.phase == .syncing || status.phase == .checking }
    private var validatingLicense: Bool { busy && dependencies.directLicenseManager.isValidating }
    private var canValidateLicense: Bool {
        dependencies.distributionGate.channel.isDirect && dependencies.directLicenseManager.storedCredential != nil
    }

    var body: some View {
        Section("settings.icloud.section.title") {
            Toggle("settings.icloud.sync.toggle", isOn: .init(get: { status.enabled }, set: setSync))
                .disabled(changing || (!status.enabled && !runtime.canConfigure))
            LabeledContent("settings.icloud.status.label") {
                HStack(spacing: 8) {
                    if (syncing || validatingLicense) && !reduceMotion {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                    Text(validatingLicense ? "settings.icloud.action.validatingLicense" : LocalizedStringKey(status.titleKey))
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: syncing || validatingLicense)
            }
            if status.enabled || status.lastSuccess != nil {
                if status.lastSuccess != nil || status.lastTransfer == nil {
                    syncTime("settings.icloud.lastSuccess.label", value: status.lastSuccess)
                }
                if status.lastTransfer != nil && (status.lastSuccess == nil || status.phase == .partial) {
                    syncTime("settings.icloud.lastTransfer.label", value: status.lastTransfer)
                }
                if status.uploadCount > 0 || !status.waiting.isEmpty || syncing {
                    LabeledContent("settings.icloud.pending.upload") {
                        Text(status.uploadCount, format: .number.locale(locale))
                    }
                }
                if status.enabled && ![.accountChanged, .signedOut].contains(status.phase) {
                    waitingRows("settings.icloud.waiting.access", items: status.waiting.filter(\.needsAccess),
                                expanded: $showAccessWaits)
                    waitingRows("settings.icloud.waiting.dependency", items: status.waiting.filter { !$0.needsAccess },
                                expanded: $showDependencyWaits)
                }
            }
            if status.conflictCount > 0 {
                LabeledContent("settings.icloud.conflicts.label") { Text(status.conflictCount, format: .number.locale(locale)) }
            }
            if status.enabled || status.conflictCount > 0 {
                HStack {
                    Spacer(minLength: 0)
                    ViewThatFits(in: .horizontal) {
                        HStack { syncActions }.fixedSize()
                        VStack(alignment: .trailing) { syncActions }
                    }
                }
                .disabled(changing)
            }
        }
        .sheet(item: $enableConfirmation, onDismiss: enableAfterDismissal) { confirmation in
            ICloudSyncEnableSheet(offersStartingDataChoice: confirmation.offersStartingDataChoice) { startingData in
                confirmEnable(startingData, confirmedAt: confirmation.accountRevision)
            }
            .appLocaleEnvironment()
        }
        .alert("settings.icloud.action.failed", isPresented: Binding(
            get: { actionFailure != nil },
            set: { if !$0 { actionFailure = nil } }
        ), presenting: actionFailure) { failure in
            if let startingData = failure.startingData {
                Button("settings.icloud.action.validateAndContinue") {
                    validateAndContinue(startingData, confirmedAt: failure.accountRevision)
                }
            }
            Button("common.close", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
        .sheet(item: $review) { item in
            ICloudNoteConflictSheet(item: item, runtime: runtime)
                .appLocaleEnvironment()
        }
        .onChange(of: runtime.accountRevision) {
            // 关闭含旧身份的确认或正文。同步过程中短暂切换状态无需清空审阅草稿。
            enableConfirmation = nil
            confirmedEnable = nil
            actionFailure = nil
            review = nil
            showAccessWaits = false
            showDependencyWaits = false
        }
    }

    @ViewBuilder private var syncActions: some View {
        if status.conflictCount > 0 {
            Button("settings.icloud.conflicts.review") { run { try await openConflict() } }
        }
        if status.phase == .accountChanged {
            Button("settings.icloud.account.review") { prepareEnable() }
        } else if status.enabled, ![.requiresPro, .unavailable, .signedOut].contains(status.phase) {
            Button(syncActionTitle) { run(lockControls: false) { try await runtime.retry() } }
                .disabled(syncing)
        }
    }

    private var syncActionTitle: LocalizedStringKey {
        if showAccessWaits && status.waiting.contains(where: \.needsAccess) { return "repo.access.recheck" }
        if [.failed, .offline, .accountUnavailable, .quota].contains(status.phase) { return "action.retry" }
        return "settings.icloud.action.syncNow"
    }

    private func syncTime(_ title: LocalizedStringKey, value: String?) -> some View {
        LabeledContent(title) {
            if let value, let date = ISO8601DateFormatter.shared.date(from: value) {
                Text(date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute(.twoDigits).locale(locale)))
            } else {
                Text("settings.icloud.lastSuccess.never")
            }
        }
    }

    /// 展开只读取本轮本机快照。用户主动重试时才复查仓库权限。
    @ViewBuilder private func waitingRows(_ title: LocalizedStringKey, items: [ICloudSyncWait],
                                         expanded: Binding<Bool>) -> some View {
        if !items.isEmpty {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { expanded.wrappedValue.toggle() }
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    Text(items.count, format: .number.locale(locale))
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            if expanded.wrappedValue {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    ICloudSyncWaitRow(item: item, alternate: !index.isMultiple(of: 2))
                        .transition(.opacity)
                }
            }
        }
    }

    private func setSync(_ enabled: Bool) {
        if enabled { prepareEnable() }
        else { run { try await runtime.disable() } }
    }

    private func prepareEnable() {
        let revision = runtime.accountRevision
        run {
            let offersStartingDataChoice = try await runtime.hasLocalScope()
            guard revision == runtime.accountRevision else { return }
            enableConfirmation = .init(accountRevision: revision, offersStartingDataChoice: offersStartingDataChoice)
        }
    }

    private func confirmEnable(_ startingData: ICloudLocalBusinessScope.StartingData, confirmedAt revision: Int) {
        guard enableConfirmation?.accountRevision == revision, revision == runtime.accountRevision else { return }
        confirmedEnable = (startingData, revision)
        enableConfirmation = nil
    }

    private func enableAfterDismissal() {
        guard let confirmedEnable else { return }
        self.confirmedEnable = nil
        guard confirmedEnable.accountRevision == runtime.accountRevision else { return }
        // 等 Sheet 退场后再执行，立即失败的权益校验也能在设置窗口展示恢复操作。
        run(recovering: confirmedEnable.startingData) {
            try await runtime.enable(startingData: confirmedEnable.startingData, confirmedAt: confirmedEnable.accountRevision)
        }
    }

    private func validateAndContinue(_ startingData: ICloudLocalBusinessScope.StartingData, confirmedAt revision: Int) {
        guard revision == runtime.accountRevision else { return }
        run {
            guard canValidateLicense else { throw ICloudSyncRuntime.Failure.requiresPro }
            let license = dependencies.directLicenseManager
            guard !license.isRequestInFlight else {
                actionFailure = .init(message: "settings.icloud.action.validatingLicense", accountRevision: revision)
                return
            }
            let isActive = await license.validateStoredLicense()
            guard revision == runtime.accountRevision else { throw CancellationError() }
            // 网络失败时校验流程也可能保留本机 Pro。只有本次无校验错误才续接已确认的动作。
            if let code = license.validationRecord.lastErrorCode {
                actionFailure = .init(message: DirectValidationFailure(errorCode: code).titleKey, accountRevision: revision)
                return
            }
            guard isActive else { throw ICloudSyncRuntime.Failure.requiresPro }
            try await runtime.enable(startingData: startingData, confirmedAt: revision)
        }
    }

    private func openConflict() async throws {
        let revision = runtime.accountRevision
        guard let conflict = try await runtime.noteConflicts().first else { return }
        let repo = try await dependencies.repoRepository.findById(conflict.repoID)
        guard revision == runtime.accountRevision else { return }
        review = ICloudNoteReview(conflict: conflict, repoLabel: repo?.fullName ?? "#\(conflict.repoID)")
    }

    private func run(recovering startingData: ICloudLocalBusinessScope.StartingData? = nil,
                     lockControls: Bool = true,
                     _ operation: @escaping @MainActor () async throws -> Void) {
        guard !changing else { return }
        let revision = runtime.accountRevision
        // 手动同步由运行状态防重，长轮次期间必须仍能关掉开关并取消传输。
        if lockControls { busy = true }
        Task {
            defer { if lockControls { busy = false } }
            guard revision == runtime.accountRevision else { return }
            do { try await operation() }
            catch is CancellationError { }
            catch NetworkError.cancelled { }
            catch {
                guard revision == runtime.accountRevision else { return }
                let phase = ICloudSyncRuntime.failurePhase(for: error)
                if phase == .requiresPro, let startingData, canValidateLicense {
                    actionFailure = .init(message: "settings.icloud.action.validationRequired",
                                          accountRevision: revision, startingData: startingData)
                } else {
                    let message: LocalizedStringKey = if error is DatabaseError {
                        "settings.icloud.action.localDataUnavailable"
                    } else if phase == .failed {
                        "settings.icloud.action.retryMessage"
                    } else {
                        LocalizedStringKey(phase.titleKey)
                    }
                    actionFailure = .init(message: message, accountRevision: revision)
                }
            }
        }
    }
}

/// 只显示仓库与资料类型，不在设置中暴露同步键或正文。
private struct ICloudSyncWaitRow: View {
    let item: ICloudSyncWait
    let alternate: Bool
    @State private var hovered = false
    @Environment(\.starcatReduceMotion) private var reduceMotion

    private var fieldName: LocalizedStringKey {
        switch item.kind {
        case "note": "repo.privateNotes"
        case "reading-status": "list.filter.status"
        case "library-membership": "sidebar.library"
        case "release-subscription": "subscription.feature.releaseSubscription"
        case "release-notifications": "settings.notifications.title"
        default: "repoTags.label"
        }
    }

    var body: some View {
        HStack {
            if let repoID = item.repoID {
                let name = item.repoName ?? "#\(repoID)"
                Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                Spacer()
            }
            Text(fieldName).foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(hovered ? 0.08 : (alternate ? 0.035 : 0)), in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovered)
    }
}

/// 同一张确认单展示两区的业务范围，并把切换 iCloud 时的起始资料选择交给用户。
private struct ICloudSyncEnableSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var startingData: ICloudLocalBusinessScope.StartingData = .savedOrEmpty

    let offersStartingDataChoice: Bool
    let confirm: (ICloudLocalBusinessScope.StartingData) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Text("settings.icloud.sync.confirmTitle")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                SheetCloseButton { dismiss() }
            }
            Text("settings.icloud.scope.accounts")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                scopeGroup("settings.icloud.scope.repositories", symbol: "tag",
                           details: "settings.icloud.scope.repositoriesDetail")
                scopeGroup("settings.icloud.scope.knowledge", symbol: "books.vertical",
                           details: "settings.icloud.scope.knowledgeDetail")
                scopeGroup("settings.icloud.scope.search", symbol: "magnifyingglass",
                           details: "settings.icloud.scope.searchDetail")
            }
            if offersStartingDataChoice {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("settings.icloud.scope.accountChange")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker("settings.icloud.account.review", selection: $startingData) {
                        Text("settings.icloud.sync.useSaved").tag(ICloudLocalBusinessScope.StartingData.savedOrEmpty)
                        Text("settings.icloud.sync.useExisting").tag(ICloudLocalBusinessScope.StartingData.current)
                    }
                    .labelsHidden()
                    .pickerStyle(.radioGroup)
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("common.cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("settings.icloud.sync.enable") {
                    confirm(offersStartingDataChoice ? startingData : .current)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.regular)
        }
        .padding(20)
        .frame(width: 520)
    }

    private func scopeGroup(_ title: LocalizedStringKey, symbol: String, details: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(details)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ICloudNoteReview: Identifiable, Equatable {
    var id: Int64 { conflict.repoID }
    let conflict: ICloudSyncNoteConflict
    let repoLabel: String
}

/// 单个仓库的两版原文可复制和比较。只有确认按钮才提交本机选择，关闭 Sheet 保留冲突。
private struct ICloudNoteConflictSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var item: ICloudNoteReview
    @State private var mergeText: String?
    @State private var isSaving = false
    @State private var errorMessage: LocalizedStringKey?
    let runtime: ICloudSyncRuntime

    init(item: ICloudNoteReview, runtime: ICloudSyncRuntime) {
        _item = State(initialValue: item)
        self.runtime = runtime
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("settings.icloud.conflicts.title").font(.headline)
                    Text(verbatim: item.repoLabel).foregroundStyle(.secondary)
                }
                Spacer()
                SheetCloseButton { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    version("settings.icloud.conflicts.local", item.conflict.local)
                    version("settings.icloud.conflicts.remote", item.conflict.remote)
                    if let mergeText {
                        TextField("settings.icloud.conflicts.merge", text: Binding(
                            get: { self.mergeText ?? mergeText }, set: { self.mergeText = $0 }
                        ), axis: .vertical)
                        .lineLimit(5...9)
                        .starcatMarkdownBodyFont(baseline: .compact)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 180, maxHeight: 340)
            if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
            ViewThatFits(in: .horizontal) {
                HStack { decisionButtons }
                // 长译文或较大字号可改用竖排，保持每个正文选择可用。
                VStack(alignment: .trailing) { decisionButtons }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(isSaving)
        }
        .padding(20)
        .frame(width: 580)
        .interactiveDismissDisabled(isSaving)
    }

    @ViewBuilder
    private var decisionButtons: some View {
        if isSaving { ProgressView().controlSize(.small) }
        Button("app.update.later") { dismiss() }
        if let mergeText {
            Button("action.save") { resolve(.merged(mergeText)) }
        } else {
            Button("settings.icloud.conflicts.keepLocal") { resolve(.local) }
            Button("settings.icloud.conflicts.keepRemote") { resolve(.remote) }
            Button("settings.icloud.conflicts.merge") { mergeText = Self.note(item.conflict.local).body ?? "" }
        }
    }

    private func version(_ title: LocalizedStringKey, _ mutation: ICloudSyncMutation) -> some View {
        let content = Self.note(mutation)
        return GroupBox {
            Group {
                if let body = content.body, !body.isEmpty { Text(verbatim: body).textSelection(.enabled) }
                else { Text("settings.icloud.conflicts.empty").foregroundStyle(.secondary) }
            }
            .starcatMarkdownBodyFont(baseline: .compact)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if let date = content.editedAt.flatMap(ISO8601DateFormatter.shared.date(from:)) {
                    Text(date.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private static func note(_ mutation: ICloudSyncMutation) -> (body: String?, editedAt: String?) {
        if case .note(_, let body, _, let date) = mutation.payload { return (body, date) }
        return (nil, nil)
    }

    private func resolve(_ choice: ICloudSyncNoteConflict.Choice) {
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await runtime.resolveNote(item.conflict, choice: choice)
                dismiss()
            } catch ICloudSyncEngine.SyncError.conflictChanged {
                if let current = try? await runtime.noteConflicts().first(where: { $0.repoID == item.id }) {
                    item = .init(conflict: current, repoLabel: item.repoLabel)
                    mergeText = nil
                    errorMessage = "settings.icloud.conflicts.changed"
                } else {
                    dismiss()
                }
            } catch is CancellationError {
                dismiss()
            } catch {
                errorMessage = "settings.icloud.action.failed"
            }
        }
    }
}
