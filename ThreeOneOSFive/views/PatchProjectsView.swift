import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum PatchPackagePickerPolicy {
    static let packageType = UTType(filenameExtension: "3105") ?? .data
    static let allowedContentTypes: [UTType] = [packageType, .data]
    static let copiesSelectedDocument = true
}

struct PatchProjectsView: View {
    @Environment(\.appLanguage) private var language
    @EnvironmentObject private var draftCoordinator: PatchDraftCoordinator
    @EnvironmentObject private var store: PatchProjectStore
    @State private var showCreate = false
    @State private var showImporter = false
    @State private var searchText = ""
    @State private var selectedIDs = Set<UUID>()
    @State private var isWorking = false
    @State private var actionAlert: PatchStoreAlert?
    @State private var pendingRestoreItems: [PatchLibraryItem] = []
    @State private var showRestoreOverwriteConfirmation = false

    private var filteredItems: [PatchLibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.items }
        return store.items.filter { item in
            if item.packageURL.lastPathComponent.localizedCaseInsensitiveContains(query) {
                return true
            }
            guard let project = item.project else { return false }
            return project.name.localizedCaseInsensitiveContains(query)
                || project.allBundleIdentifiers.contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
                || project.directories.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                }
                || project.rules.contains {
                    $0.relativePath.localizedCaseInsensitiveContains(query)
                        || $0.replacementFilename.localizedCaseInsensitiveContains(query)
                }
        }
    }

    private var selectedItems: [PatchLibraryItem] {
        store.items.filter { selectedIDs.contains($0.id) }
    }

    private enum BatchAction {
        case apply
        case restore
        case mixed
        case none
    }

    private var batchAction: BatchAction {
        let items = selectedItems
        guard !items.isEmpty else { return .none }
        var appliedCount = 0
        for item in items {
            if DevicePatchService.latestReceipt(projectID: item.id) != nil {
                appliedCount += 1
            }
        }
        if appliedCount == 0 { return .apply }
        if appliedCount == items.count { return .restore }
        return .mixed
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AppSearchField(
                    text: $searchText,
                    prompt: language.text("patch.search"),
                    clearLabel: language.text("common.clear")
                )
                Divider()
                List {
                    if store.items.isEmpty && !store.isBusy {
                        emptyState
                            .listRowSeparator(.hidden)
                    } else if filteredItems.isEmpty && !store.isBusy {
                        searchEmptyState
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(filteredItems) { item in
                            itemRow(item)
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { filteredItems[$0].id }
                            ids.forEach { selectedIDs.remove($0) }
                            offsets.map { filteredItems[$0] }.forEach(store.delete)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AppTheme.pageBackground)

                bottomActionBar
            }
            .navigationTitle(language.text("patch.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showCreate = true
                        } label: {
                            Label(language.text("patch.new"), systemImage: "doc.badge.plus")
                        }
                        Button {
                            showImporter = true
                        } label: {
                            Label(language.text("patch.import"), systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        if store.isBusy || isWorking {
                            ProgressView()
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .disabled(store.isBusy || isWorking)
                    .accessibilityLabel(language.text("patch.add"))
                }
            }
            .sheet(isPresented: $showImporter) {
                FileDocumentPicker(
                    allowedContentTypes: PatchPackagePickerPolicy.allowedContentTypes,
                    copiesSelectedDocument: PatchPackagePickerPolicy.copiesSelectedDocument,
                    allowsMultipleSelection: false,
                    onSelection: { result in
                        showImporter = false
                        if case .success(let urls) = result, let url = urls.first {
                            store.importPackage(at: url)
                        }
                    },
                    onCancel: {
                        showImporter = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showCreate) {
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false
                ) { project, password in
                    store.create(project: project, password: password)
                }
            }
            .sheet(item: $draftCoordinator.request) { request in
                PatchProjectEditorView(
                    existingProject: nil,
                    passwordIsProtected: false,
                    initialDraft: request.draft
                ) { project, password in
                    store.create(project: project, password: password)
                    draftCoordinator.clear()
                }
            }
            .sheet(item: $store.passwordRequest, onDismiss: store.cancelUnlock) { _ in
                PatchUnlockView(store: store)
            }
            .alert(item: $store.alert) { alert in
                Alert(
                    title: Text(language.text(alert.titleKey)),
                    message: Text(alert.message(language: language)),
                    dismissButton: .default(Text(language.text("common.ok")))
                )
            }
            .alert(item: $actionAlert) { alert in
                Alert(
                    title: Text(language.text(alert.titleKey)),
                    message: Text(alert.message(language: language)),
                    dismissButton: .default(Text(language.text("common.ok")))
                )
            }
            .confirmationDialog(
                language.text("patch.restore_confirm_title"),
                isPresented: $showRestoreOverwriteConfirmation,
                titleVisibility: .visible
            ) {
                Button(language.text("patch.restore"), role: .destructive) {
                    restoreSelected(items: pendingRestoreItems, allowChangedTargets: true)
                }
                Button(language.text("common.cancel"), role: .cancel) {
                    pendingRestoreItems = []
                }
            } message: {
                Text(language.text("patch.restore_confirm_message"))
            }
            .onAppear(perform: consumeExternalImport)
            .onChange(of: draftCoordinator.importRequest?.id) { _ in
                consumeExternalImport()
            }
            .onChange(of: store.items.map(\.id)) { _ in
                let valid = Set(store.items.map(\.id))
                selectedIDs = selectedIDs.intersection(valid)
            }
        }
    }

    private func consumeExternalImport() {
        guard let request = draftCoordinator.importRequest else { return }
        draftCoordinator.clearImport()
        store.importPackage(from: request.source)
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: handlePrimaryAction) {
                HStack(spacing: 10) {
                    if isWorking {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(primaryButtonTitle)
                        .font(.headline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(primaryButtonColor)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .disabled(isWorking || !canRunPrimaryAction)
            .opacity((isWorking || !canRunPrimaryAction) ? 0.55 : 1)
        }
        .background(.ultraThinMaterial)
    }

    private var primaryButtonTitle: String {
        switch batchAction {
        case .restore:
            return language.text("patch.restore")
        case .apply, .mixed, .none:
            return language.text("patch.apply")
        }
    }

    private var primaryButtonColor: Color {
        switch batchAction {
        case .restore:
            return .red
        case .apply, .mixed, .none:
            return .green
        }
    }

    private var canRunPrimaryAction: Bool {
        switch batchAction {
        case .apply, .restore:
            return !selectedItems.isEmpty
        case .mixed, .none:
            return false
        }
    }

    private func itemRow(_ item: PatchLibraryItem) -> some View {
        let selected = selectedIDs.contains(item.id)
        let isApplied = DevicePatchService.latestReceipt(projectID: item.id) != nil
        return Button {
            if item.project == nil {
                store.requestUnlock(for: item)
            } else {
                if selected { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
            }
        } label: {
            HStack(spacing: 12) {
                selectionIndicator(selected: selected, locked: item.project == nil)
                PatchProjectRow(item: item, isApplied: isApplied)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Color.green.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Color.green.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
        .listRowBackground(Color.clear)
    }

    private func selectionIndicator(selected: Bool, locked: Bool) -> some View {
        ZStack {
            Circle()
                .stroke(selected ? Color.green : Color.secondary.opacity(0.35), lineWidth: 1.5)
                .frame(width: 22, height: 22)
            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            } else if selected {
                Circle()
                    .fill(Color.green)
                    .frame(width: 12, height: 12)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.badge.plus")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(AppTheme.accent)
            Text(language.text("patch.empty_title"))
                .font(.subheadline.weight(.medium))
            Text(language.text("patch.empty_message"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .listRowBackground(Color.clear)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(.secondary)
            Text(language.text("patch.search_empty"))
                .font(.subheadline.weight(.medium))
            Text(language.text("patch.search_empty_message"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .listRowBackground(Color.clear)
    }

    private func handlePrimaryAction() {
        let items = selectedItems
        guard !items.isEmpty, !isWorking else { return }
        switch batchAction {
        case .apply:
            applySelected(items: items)
        case .restore:
            prepareRestore(items: items)
        case .mixed, .none:
            break
        }
    }

    private func applySelected(items: [PatchLibraryItem]) {
        isWorking = true
        Task.detached(priority: .userInitiated) {
            var failures: [String] = []
            var successCount = 0
            for item in items {
                guard let baseProject = item.project else { continue }
                do {
                    let project = item.summary.schemaVersion >= 2
                        ? try PatchProjectLibrary.synchronizeWorkspace(item: item)
                        : baseProject
                    _ = try DevicePatchService.apply(project: project)
                    successCount += 1
                } catch let error as PatchPackageError {
                    failures.append(item.project?.name ?? item.packageURL.lastPathComponent)
                    _ = error
                } catch {
                    failures.append(item.project?.name ?? item.packageURL.lastPathComponent)
                }
            }
            await MainActor.run {
                store.reload()
                isWorking = false
                if failures.isEmpty {
                    actionAlert = PatchStoreAlert(titleKey: "common.done", messageKey: "patch.applied_message")
                } else {
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: "patch.error.apply"
                    )
                }
            }
        }
    }

    private func prepareRestore(items: [PatchLibraryItem]) {
        isWorking = true
        Task.detached(priority: .userInitiated) {
            var needsOverwriteConfirmation = false
            for item in items {
                guard let receipt = DevicePatchService.latestReceipt(projectID: item.id) else { continue }
                do {
                    let inspection = try DevicePatchService.inspectRestore(receipt: receipt)
                    if !inspection.changedTargets.isEmpty {
                        needsOverwriteConfirmation = true
                        break
                    }
                } catch {
                    // If inspection fails, proceed to restore and let it report the real error.
                }
            }
            await MainActor.run {
                isWorking = false
                if needsOverwriteConfirmation {
                    pendingRestoreItems = items
                    showRestoreOverwriteConfirmation = true
                } else {
                    restoreSelected(items: items, allowChangedTargets: false)
                }
            }
        }
    }

    private func restoreSelected(items: [PatchLibraryItem], allowChangedTargets: Bool) {
        isWorking = true
        Task.detached(priority: .userInitiated) {
            var failures = 0
            var successCount = 0
            for item in items {
                guard let receipt = DevicePatchService.latestReceipt(projectID: item.id) else { continue }
                do {
                    try DevicePatchService.restore(receipt: receipt, allowChangedTargets: allowChangedTargets)
                    successCount += 1
                } catch {
                    failures += 1
                }
            }
            await MainActor.run {
                pendingRestoreItems = []
                store.reload()
                isWorking = false
                if failures == 0 {
                    actionAlert = PatchStoreAlert(titleKey: "common.done", messageKey: "patch.restored_message")
                } else {
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: "patch.error.restore"
                    )
                }
            }
        }
    }
}

private struct PatchProjectRow: View {
    @Environment(\.appLanguage) private var language
    let item: PatchLibraryItem
    let isApplied: Bool

    var body: some View {
        HStack(spacing: 12) {
            AppRowIcon(systemName: item.isLocked ? "lock.doc.fill" : "shippingbox.fill")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.project?.name ?? language.text("patch.locked_project"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(item.isLocked
                     ? language.text("patch.locked_message")
                     : item.project?.allBundleIdentifiers.joined(separator: ", ") ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if item.project != nil {
                Circle()
                    .fill(isApplied ? Color.red : Color.green)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PatchUnlockView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: PatchProjectStore
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                SecureField(language.text("patch.password"), text: $password)
                    .textContentType(.password)
                if let errorKey = store.unlockErrorKey {
                    Text(language.text(errorKey))
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Section {
                    Text(language.text("patch.password_once_message"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(language.text("patch.unlock"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.cancel")) { store.cancelUnlock() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.text("patch.unlock")) { unlock() }
                        .disabled(password.isEmpty)
                }
            }
        }
    }

    private func unlock() {
        store.unlock(password: password)
        password = ""
    }
}
