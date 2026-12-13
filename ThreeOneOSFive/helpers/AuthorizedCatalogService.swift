import Foundation
import Combine

/// Unified authorized catalog (single source = enumerated app-data containers).
/// Inventory comes from container enumeration (native WQFiles-like source);
/// identity is resolved per container. InstalledApp is presentation-only.
final class AuthorizedCatalogService: ObservableObject {
    static let shared = AuthorizedCatalogService()

    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isResolving = false
    @Published private(set) var lastError: String?

    private var reloadToken = UUID()
    private(set) var hasLoadedOnce = false

    func ensureLoaded() {
        if !hasLoadedOnce { refresh(reason: "initial") }
    }

    func refresh(reason: String = "manual") {
        let requestToken = UUID()
        reloadToken = requestToken
        hasLoadedOnce = true
        if #available(iOS 26.0, *) {
            wq_enumerate_invalidate()
            wq_display_names_reset_miss()
        }
        WQFilesIdentityResolver.logExperimentalAppGroupStatus()
        log("catalog: reload start reason=\(reason) token=\(requestToken.uuidString) enabled=\(WQFilesIdentityResolver.isEnabled)")
        DispatchQueue.main.async {
            self.isLoading = true
            self.isResolving = true
            self.lastError = nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            // Single source of truth: enumerated authorized app-data containers.
            let inventory = ContainerStore.containersFromFilesystem()
            let inventoryPaths = inventory.map(\.containerPath)
            log("catalog: inventory containers=\(inventory.count)")

            let identities = WQFilesIdentityResolver.resolve(containerPaths: inventoryPaths)
            log("wqfiles: provider returned token=\(requestToken.uuidString) identities=\(identities.count)")

            // Single resolution pass: identity resolver + same-container metadata fallback.
            var resolved = WQFilesIdentityMerge.verifiedApps(identities: identities, originalApps: inventory)
            let resolvedPaths = Set(resolved.map { ContainerDiscoveryMerger.canonicalPath($0.containerPath) })
            var unresolvedCount = 0
            for item in inventory {
                let canonical = ContainerDiscoveryMerger.canonicalPath(item.containerPath)
                guard !resolvedPaths.contains(canonical) else { continue }
                if let metadata = ContainerStore.readContainerMetadata(containerPath: item.containerPath) {
                    let bundleID = metadata.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !bundleID.isEmpty, UUID(uuidString: bundleID) == nil {
                        let name = metadata.displayName.isEmpty ? bundleID : metadata.displayName
                        resolved.append(InstalledApp(bundleID: bundleID, name: name, containerPath: canonical, version: "", icon: item.icon))
                        continue
                    }
                }
                unresolvedCount += 1
            }
            log("catalog: resolved=\(resolved.count) unresolved=\(unresolvedCount) token=\(requestToken.uuidString)")

            let deduped = AppDataCatalogMerger.merge(
                identified: resolved,
                fallback: [],
                identifier: { $0.bundleID },
                path: { $0.containerPath }
            )
            var result = deduped.filter { ContainerPresentationPolicy.shouldShow(bundleID: $0.bundleID) }
            result.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

            DispatchQueue.main.async {
                guard self.reloadToken == requestToken else {
                    log("catalog: discarded token=\(requestToken.uuidString)")
                    return
                }
                self.apps = result
                self.isLoading = false
                self.isResolving = false
                self.lastError = nil
            }
        }
    }

    /// Patch Manager adapter: prefer unified catalog; keep original validation/fallback.
    func resolveContainerPath(bundleID: String) -> String? {
        if let app = apps.first(where: { $0.bundleID == bundleID }) {
            let path = app.containerPath
            if ContainerStore.isApplicationContainerPath(path) { return path }
        }
        return ContainerStore.resolveAppContainerPath(bundleID: bundleID)
    }
}
