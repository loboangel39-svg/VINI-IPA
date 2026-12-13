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
    @State private var selectedIDs: Set<UUID> = []
    @State private var isWorkingSelection = false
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
        }
    }

    private var selectedItems: [PatchLibraryItem] {
        store.items.filter { selectedIDs.contains($0.id) && $0.project != nil }
    }

    private var selectedCount: Int { selectedItems.count }

    private func latestReceipt(for item: PatchLibraryItem) -> PatchTransactionReceipt? {
        DevicePatchService.latestReceipt(projectID: item.id)
    }

    private var selectedAllApplied: Bool {
        let items = selectedItems
        guard !items.isEmpty else { return false }
        return items.allSatisfy { latestReceipt(for: $0) != nil }
    }

    private var primaryActionIsRestore: Bool { selectedAllApplied }

    var body: some View {
        List {
            Section {
                resourceStatusCard
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if filteredItems.isEmpty {
                Section {
                    if store.items.isEmpty {
                        emptyState
                    } else {
                        searchEmptyState
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(filteredItems) { item in
                        PatchProjectSelectableRow(
                            item: item,
                            language: language,
                            isSelected: selectedIDs.contains(item.id)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if item.project == nil {
                                presentPasswordPrompt(for: item.packageURL)
                            } else {
                                toggleSelection(for: item)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                selectedIDs.remove(item.id)
                                store.delete(item: item)
                            } label: {
                                Label(language.text("common.delete"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            applyBar
        }
        .navigationTitle(language.text("patch.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: language.text("patch.search")
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel(language.text("patch.import"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCreate = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(language.text("patch.new"))
            }
        }
        .onAppear {
            store.reload()
            pruneSelection()
        }
        .onChange(of: store.items.map(\.id)) { _ in
            pruneSelection()
        }
        .sheet(isPresented: $showCreate) {
            NavigationStack {
                PatchProjectEditorView(onSave: { project, password in
                    do {
                        try store.save(project: project, password: password)
                    } catch let error as PatchPackageError {
                        store.present(error)
                    } catch {
                        store.alert = PatchStoreAlert(
                            titleKey: "common.failed",
                            messageKey: "patch.error.create"
                        )
                    }
                })
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: PatchPackagePickerPolicy.allowedContentTypes,
            allowsMultipleSelection: false,
            onCompletion: { result in
                handleImportedPackage(result)
            }
        )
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
            "Restaurar cambios",
            isPresented: $showRestoreOverwriteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Restaurar y sobrescribir cambios", role: .destructive) {
                restoreSelected(items: pendingRestoreItems, allowChangedTargets: true)
            }
            Button(language.text("common.cancel"), role: .cancel) {
                pendingRestoreItems = []
            }
        } message: {
            Text("Se detectaron cambios posteriores en los archivos de destino. La restauraciÃ³n recuperarÃ¡ el backup original y sobrescribirÃ¡ esos cambios.")
        }
    }

    private var resourceStatusCard: some View {
        HStack(spacing: 12) {
            Image(systemName: filteredItems.isEmpty ? "shippingbox" : "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(filteredItems.isEmpty ? Color.secondary : Color.green)
                .frame(width: 20, height: 20)

            Text(filteredItems.isEmpty ? "No hay recursos disponibles." : "Recursos disponibles.")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            if !filteredItems.isEmpty {
                Text("\(filteredItems.count) disponible(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var applyBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedCount == 1 ? "1 seleccionado" : "\(selectedCount) seleccionados")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(selectedCount > 0 ? .primary : .secondary)
                    Text(primaryActionIsRestore
                         ? "Los parches seleccionados estÃ¡n aplicados. Puedes restaurar el estado original."
                         : "Selecciona uno o varios parches para aplicar.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button {
                    performPrimaryAction()
                } label: {
                    HStack(spacing: 8) {
                        if isWorkingSelection {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.small)
                        }
                        Text(primaryActionTitle)
                            .font(.headline)
                    }
                    .frame(minWidth: 140)
                }
                .buttonStyle(.borderedProminent)
                .tint(primaryActionIsRestore ? .red : .green)
                .disabled(selectedCount == 0 || isWorkingSelection)
                .accessibilityLabel(primaryActionTitle)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(.bar)
        }
    }

    private var primaryActionTitle: String {
        let base = primaryActionIsRestore ? "Restaurar" : "Aplicar"
        if selectedCount > 0 {
            return "\(base) (\(selectedCount))"
        }
        return base
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(AppTheme.accent)
            Text(language.text("patch.empty_title"))
                .font(.headline)
            Text(language.text("patch.empty_message"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(language.text("patch.new")) { showCreate = true }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private var searchEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: AppTheme.emptyIconSize, weight: .light))
                .foregroundStyle(.secondary)
            Text(language.text("patch.search_empty"))
                .font(.headline)
            Text(language.text("patch.search_empty_message"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func toggleSelection(for item: PatchLibraryItem) {
        guard item.project != nil else { return }
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    private func pruneSelection() {
        let valid = Set(store.items.compactMap { $0.project == nil ? nil : $0.id })
        selectedIDs = selectedIDs.intersection(valid)
    }



    private func performPrimaryAction() {
        let items = selectedItems
        guard !items.isEmpty, !isWorkingSelection else { return }
        if primaryActionIsRestore {
            restoreSelected(items: items, allowChangedTargets: false)
        } else {
            applySelected(items: items)
        }
    }

    private func applySelected(items: [PatchLibraryItem]) {
        guard !items.isEmpty, !isWorkingSelection else { return }
        isWorkingSelection = true
        Task.detached(priority: .userInitiated) {
            var appliedCount = 0
            var firstError: PatchStoreAlert?
            for item in items {
                if DevicePatchService.latestReceipt(projectID: item.id) != nil {
                    continue
                }
                guard let baseProject = item.project else { continue }
                do {
                    let project = item.summary.schemaVersion >= 2
                        ? try PatchProjectLibrary.synchronizeWorkspace(item: item)
                        : baseProject
                    _ = try DevicePatchService.apply(project: project)
                    appliedCount += 1
                } catch let error as PatchPackageError {
                    if firstError == nil {
                        firstError = PatchStoreAlert(
                            titleKey: "common.failed",
                            messageKey: error.localizationKey,
                            messageArgument: error.localizationArgument
                        )
                    }
                    break
                } catch {
                    if firstError == nil {
                        firstError = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.apply")
                    }
                    break
                }
            }
            await MainActor.run {
                store.reload()
                isWorkingSelection = false
                if let firstError {
                    actionAlert = firstError
                } else {
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.done",
                        messageKey: "patch.applied_message"
                    )
                }
            }
        }
    }

    private func restoreSelected(items: [PatchLibraryItem], allowChangedTargets: Bool) {
        guard !items.isEmpty, !isWorkingSelection else { return }
        isWorkingSelection = true
        Task.detached(priority: .userInitiated) {
            var restoredCount = 0
            var needsOverwriteConfirmation = false
            var firstError: PatchStoreAlert?
            for item in items {
                guard let receipt = DevicePatchService.latestReceipt(projectID: item.id) else { continue }
                do {
                    try DevicePatchService.restore(receipt: receipt, allowChangedTargets: allowChangedTargets)
                    restoredCount += 1
                } catch let error as PatchPackageError {
                    if case .restoreTargetsChanged = error, !allowChangedTargets {
                        needsOverwriteConfirmation = true
                        break
                    }
                    if firstError == nil {
                        firstError = PatchStoreAlert(
                            titleKey: "common.failed",
                            messageKey: error.localizationKey,
                            messageArgument: error.localizationArgument
                        )
                    }
                    break
                } catch {
                    if firstError == nil {
                        firstError = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.restore")
                    }
                    break
                }
            }
            await MainActor.run {
                store.reload()
                isWorkingSelection = false
                if needsOverwriteConfirmation {
                    pendingRestoreItems = items
                    showRestoreOverwriteConfirmation = true
                } else if let firstError {
                    actionAlert = firstError
                } else {
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.done",
                        messageKey: "patch.restored_message"
                    )
                }
            }
        }
    }

    private func handleImportedPackage(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let didStartAccessing = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let localURL = try importPackageFile(from: url)
                do {
                    let preview = try PatchProjectLibrary.inspectPackage(at: localURL)
                    if preview.isPasswordProtected {
                        presentPasswordPrompt(for: localURL)
                    } else {
                        try store.importPackage(from: localURL, password: nil)
                    }
                } catch let error as PatchPackageError where error == .passwordRequired {
                    presentPasswordPrompt(for: localURL)
                }
            } catch let error as PatchPackageError {
                store.present(error)
            } catch {
                store.alert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.import")
            }
        case .failure:
            store.alert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.import")
        }
    }

    private func importPackageFile(from sourceURL: URL) throws -> URL {
        let fileManager = FileManager.default
        let inboxRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("PatchImports", isDirectory: true)
        try fileManager.createDirectory(at: inboxRoot, withIntermediateDirectories: true)

        let destinationURL = inboxRoot
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(sourceURL.lastPathComponent, isDirectory: false)
        try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.copyItem(at: sourceURL, to: destinationURL)
        return destinationURL
    }

    private func presentPasswordPrompt(for url: URL) {
        let alert = UIAlertController(
            title: language.text("patch.password_prompt_title"),
            message: language.text("patch.password_prompt_message"),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = language.text("patch.password_placeholder")
        }
        alert.addAction(UIAlertAction(title: language.text("common.cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: language.text("patch.unlock"), style: .default) { _ in
            let password = alert.textFields?.first?.text
            do {
                try store.importPackage(from: url, password: password)
            } catch let error as PatchPackageError {
                store.present(error)
            } catch {
                store.alert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.import")
            }
        })
        UIApplication.shared.topMostViewController()?.present(alert, animated: true)
    }
}

private struct PatchProjectSelectableRow: View {
    let item: PatchLibraryItem
    let language: AppLanguage
    let isSelected: Bool

    private var accent: Color { AppTheme.accent }
    private var selectedFill: Color { Color.green.opacity(0.14) }
    private var selectedBorder: Color { Color.green.opacity(0.45) }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.12))
                Image(systemName: item.project == nil ? "exclamationmark.triangle" : "shippingbox.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(item.project == nil ? .orange : accent)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.project?.name ?? item.packageURL.deletingPathExtension().lastPathComponent)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if let project = item.project {
                    Text(project.allBundleIdentifiers.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Label("\(project.rules.count)", systemImage: "doc")
                        Label("\(project.directories.count)", systemImage: "folder")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                } else {
                    Text(language.text("patch.error.invalid_project"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if item.summary.isPasswordProtected {
                Image(systemName: item.project == nil ? "lock.fill" : "key.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(language.text("patch.password_protected"))
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .listRowBackground(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? selectedFill : Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isSelected ? selectedBorder : Color.clear, lineWidth: 1)
                )
                .padding(.vertical, 2)
        )
        .animation(.easeInOut(duration: 0.15), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(isSelected ? "Seleccionado" : "Toca para seleccionar")
    }
}

private struct PatchUnlockView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PatchProjectStore
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(language.text("patch.password"), text: $password)
                        .textContentType(.password)
                        .submitLabel(.done)
                        .onSubmit(unlock)
                        .onChange(of: password) { _ in
                            store.clearUnlockError()
                        }
                    if let errorKey = store.unlockErrorKey {
                        Text(language.text(errorKey))
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text(language.text("patch.password_once_message"))
                }
            }
            .navigationTitle(language.text("patch.unlock"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(language.text("patch.unlock"), action: unlock)
                        .disabled(password.isEmpty || store.isBusy)
                }
            }
        }
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        store.unlock(password: password)
    }
}

private struct PatchProjectDetailView: View {
    @Environment(\.appLanguage) private var language
    @ObservedObject var store: PatchProjectStore
    let projectID: UUID
    @State private var showEditor = false
    @State private var editingRule: PatchRule?
    @State private var showApplyConfirmation = false
    @State private var showRestoreConfirmation = false
    @State private var isWorking = false
    @State private var actionAlert: PatchStoreAlert?
    @State private var shareRequest: PatchShareRequest?

    private var item: PatchLibraryItem? {
        store.items.first(where: { .id == projectID })
    }

    private var receipt: PatchTransactionReceipt? {
        DevicePatchService.latestReceipt(projectID: projectID)
    }

    private var isWorkspaceProject: Bool {
        (item?.summary.schemaVersion ?? 1) >= 2
    }

    var body: some View {
        List {
            if let item, let project = item.project {
                if isWorkspaceProject {
                    Section {
                        ForEach(project.allBundleIdentifiers, id: \.self) { bundleID in
                            Label {
                                Text(bundleID)
                                    .font(.subheadline.monospaced())
                            } icon: {
                                Image(systemName: "app.dashed")
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }
                        LabeledContent(language.text("patch.files")) {
                            Text("\(project.rules.count)")
                        }
                        LabeledContent(language.text("patch.folders")) {
                            Text("\(project.directories.count)")
                        }
                        if let workspaceURL = item.workspaceURL {
                            NavigationLink {
                                FileBrowserView(
                                    containerPath: workspaceURL.path,
                                    title: project.name,
                                    bundleID: nil
                                )
                            } label: {
                                Label(
                                    language.text("patch.open_workspace"),
                                    systemImage: "folder"
                                )
                            }
                        }
                    } header: {
                        Text(language.text("patch.workspace"))
                    } footer: {
                        Text(language.text("patch.workspace_detail_footer"))
                    }
                } else {
                    Section {
                        ForEach(project.rules) { rule in
                            Button {
                                editingRule = rule
                            } label: {
                                HStack(spacing: 10) {
                                    ruleSummary(rule)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(language.text("patch.edit_rule_hint"))
                        }
                    } header: {
                        Text(language.text("patch.rules"))
                    } footer: {
                        Text(language.text("patch.legacy_footer"))
                    }
                }

                Section(language.text("patch.password")) {
                    HStack(spacing: 12) {
                        Image(systemName: item.summary.isPasswordProtected ? "lock.fill" : "lock.open")
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 24)
                        Text(language.text(item.summary.isPasswordProtected
                            ? "patch.password_locked"
                            : "patch.no_password"))
                            .font(.subheadline)
                    }
                }

                Section {
                    Button {
                        showApplyConfirmation = true
                    } label: {
                        actionLabel("patch.apply", systemImage: "checkmark.shield.fill")
                    }
                    .disabled(isWorking)

                    if receipt != nil {
                        Button(role: .destructive) {
                            showRestoreConfirmation = true
                        } label: {
                            actionLabel("patch.restore", systemImage: "arrow.uturn.backward.circle")
                        }
                        .disabled(isWorking)
                    }

                    Button(action: prepareExport) {
                        actionLabel("patch.export", systemImage: "square.and.arrow.up")
                    }
                    .disabled(isWorking)
                } footer: {
                    Text(language.text("patch.apply_footer"))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(item?.project?.name ?? language.text("patch.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isWorking {
                    ProgressView()
                } else if !isWorkspaceProject {
                    Button(language.text("patch.edit")) { showEditor = true }
                        .disabled(item?.project == nil)
                }
            }
        }
        .sheet(isPresented: ) {
            if let item, let project = item.project {
                PatchProjectEditorView(
                    existingProject: project,
                    passwordIsProtected: item.summary.isPasswordProtected
                ) { updatedProject, _ in
                    store.update(project: updatedProject)
                }
            }
        }
        .sheet(item: ) { rule in
            PatchRuleEditorView(rule: rule) { updatedRule in
                updateRule(updatedRule)
            }
        }
        .confirmationDialog(
            language.text("patch.apply_confirm_title"),
            isPresented: ,
            titleVisibility: .visible
        ) {
            Button(language.text("patch.apply")) { apply() }
            Button(language.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(language.text("patch.apply_confirm_message"))
        }
        .confirmationDialog(
            language.text("patch.restore_confirm_title"),
            isPresented: ,
            titleVisibility: .visible
        ) {
            Button(language.text("patch.restore"), role: .destructive) { restore() }
            Button(language.text("common.cancel"), role: .cancel) {}
        }
        .alert(item: ) { alert in
            Alert(
                title: Text(language.text(alert.titleKey)),
                message: Text(alert.message(language: language)),
                dismissButton: .default(Text(language.text("common.ok")))
            )
        }
        .sheet(item: ) { request in
            PatchActivityView(items: [request.url])
                .ignoresSafeArea()
        }
    }

    private func actionLabel(_ key: String, systemImage: String) -> some View {
        Label(language.text(key), systemImage: systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ruleSummary(_ rule: PatchRule) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(rule.bundleID)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(rule.relativePath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Label(rule.replacementFilename, systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(AppTheme.accent)
        }
        .padding(.vertical, 3)
    }

    private func updateRule(_ updatedRule: PatchRule) {
        guard var project = item?.project,
              let index = project.rules.firstIndex(where: { .id == updatedRule.id }) else {
            return
        }
        project.rules[index] = updatedRule
        project.updatedAt = Date()
        do {
            try PatchPackageCodec.validate(project)
            store.update(project: project)
        } catch let error as PatchPackageError {
            actionAlert = PatchStoreAlert(
                titleKey: "common.failed",
                messageKey: error.localizationKey,
                messageArgument: error.localizationArgument
            )
        } catch {
            actionAlert = PatchStoreAlert(
                titleKey: "common.failed",
                messageKey: "patch.error.invalid_project"
            )
        }
    }

    private func apply() {
        guard let item, let baseProject = item.project else { return }
        isWorking = true
        Task.detached(priority: .userInitiated) {
            do {
                let project = item.summary.schemaVersion >= 2
                    ? try PatchProjectLibrary.synchronizeWorkspace(item: item)
                    : baseProject
                _ = try DevicePatchService.apply(project: project)
                await MainActor.run {
                    store.reload()
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.done", messageKey: "patch.applied_message")
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: error.localizationKey,
                        messageArgument: error.localizationArgument
                    )
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.apply")
                }
            }
        }
    }

    private func prepareExport() {
        guard let item else { return }
        isWorking = true
        Task.detached(priority: .userInitiated) {
            do {
                if item.summary.schemaVersion >= 2 {
                    _ = try PatchProjectLibrary.synchronizeWorkspace(item: item)
                }
                await MainActor.run {
                    store.reload()
                    isWorking = false
                    shareRequest = PatchShareRequest(url: item.packageURL)
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: error.localizationKey,
                        messageArgument: error.localizationArgument
                    )
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: "patch.error.invalid_project"
                    )
                }
            }
        }
    }

    private func restore() {
        guard let receipt else { return }
        isWorking = true
        Task.detached(priority: .userInitiated) {
            do {
                try DevicePatchService.restore(receipt: receipt)
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.done", messageKey: "patch.restored_message")
                }
            } catch let error as PatchPackageError {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(
                        titleKey: "common.failed",
                        messageKey: error.localizationKey,
                        messageArgument: error.localizationArgument
                    )
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    actionAlert = PatchStoreAlert(titleKey: "common.failed", messageKey: "patch.error.restore")
                }
            }
        }
    }
}

private struct PatchShareRequest: Identifiable {
    let id = UUID()
    let url: URL
}

private struct PatchActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: Context
    ) {}
}

