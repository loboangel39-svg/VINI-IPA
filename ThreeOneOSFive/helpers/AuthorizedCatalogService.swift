import Foundation
import Combine

/// Single source of truth for authorized app-container catalog.
/// Centralizes refresh/state so views and patch flows share one model.
final class AuthorizedCatalogService: ObservableObject {
    static let shared = AuthorizedCatalogService()

    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isResolving = false
    @Published private(set) var lastError: String?

    private var reloadToken = UUID()
    private(set) var hasLoadedOnce = false
    private let lock = NSLock()

    func ensureLoaded() {
        if !hasLoadedOnce {
            refresh(reason: "initial")
        }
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
        // empty state handled by view (localized)
        DispatchQueue.global(qos: .userInitiated).async {
            let bundleMetadata = ContainerStore.applicationBundleMetadataCatalog()
            let apiApps = ContainerStore.applyingBundleMetadata(
                to: ContainerStore.installedAppsFromAPI(),
                catalog: bundleMetadata
            )
            if apiApps.isEmpty {
                log("catalog: installed-app API unavailable; trying MCM class-2 enumeration...")
            }
            let dynamicIdentifiers = ContainerStore.dynamicAppIdentifiers()
            let mcmApps = ContainerStore.installedAppsFromMCM(
                identifiers: dynamicIdentifiers,
                bundleMetadata: bundleMetadata
            )
            let filesystemApps = ContainerStore.containersFromFilesystem()
            let baseIdentifiedApps = mcmApps + apiApps
            var result = ContainerDiscoveryMerger.merge(
                enumerated: filesystemApps,
                identified: baseIdentifiedApps,
                path: { $0.containerPath }
            )
            log("catalog: merged api=\(apiApps.count), MCM=\(mcmApps.count), filesystem=\(filesystemApps.count) -> \(result.count)")
            result.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

            let preliminary = result.filter { ContainerPresentationPolicy.shouldShow(bundleID: $0.bundleID) }
            DispatchQueue.main.async {
                guard self.reloadToken == requestToken else {
                    log("catalog: discarded phase=preliminary token=\(requestToken.uuidString)")
                    return
                }
                self.apps = preliminary
                self.isLoading = false
            }

            log("wqfiles: provider about_to_run token=\(requestToken.uuidString) filesystem=\(filesystemApps.count)")
            let identities = WQFilesIdentityResolver.resolve(containerPaths: filesystemApps.map(\.containerPath))
            log("wqfiles: provider returned token=\(requestToken.uuidString) identities=\(identities.count)")
            var verifiedApps = WQFilesIdentityMerge.verifiedApps(identities: identities, originalApps: baseIdentifiedApps + filesystemApps)
            let originalPathSet = Set(baseIdentifiedApps.map { ContainerDiscoveryMerger.canonicalPath($0.containerPath) })
            let newPathCount = verifiedApps.filter { !originalPathSet.contains(ContainerDiscoveryMerger.canonicalPath($0.containerPath)) }.count
            log("wqfiles: comparison original=\(baseIdentifiedApps.count), filesystem=\(filesystemApps.count), verified=\(verifiedApps.count), additional=\(newPathCount), unresolved=\(max(0, filesystemApps.count - verifiedApps.count))")

            let identityComparison = WQBundleIdentityCoordinator.evaluate(containerPaths: filesystemApps.map(\.containerPath), original: identities)
            WQBundleIdentityCoordinator.emitDiagnostics(identityComparison, containerCount: filesystemApps.count)
            if !identityComparison.additionalApps.isEmpty {
                verifiedApps = ContainerDiscoveryMerger.merge(enumerated: verifiedApps, identified: identityComparison.additionalApps, path: { $0.containerPath })
            }

            result = ContainerDiscoveryMerger.merge(enumerated: result, identified: verifiedApps, path: { $0.containerPath })
            result.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            DispatchQueue.main.async {
                guard self.reloadToken == requestToken else {
                    log("catalog: discarded phase=provider token=\(requestToken.uuidString)")
                    return
                }
                self.apps = result.filter { ContainerPresentationPolicy.shouldShow(bundleID: $0.bundleID) }
                self.isLoading = false
            }

            let launchServicesIdentifiers = ContainerStore.launchServicesStoreIdentifiers()
            let mhaIdentifiers = MHAIdentifierCatalog.identifiers(
                dynamic: dynamicIdentifiers,
                installed: apiApps.map(\.bundleID),
                research: ContainerStore.researchAppIdentifiers,
                custom: bundleMetadata.keys.sorted(),
                launchServices: launchServicesIdentifiers
            )
            log("catalog: MHA catalog dynamic=\(dynamicIdentifiers.count), installed=\(apiApps.count), research=\(ContainerStore.researchAppIdentifiers.count), LaunchServices=\(launchServicesIdentifiers.count) -> \(mhaIdentifiers.count) candidates")
            let mhaApps = ContainerStore.installedAppsFromMHACandidates(identifiers: mhaIdentifiers, bundleMetadata: bundleMetadata) { discoveredApps in
                var progressiveResult = AppDataCatalogMerger.merge(identified: discoveredApps + baseIdentifiedApps, fallback: [], identifier: { $0.bundleID }, path: { $0.containerPath })
                progressiveResult = progressiveResult.filter { ContainerPresentationPolicy.shouldShow(bundleID: $0.bundleID) }
                progressiveResult.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
                DispatchQueue.main.async {
                    guard self.reloadToken == requestToken else {
                        log("catalog: discarded phase=progressive token=\(requestToken.uuidString)")
                        return
                    }
                    self.apps = progressiveResult
                }
            }

            let allKnownApps = mhaApps + baseIdentifiedApps + verifiedApps
            let identifiedPaths = Set(allKnownApps.map { ContainerDiscoveryMerger.canonicalPath($0.containerPath) })
            let unmatchedFilesystemApps = filesystemApps.filter { !identifiedPaths.contains(ContainerDiscoveryMerger.canonicalPath($0.containerPath)) }
            let inferredFilesystemApps = ContainerStore.inferUnidentifiedApps(in: unmatchedFilesystemApps, knownApps: allKnownApps, launchServicesIdentifiers: Set(launchServicesIdentifiers)).filter {
                ContainerPresentationPolicy.shouldShow(bundleID: $0.bundleID)
            }
            result = AppDataCatalogMerger.merge(identified: allKnownApps, fallback: inferredFilesystemApps, identifier: { $0.bundleID }, path: { $0.containerPath })
            result = result.filter { ContainerPresentationPolicy.shouldShow(bundleID: $0.bundleID) }
            result.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            DispatchQueue.main.async {
                guard self.reloadToken == requestToken else {
                    log("catalog: discarded phase=final token=\(requestToken.uuidString)")
                    return
                }
                self.apps = result
                self.isLoading = false
                self.isResolving = false
                if result.isEmpty {
                    self.lastError = nil
                }
            }
        }
    }

    // Adapter for PatchManager/DevicePatchService: resolve bundle -> container path via unified catalog.
    func resolveContainerPath(bundleID: String) -> String? {
        if let app = apps.first(where: { $0.bundleID == bundleID }) {
            let path = app.containerPath
            if ContainerStore.isApplicationContainerPath(path) { return path }
        }
        // Preserve existing identity checks/path validation behavior.
        return ContainerStore.resolveAppContainerPath(bundleID: bundleID)
    }
}
