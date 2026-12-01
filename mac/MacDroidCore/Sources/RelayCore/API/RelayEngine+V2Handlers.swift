import Foundation
import MacDroidCore

extension RelayEngine {
    func executeV2ExtensionCommand(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .capturePhoto(let target, let destinationFolder, let lens):
            let entities = try await requireTargets(target)
            var result: [String: RelayCaptureSession] = [:]
            for entity in entities {
                result[entity.id] = try await entity.extensions.requestCameraCapture(
                    destinationFolder: destinationFolder,
                    lens: lens
                )
            }
            return .captureStarted(result)

        case .cancelPhotoCapture(let deviceId, let requestId):
            let entity = try await requireEntity(deviceId)
            await entity.extensions.cancelCameraCapture(requestId: requestId)
            return .ok

        case .getExtensionsState(let target):
            let entities = try await requireTargets(target)
            var result: [String: DeviceExtensionsSnapshot] = [:]
            for entity in entities {
                result[entity.id] = await entity.extensions.currentState
            }
            return .extensionsState(result)

        case .getWallpaper(let target):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.extensions.refreshWallpaper()
            }
            var result: [String: DeviceExtensionsSnapshot] = [:]
            for entity in entities {
                result[entity.id] = await entity.extensions.currentState
            }
            return .extensionsState(result)

        case .setSftpEnabled(let target, let enable):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.extensions.setSftpEnabled(enable)
            }
            return .ok

        case .startWebcam(let deviceId, let lens, let width, let height, let fps):
            let entity = try await requireEntity(deviceId)
            await entity.extensions.startWebcam(lens: lens, width: width, height: height, fps: fps)
            return .ok

        case .stopWebcam(let deviceId):
            let entity = try await requireEntity(deviceId)
            await entity.extensions.stopWebcam()
            return .ok

        case .configureWebcam(let deviceId, let lens, let torch):
            let entity = try await requireEntity(deviceId)
            await entity.extensions.configureWebcam(lens: lens, torch: torch)
            return .ok

        case .refreshAdb(let target):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.extensions.refreshAdbStatus()
            }
            return .ok

        case .openAdbSetup(let target):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.extensions.openAdbSetupOnPhone()
            }
            return .ok

        case .pairAdb(let deviceId, let ip, let pairingPort, let code, let connectPort):
            let entity = try await requireEntity(deviceId)
            let output = await entity.extensions.pairAndConnectAdb(
                ip: ip,
                pairingPort: pairingPort,
                code: code,
                connectPort: connectPort
            )
            return .message(output)

        case .setMacSharedFolders(let folders):
            let entities = await registry.resolve(target: .all)
            for entity in entities {
                await entity.extensions.setMacSharedFolders(folders)
            }
            return .ok

        default:
            throw RelayError.invalidInput("Unsupported v2 extension command")
        }
    }
}
