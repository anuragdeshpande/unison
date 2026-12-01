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
}
