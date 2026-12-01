import Foundation
import MacDroidCore

extension RelayCLIParser {
    static func parseMirror(_ args: [String]) throws -> RelayCommand {
        switch args.first {
        case "state":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay mirror state <deviceId>") }
            return .getMirrorState(deviceId: args[1])
        case "start":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay mirror start <deviceId>") }
            var maxSize = MirrorOptions.sharp
            var fps = 60
            var audio = true
            var i = 2
            while i < args.count {
                switch args[i] {
                case "--max-size":
                    guard i + 1 < args.count, let v = Int(args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --max-size") }
                    maxSize = v; i += 2
                case "--fps":
                    guard i + 1 < args.count, let v = Int(args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --fps") }
                    fps = v; i += 2
                case "--no-audio":
                    audio = false; i += 1
                default:
                    throw RelayCLIError.invalidArguments("Unknown mirror start flag '\(args[i])'")
                }
            }
            return .startMirror(deviceId: args[1], maxSize: maxSize, fps: fps, audio: audio)
        case "stop":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay mirror stop <deviceId>") }
            return .stopMirror(deviceId: args[1])
        case "key":
            guard args.count >= 3, let key = InputKeyName(rawValue: args[2]) else {
                throw RelayCLIError.invalidArguments("Usage: relay mirror key <deviceId> <back|home|recents|volumeUp|volumeDown|power|backspace>")
            }
            return .sendMirrorInput(deviceId: args[1], input: .key(key))
        case "text":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay mirror text <deviceId> <text>") }
            return .sendMirrorInput(deviceId: args[1], input: .text(args.dropFirst(2).joined(separator: " ")))
        case "keyframe":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay mirror keyframe <deviceId>") }
            return .sendMirrorInput(deviceId: args[1], input: .requestKeyframe)
        default:
            throw RelayCLIError.invalidArguments("Unknown mirror subcommand '\(args.first ?? "")'")
        }
    }

    static func parsePhotos(_ args: [String]) throws -> RelayCommand {
        switch args.first {
        case "albums":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay photos albums <deviceId>") }
            return .listPhotoAlbums(deviceId: args[1])
        case "query":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay photos query <deviceId>") }
            var albumId = "all"
            var kind: PhotoKindFilter = .all
            var i = 2
            while i < args.count {
                switch args[i] {
                case "--album":
                    guard i + 1 < args.count else { throw RelayCLIError.invalidArguments("Missing --album value") }
                    albumId = args[i + 1]; i += 2
                case "--kind":
                    guard i + 1 < args.count, let parsed = PhotoKindFilter(rawValue: args[i + 1]) else {
                        throw RelayCLIError.invalidArguments("Invalid --kind (all|photos|videos)")
                    }
                    kind = parsed; i += 2
                default:
                    throw RelayCLIError.invalidArguments("Unknown photos query flag '\(args[i])'")
                }
            }
            return .queryPhotos(deviceId: args[1], albumId: albumId, kind: kind)
        case "more":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay photos more <deviceId>") }
            return .loadMorePhotos(deviceId: args[1])
        case "thumbs":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay photos thumbs <deviceId> <id...>") }
            return .requestPhotoThumbnails(deviceId: args[1], ids: Array(args.dropFirst(2)))
        case "fetch":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay photos fetch <deviceId> <photoId> [--cache]") }
            return .fetchPhoto(deviceId: args[1], photoId: args[2], toCache: args.contains("--cache"))
        default:
            throw RelayCLIError.invalidArguments("Unknown photos subcommand '\(args.first ?? "")'")
        }
    }

    static func parseFinder(
        _ args: [String],
        target: DeviceTarget,
        stateDir: URL,
        explicitStateDir: URL?,
        json: Bool
    ) throws -> RelayCLIOperation {
        switch args.first {
        case "install":
            var binaryPath: String?
            var servicesDir: URL?
            var i = 1
            while i < args.count {
                switch args[i] {
                case "--binary":
                    guard i + 1 < args.count else { throw RelayCLIError.invalidArguments("Missing --binary value") }
                    binaryPath = args[i + 1]; i += 2
                case "--services-dir":
                    guard i + 1 < args.count else { throw RelayCLIError.invalidArguments("Missing --services-dir value") }
                    servicesDir = URL(fileURLWithPath: args[i + 1], isDirectory: true); i += 2
                default:
                    throw RelayCLIError.invalidArguments("Unknown finder install flag '\(args[i])'")
                }
            }
            return .finderInstall(binaryPath: binaryPath, servicesDir: servicesDir, stateDir: explicitStateDir, json: json)

        case "uninstall":
            let servicesDir = try parseServicesDirFlag(Array(args.dropFirst()))
            return .finderUninstall(servicesDir: servicesDir, json: json)

        case "status", nil:
            let servicesDir = try parseServicesDirFlag(Array(args.dropFirst()))
            return .finderStatus(servicesDir: servicesDir, json: json)

        case "send":
            let paths = Array(args.dropFirst())
            guard !paths.isEmpty else {
                throw RelayCLIError.invalidArguments("Usage: relay finder send <path...>")
            }
            return .finderSend(target: target, paths: paths, stateDir: stateDir, json: json)

        default:
            throw RelayCLIError.invalidArguments("Unknown finder subcommand '\(args.first ?? "")'")
        }
    }

    private static func parseServicesDirFlag(_ args: [String]) throws -> URL? {
        var servicesDir: URL?
        var i = 0
        while i < args.count {
            if args[i] == "--services-dir", i + 1 < args.count {
                servicesDir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
                i += 2
            } else {
                throw RelayCLIError.invalidArguments("Unknown flag '\(args[i])'")
            }
        }
        return servicesDir
    }

    static func parseCamera(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "capture":
            var dest = NSHomeDirectory() + "/Downloads"
            var lens: CameraLens? = .back
            var i = 1
            while i < args.count {
                switch args[i] {
                case "--dest":
                    guard i + 1 < args.count else { throw RelayCLIError.invalidArguments("Missing --dest value") }
                    dest = args[i + 1]; i += 2
                case "--lens":
                    guard i + 1 < args.count, let parsed = CameraLens(rawValue: args[i + 1]) else {
                        throw RelayCLIError.invalidArguments("Invalid --lens (back|front)")
                    }
                    lens = parsed; i += 2
                default:
                    throw RelayCLIError.invalidArguments("Unknown camera capture flag '\(args[i])'")
                }
            }
            return .capturePhoto(target: target, destinationFolder: dest, lens: lens)
        case "cancel":
            guard args.count >= 3 else {
                throw RelayCLIError.invalidArguments("Usage: relay camera cancel <deviceId> <requestId>")
            }
            return .cancelPhotoCapture(deviceId: args[1], requestId: args[2])
        default:
            throw RelayCLIError.invalidArguments("Usage: relay camera capture --dest <folder> [--lens back|front] | cancel <deviceId> <requestId>")
        }
    }

    static func parseWallpaper(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "get", nil:
            return .getWallpaper(target: target)
        default:
            throw RelayCLIError.invalidArguments("Usage: relay wallpaper get")
        }
    }

