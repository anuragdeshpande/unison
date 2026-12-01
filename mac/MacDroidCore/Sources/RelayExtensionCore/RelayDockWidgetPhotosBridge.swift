import Foundation
import MacDroidCore
import RelayCore

extension RelayExtensionController {
    static let initialPhotoBatchSize = 18
    static let photoBatchIncrement = 24

    func touchPhotoCacheActivity() {
        photoCacheExpiryTask?.cancel()
        let ttlMinutes = max(1, settingsStore.current.photoCacheTTLMinutes)
        photoCacheExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ttlMinutes * 60))
            guard !Task.isCancelled else { return }
            await self?.expirePhotoCacheToFirstBatch()
        }
    }

    func expirePhotoCacheToFirstBatch() async {
        await purgeDiskPhotoCaches()
        photoPrefetchedIds.removeAll()
        dockPhotoVisibleLimit = Self.initialPhotoBatchSize
        let devices = await engine.currentSnapshots()
        if let targetId = resolvedTargetId(from: settingsStore.current, devices: devices),
           let entity = await engine.registry.entity(id: targetId) {
            let items = await entity.photos.state.items
            if !items.isEmpty {
                let firstBatch = Array(items.prefix(Self.initialPhotoBatchSize).map(\.id))
                await requestThumbnailsInBatches(firstBatch, photosClient: entity.photos)
            }
        }
        try? await publishDockWidget()
    }

    func clearPhotoCacheNow() async {
        photoCacheExpiryTask?.cancel()
        photoCacheExpiryTask = nil
        await purgeDiskPhotoCaches()
        photoPrefetchedIds.removeAll()
        dockPhotoVisibleLimit = Self.initialPhotoBatchSize
        dockStatusNotice = "Cleared cached photo thumbnails."
        try? await publishDockWidget()
        try? await publishSettingsPane()
    }

    private func purgeDiskPhotoCaches() async {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dragDir = caches.appending(path: "com.archipelago.relay/photo-drag", directoryHint: .isDirectory)
        try? fm.removeItem(at: dragDir)

        for device in await engine.currentSnapshots() {
            if let entity = await engine.registry.entity(id: device.id) {
                let stateDir = await entity.stateDirectory
                for sub in ["PhotoThumbs", "PhotoFiles"] {
                    let dir = stateDir.appending(path: sub, directoryHint: .isDirectory)
                    if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                        for entry in entries { try? fm.removeItem(at: entry) }
                    }
                }
            }
        }
    }

    func triggerPhotosWarmupForActiveDevice() async {
        touchPhotoCacheActivity()
        let devices = await engine.currentSnapshots()
        guard let targetId = resolvedTargetId(from: settingsStore.current, devices: devices),
              let entity = await engine.registry.entity(id: targetId) else {
            return
        }
        await ensurePhotoObservationStarted(for: entity)
        await entity.photos.refreshIfNeeded()
        let items = await entity.photos.state.items
        if !items.isEmpty {
            let visibleIds = Array(items.prefix(dockPhotoVisibleLimit).map(\.id))
            await requestThumbnailsInBatches(visibleIds, photosClient: entity.photos)
        }
    }

    func loadMoreDockPhotos(deviceId: String) async {
        touchPhotoCacheActivity()
        dockPhotoVisibleLimit += Self.photoBatchIncrement
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        let state = await entity.photos.state
        if dockPhotoVisibleLimit > state.items.count && state.hasMore {
            await entity.photos.loadMore()
        }
        let updatedItems = await entity.photos.state.items
        if !updatedItems.isEmpty {
            let visibleIds = Array(updatedItems.prefix(dockPhotoVisibleLimit).map(\.id))
            await requestThumbnailsInBatches(visibleIds, photosClient: entity.photos)
        }
        try? await publishDockWidget()
    }

    func ensurePhotoObservationStarted(for entity: DeviceEntity) async {
        let deviceId = entity.id
        guard photoObserverTasks[deviceId] == nil else { return }
        let photosClient = await entity.photos

        photoObserverTasks[deviceId] = Task { [weak self, weak entity] in
            guard let self, let entity else { return }
            let states = photosClient.states
            let events = photosClient.events

            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await state in states {
                        if Task.isCancelled { break }
                        let limit = await self.dockPhotoVisibleLimit
                        if state.supported && state.items.isEmpty && !state.loading {
                            await photosClient.refreshIfNeeded()
                        } else if !state.items.isEmpty {
                            let targetIds = Array(state.items.prefix(limit).map(\.id))
                            await self.requestThumbnailsInBatches(targetIds, photosClient: photosClient)
                            await self.prefetchOriginalsForDrag(Array(state.items.prefix(6)), entity: entity)
                        }
                        await self.schedulePhotoDockRefresh()
                    }
                }
                group.addTask {
                    for await _ in events {
                        if Task.isCancelled { break }
                        await self.schedulePhotoDockRefresh()
                    }
                }
            }
        }
    }

    private func requestThumbnailsInBatches(_ ids: [String], photosClient: PhotosClient) async {
        let batchSize = PhotosClient.thumbBatch
        guard !ids.isEmpty else { return }
        var index = 0
        while index < ids.count {
            let end = min(index + batchSize, ids.count)
            await photosClient.requestThumbnails(Array(ids[index..<end]))
            index = end
        }
    }

    private func prefetchOriginalsForDrag(_ items: [PhotoItem], entity: DeviceEntity) async {
        for item in items {
            let key = "\(entity.id):\(item.id)"
            guard !photoPrefetchedIds.contains(key) else { continue }
            photoPrefetchedIds.insert(key)
            if await entity.photos.cachedOriginalURL(for: item.id) == nil {
                _ = await entity.photos.fetchFile(item.id, toCache: true)
            }
        }
    }

    private func schedulePhotoDockRefresh() {
        photoEventPublishTask?.cancel()
        photoEventPublishTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            try? await self?.publishDockWidget()
        }
    }

    func collectDockPhotoState(
        for entity: DeviceEntity
    ) async -> (count: Int, loading: Bool, accessDenied: Bool, hasMore: Bool, tiles: [RelayDockPhotoTile]) {
        let state = await entity.photos.state
        var tiles: [RelayDockPhotoTile] = []

        for item in state.items.prefix(dockPhotoVisibleLimit) {
            guard let thumbURL = await entity.photos.cachedThumbnailURL(for: item.id) else {
                continue
            }
            let thumbPath = thumbURL.path(percentEncoded: false)
            let dragPath: String
            if let origURL = await entity.photos.cachedOriginalURL(for: item.id) {
                dragPath = origURL.path(percentEncoded: false)
            } else {
                dragPath = ensureNamedDragAlias(photoId: item.id, name: item.name, sourceURL: thumbURL) ?? thumbPath
            }
            tiles.append(RelayDockPhotoTile(
                id: item.id,
                name: item.name,
                thumbnailPath: thumbPath,
                dragFilePath: dragPath
            ))
        }

        var diskTotal = 0
        if tiles.isEmpty {
            let thumbsDir = await entity.stateDirectory.appending(path: "PhotoThumbs", directoryHint: .isDirectory)
            if let files = try? FileManager.default.contentsOfDirectory(
                at: thumbsDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) {
                let sorted = files
                    .filter { ["jpg", "jpeg", "png", "heic"].contains($0.pathExtension.lowercased()) }
                    .sorted { lhs, rhs in
                        let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        return ld > rd
                    }
                diskTotal = sorted.count
                for file in sorted.prefix(dockPhotoVisibleLimit) {
                    let id = file.deletingPathExtension().lastPathComponent
                    let thumbPath = file.path(percentEncoded: false)
                    let dragPath = ensureNamedDragAlias(photoId: id, name: file.lastPathComponent, sourceURL: file) ?? thumbPath
                    tiles.append(RelayDockPhotoTile(
                        id: id,
                        name: file.lastPathComponent,
                        thumbnailPath: thumbPath,
                        dragFilePath: dragPath
                    ))
                }
            }
        }

        let accessDenied = (state.access == .some(.none))
        let totalCount = max(state.items.count, max(diskTotal, tiles.count))
        let hasMore = totalCount > tiles.count || state.hasMore
        return (totalCount, state.loading, accessDenied, hasMore, tiles)
    }

    func openDockPhotoPreview(deviceId: String, photoId: String) async {
        touchPhotoCacheActivity()
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        switch await entity.photos.fetchFile(photoId, toCache: true) {
        case .success(let url):
            openFileURL(url)
            dockStatusNotice = nil
        case .failure:
            if let thumbURL = await entity.photos.cachedThumbnailURL(for: photoId) {
                openFileURL(thumbURL)
                dockStatusNotice = "Opened cached preview."
            } else {
                let fallback = await entity.stateDirectory
                    .appending(path: "PhotoThumbs", directoryHint: .isDirectory)
                    .appending(path: "\(photoId).jpg")
                if FileManager.default.fileExists(atPath: fallback.path(percentEncoded: false)) {
                    openFileURL(fallback)
                    dockStatusNotice = "Opened cached preview."
                } else {
                    dockStatusNotice = "Could not fetch photo from phone."
                }
            }
        }
    }

    func downloadDockPhoto(deviceId: String, photoId: String) async {
        touchPhotoCacheActivity()
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        let policy = await entity.record.policy
        let destRoot = (policy.receiveFolderPath?.isEmpty == false)
            ? URL(fileURLWithPath: policy.receiveFolderPath!, isDirectory: true)
            : URL(fileURLWithPath: NSHomeDirectory() + "/Downloads", isDirectory: true)

        var sourceURL: URL?
        switch await entity.photos.fetchFile(photoId, toCache: true) {
        case .success(let url):
            sourceURL = url
        case .failure:
            if let orig = await entity.photos.cachedOriginalURL(for: photoId) {
                sourceURL = orig
            } else {
                sourceURL = await entity.photos.cachedThumbnailURL(for: photoId)
            }
        }
        guard let src = sourceURL else {
            dockStatusNotice = "Could not download photo from phone."
            return
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: destRoot, withIntermediateDirectories: true)
        let items = await entity.photos.state.items
        let rawName = items.first(where: { $0.id == photoId })?.name ?? src.lastPathComponent
        let baseName = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "photo-\(photoId).jpg" : rawName
        var destURL = destRoot.appending(path: baseName)
        if fm.fileExists(atPath: destURL.path(percentEncoded: false)) {
            let stem = destURL.deletingPathExtension().lastPathComponent
            let ext = destURL.pathExtension
            destURL = destRoot.appending(path: "\(stem)-\(Int(Date().timeIntervalSince1970))\(ext.isEmpty ? ".jpg" : ".\(ext)")")
        }
        do {
            try fm.copyItem(at: src, to: destURL)
            dockStatusNotice = "Saved \(destURL.lastPathComponent) to \(destRoot.lastPathComponent)."
        } catch {
            dockStatusNotice = "Download failed: \(error.localizedDescription)"
        }
    }

    private func ensureNamedDragAlias(photoId: String, name: String, sourceURL: URL) -> String? {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = caches.appending(path: "com.archipelago.relay/photo-drag", directoryHint: .isDirectory)
        let rawName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBase = (rawName.isEmpty ? "photo-\(photoId)" : rawName)
            .replacingOccurrences(of: "/", with: "-")
        let finalName = (URL(fileURLWithPath: cleanBase).pathExtension.isEmpty) ? "\(cleanBase).jpg" : cleanBase
        let destURL = dir.appending(path: "\(photoId)-\(finalName)")
        let destPath = destURL.path(percentEncoded: false)
        if fm.fileExists(atPath: destPath) {
            return destPath
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try fm.copyItem(at: sourceURL, to: destURL)
            return destPath
        } catch {
            return nil
        }
    }
}