    static func parseSftp(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "status", nil:
            return .getExtensionsState(target: target)
        case "enable":
            return .setSftpEnabled(target: target, enable: true)
        case "disable":
            return .setSftpEnabled(target: target, enable: false)
        default:
            throw RelayCLIError.invalidArguments("Usage: relay sftp status | enable | disable")
        }
    }

    static func parseWebcam(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "status", nil:
            return .getExtensionsState(target: target)
        case "start":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay webcam start <deviceId>") }
            var lens: CameraLens? = .back
            var width = 1280
            var height = 720
            var fps = 30
            var i = 2
            while i < args.count {
                switch args[i] {
                case "--lens":
                    guard i + 1 < args.count, let l = CameraLens(rawValue: args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --lens") }
                    lens = l; i += 2
                case "--width":
                    guard i + 1 < args.count, let w = Int(args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --width") }
                    width = w; i += 2
                case "--height":
                    guard i + 1 < args.count, let h = Int(args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --height") }
                    height = h; i += 2
                case "--fps":
                    guard i + 1 < args.count, let f = Int(args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --fps") }
                    fps = f; i += 2
                default:
                    throw RelayCLIError.invalidArguments("Unknown webcam flag '\(args[i])'")
                }
            }
            return .startWebcam(deviceId: args[1], lens: lens, width: width, height: height, fps: fps)
        case "stop":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay webcam stop <deviceId>") }
            return .stopWebcam(deviceId: args[1])
        case "lens":
            guard args.count >= 3, let l = CameraLens(rawValue: args[2]) else {
                throw RelayCLIError.invalidArguments("Usage: relay webcam lens <deviceId> <back|front>")
            }
            return .configureWebcam(deviceId: args[1], lens: l, torch: nil)
        case "torch":
            guard args.count >= 3 else {
                throw RelayCLIError.invalidArguments("Usage: relay webcam torch <deviceId> <on|off>")
            }
            return .configureWebcam(deviceId: args[1], lens: nil, torch: args[2] == "on")
        default:
            throw RelayCLIError.invalidArguments("Usage: relay webcam status | start | stop | lens | torch")
        }
    }

    static func parseAdb(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "status", nil:
            return .refreshAdb(target: target)
        case "setup":
            return .openAdbSetup(target: target)
        case "pair":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay adb pair <deviceId> --code <digits> [--port <port>]") }
            var ip: String?
            var pairingPort: Int?
            var connectPort: Int?
            var code: String?
            var i = 2
            while i < args.count {
                switch args[i] {
                case "--ip":
                    guard i + 1 < args.count else { throw RelayCLIError.invalidArguments("Missing --ip value") }
                    ip = args[i + 1]; i += 2
                case "--port":
                    guard i + 1 < args.count, let p = Int(args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --port") }
                    pairingPort = p; i += 2
                case "--connect-port":
                    guard i + 1 < args.count, let p = Int(args[i + 1]) else { throw RelayCLIError.invalidArguments("Invalid --connect-port") }
                    connectPort = p; i += 2
                case "--code":
                    guard i + 1 < args.count else { throw RelayCLIError.invalidArguments("Missing --code value") }
                    code = args[i + 1]; i += 2
                default:
                    throw RelayCLIError.invalidArguments("Unknown adb pair flag '\(args[i])'")
                }
            }
            return .pairAdb(deviceId: args[1], ip: ip, pairingPort: pairingPort, code: code, connectPort: connectPort)
        case "connect":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay adb connect <deviceId>") }
            return .pairAdb(deviceId: args[1], ip: nil, pairingPort: nil, code: nil, connectPort: nil)
        default:
            throw RelayCLIError.invalidArguments("Usage: relay adb status | setup | pair | connect")
        }
    }

    static func parseMacShares(_ args: [String], stateDir: URL, json: Bool) throws -> RelayCLIOperation {
        switch args.first {
        case "list", nil:
            return .macSharesList(stateDir: stateDir, json: json)
        case "add":
            guard args.count >= 2 else {
                throw RelayCLIError.invalidArguments("Usage: relay mac-shares add <path> [--mode read-only|write-only]")
            }
            let path = args[1]
            var mode: MacFolderAccessMode = .readOnly
            var i = 2
            while i < args.count {
                if args[i] == "--mode", i + 1 < args.count {
                    mode = try parseFolderAccessMode(args[i + 1])
                    i += 2
                } else {
                    throw RelayCLIError.invalidArguments("Unknown flag '\(args[i])'")
                }
            }
            return .macSharesAdd(path: path, mode: mode, stateDir: stateDir, json: json)
        case "set-mode":
            guard args.count >= 3 else {
                throw RelayCLIError.invalidArguments("Usage: relay mac-shares set-mode <id|path> <read-only|write-only>")
            }
            let mode = try parseFolderAccessMode(args[2])
            return .macSharesSetMode(idOrPath: args[1], mode: mode, stateDir: stateDir, json: json)
        case "remove":
            guard args.count >= 2 else {
                throw RelayCLIError.invalidArguments("Usage: relay mac-shares remove <id|path>")
            }
            return .macSharesRemove(idOrPath: args[1], stateDir: stateDir, json: json)
        default:
            throw RelayCLIError.invalidArguments("Usage: relay mac-shares list | add | set-mode | remove")
        }
    }

    static func parseSettings(_ args: [String], stateDir: URL, json: Bool) throws -> RelayCLIOperation {
        switch args.first {
        case "photo-cache-ttl":
            if args.count == 1 {
                return .photoCacheTTLGet(stateDir: stateDir, json: json)
            }
            guard args.count == 2, let minutes = Int(args[1]), minutes >= 1 else {
                throw RelayCLIError.invalidArguments("Usage: relay settings photo-cache-ttl [minutes]")
            }
            return .photoCacheTTLSet(minutes: minutes, stateDir: stateDir, json: json)
        default:
            throw RelayCLIError.invalidArguments("Usage: relay settings photo-cache-ttl [minutes]")
        }
    }

    private static func parseFolderAccessMode(_ raw: String) throws -> MacFolderAccessMode {
        switch raw.lowercased() {
        case "read", "read-only", "readonly", "ro":
            return .readOnly
        case "write", "write-only", "writeonly", "wo":
            return .writeOnly
        default:
            throw RelayCLIError.invalidArguments("Invalid access mode '\(raw)'. Expected 'read-only' or 'write-only'.")
        }
    }
}
