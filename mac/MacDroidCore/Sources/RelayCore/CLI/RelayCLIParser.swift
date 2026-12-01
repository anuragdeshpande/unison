import Foundation
import MacDroidCore

public enum RelayCLIError: Error, Equatable, Sendable, LocalizedError {
    case invalidArguments(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArguments(let message): return message
        }
    }
}

public enum RelayCLIOperation: Equatable, Sendable {
    case help
    case daemon(port: Int, controlPort: Int, stateDir: URL, advertiseBonjour: Bool)
    case eventsRecent(stateDir: URL, json: Bool)
    case command(command: RelayCommand, stateDir: URL, json: Bool)
}

/// Pure, testable CLI parser covering 100% of Relay parity commands with `--device`, `--all`, `--json`, and `--state-dir`.
public enum RelayCLIParser {
    public static func defaultStateDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Archipelago/Relay", directoryHint: .isDirectory)
    }

    public static let helpText = """
    Relay CLI — Multi-device phone bridge for Archipelago

    Global flags:
      --device <id|name>   Target a specific paired device
      --all                Target all paired devices
      --json               Emit machine-readable JSON
      --state-dir <path>   Override Relay state directory

    Commands:
      status
      pair open | close
      devices list | default <id> | rename <id> <alias> | forget <id>
      files send <path...> | list | cancel <deviceId> <transferId> | retry <deviceId> <transferId>
      notifications list | reply <deviceId> <key> <text> | action <deviceId> <key> <idx> | dismiss <deviceId> <key> | clear | mute <deviceId> <pkg> <on|off>
      clipboard send <text> | send-image <path> | history | copy <deviceId> <itemId> | resend <deviceId> <itemId> | clear
      calls list | answer <deviceId> <callId> | decline <deviceId> <callId> | hangup <deviceId> <callId> | dial <number> | clear-notice <deviceId>
      ring start | stop
      media play | pause | next | previous | seek <ms>
      link open <url>
      extras
      mirror state <deviceId> | start <deviceId> [--max-size 1920] [--fps 60] [--no-audio] | stop <deviceId> | key <deviceId> <key> | text <deviceId> <text> | keyframe <deviceId>
      photos albums <deviceId> | query <deviceId> [--album all] [--kind all|photos|videos] | more <deviceId> | thumbs <deviceId> <ids...> | fetch <deviceId> <photoId> [--cache]
      events
      daemon [--port 0] [--control-port 0] [--no-bonjour]
    """

    public static func parse(_ rawArguments: [String]) throws -> RelayCLIOperation {
        var target: DeviceTarget = .default
        var json = false
        var stateDir = defaultStateDirectory()
        var positionals: [String] = []

        var i = 0
        while i < rawArguments.count {
            let arg = rawArguments[i]
            switch arg {
            case "-h", "--help", "help":
                return .help
            case "--all":
                target = .all
                i += 1
            case "--json":
                json = true
                i += 1
            case "--device":
                guard i + 1 < rawArguments.count else {
                    throw RelayCLIError.invalidArguments("Missing value after --device")
                }
                let val = rawArguments[i + 1]
                target = .named(val)
                i += 2
            case "--state-dir":
                guard i + 1 < rawArguments.count else {
                    throw RelayCLIError.invalidArguments("Missing value after --state-dir")
                }
                stateDir = URL(fileURLWithPath: rawArguments[i + 1], isDirectory: true)
                i += 2
            default:
                positionals.append(arg)
                i += 1
            }
        }

        guard let root = positionals.first else {
            return .help
        }
        let rest = Array(positionals.dropFirst())

        switch root {
        case "status":
            return .command(command: .getHostStatus, stateDir: stateDir, json: json)
        case "events":
            return .eventsRecent(stateDir: stateDir, json: json)
        case "daemon":
            return try parseDaemon(rest, stateDir: stateDir)
        case "pair":
            return .command(command: try parsePair(rest), stateDir: stateDir, json: json)
        case "devices":
            return .command(command: try parseDevices(rest), stateDir: stateDir, json: json)
        case "files":
            return .command(command: try parseFiles(rest, target: target), stateDir: stateDir, json: json)
        case "notifications":
            return .command(command: try parseNotifications(rest, target: target), stateDir: stateDir, json: json)
        case "clipboard":
            return .command(command: try parseClipboard(rest, target: target), stateDir: stateDir, json: json)
        case "calls":
            return .command(command: try parseCalls(rest, target: target), stateDir: stateDir, json: json)
        case "ring":
            return .command(command: try parseRing(rest, target: target), stateDir: stateDir, json: json)
        case "media":
            return .command(command: try parseMedia(rest, target: target), stateDir: stateDir, json: json)
        case "link":
            return .command(command: try parseLink(rest, target: target), stateDir: stateDir, json: json)
        case "extras":
            return .command(command: .getExtrasState(target: target), stateDir: stateDir, json: json)
        case "mirror":
            return .command(command: try parseMirror(rest), stateDir: stateDir, json: json)
        case "photos":
            return .command(command: try parsePhotos(rest), stateDir: stateDir, json: json)
        default:
            throw RelayCLIError.invalidArguments("Unknown command '\(root)'. Run `relay --help`.")
        }
    }

    private static func parseDaemon(_ args: [String], stateDir: URL) throws -> RelayCLIOperation {
        var port = 0
        var controlPort = 0
        var bonjour = true
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--port":
                guard i + 1 < args.count, let v = Int(args[i + 1]) else {
                    throw RelayCLIError.invalidArguments("Invalid --port value")
                }
                port = v
                i += 2
            case "--control-port":
                guard i + 1 < args.count, let v = Int(args[i + 1]) else {
                    throw RelayCLIError.invalidArguments("Invalid --control-port value")
                }
                controlPort = v
                i += 2
            case "--no-bonjour":
                bonjour = false
                i += 1
            default:
                throw RelayCLIError.invalidArguments("Unknown daemon flag '\(args[i])'")
            }
        }
        return .daemon(port: port, controlPort: controlPort, stateDir: stateDir, advertiseBonjour: bonjour)
    }

    private static func parsePair(_ args: [String]) throws -> RelayCommand {
        switch args.first {
        case "open": return .openPairingWindow
        case "close": return .closePairingWindow
        default: throw RelayCLIError.invalidArguments("Usage: relay pair open | close")
        }
    }

    private static func parseDevices(_ args: [String]) throws -> RelayCommand {
        switch args.first {
        case "list", nil:
            return .listDevices
        case "default":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay devices default <deviceId>") }
            return .setDefaultDevice(deviceId: args[1])
        case "rename":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay devices rename <deviceId> <alias>") }
            return .renameDevice(deviceId: args[1], alias: args[2])
        case "forget":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay devices forget <deviceId>") }
            return .forgetDevice(deviceId: args[1])
        default:
            throw RelayCLIError.invalidArguments("Unknown devices subcommand '\(args.first ?? "")'")
        }
    }

    private static func parseFiles(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "send":
            let paths = Array(args.dropFirst())
            guard !paths.isEmpty else { throw RelayCLIError.invalidArguments("Usage: relay files send <path...>") }
            return .sendFiles(target: target, paths: paths)
        case "list", nil:
            return .listTransfers(target: target)
        case "cancel":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay files cancel <deviceId> <transferId>") }
            return .cancelTransfer(deviceId: args[1], transferId: args[2])
        case "retry":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay files retry <deviceId> <transferId>") }
            return .retryTransfer(deviceId: args[1], transferId: args[2])
        default:
            throw RelayCLIError.invalidArguments("Unknown files subcommand '\(args.first ?? "")'")
        }
    }

    private static func parseNotifications(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "list", nil:
            return .listNotifications(target: target)
        case "reply":
            guard args.count >= 4 else { throw RelayCLIError.invalidArguments("Usage: relay notifications reply <deviceId> <key> <text>") }
            return .replyNotification(deviceId: args[1], key: args[2], text: args.dropFirst(3).joined(separator: " "))
        case "action":
            guard args.count >= 4, let idx = Int(args[3]) else {
                throw RelayCLIError.invalidArguments("Usage: relay notifications action <deviceId> <key> <index>")
            }
            return .triggerNotificationAction(deviceId: args[1], key: args[2], actionIndex: idx)
        case "dismiss":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay notifications dismiss <deviceId> <key>") }
            return .dismissNotification(deviceId: args[1], key: args[2])
        case "clear":
            return .clearAllNotifications(target: target)
        case "mute":
            guard args.count >= 4 else { throw RelayCLIError.invalidArguments("Usage: relay notifications mute <deviceId> <package> <on|off>") }
            return .muteNotificationApp(deviceId: args[1], packageName: args[2], muted: args[3] == "on" || args[3] == "true")
        default:
            throw RelayCLIError.invalidArguments("Unknown notifications subcommand '\(args.first ?? "")'")
        }
    }

    private static func parseClipboard(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "send":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay clipboard send <text>") }
            return .sendClipboardText(target: target, text: args.dropFirst().joined(separator: " "))
        case "send-image":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay clipboard send-image <path>") }
            return .sendClipboardImage(target: target, path: args[1])
        case "history", nil:
            return .listClipboardHistory(target: target)
        case "copy":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay clipboard copy <deviceId> <itemId>") }
            return .copyClipboardItem(deviceId: args[1], itemId: args[2])
        case "resend":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay clipboard resend <deviceId> <itemId>") }
            return .resendClipboardItem(deviceId: args[1], itemId: args[2])
        case "clear":
            return .clearClipboardHistory(target: target)
        default:
            throw RelayCLIError.invalidArguments("Unknown clipboard subcommand '\(args.first ?? "")'")
        }
    }

    private static func parseCalls(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "list", nil:
            return .listCalls(target: target)
        case "answer":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay calls answer <deviceId> <callId>") }
            return .callAction(deviceId: args[1], callId: args[2], action: .answer)
        case "decline":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay calls decline <deviceId> <callId>") }
            return .callAction(deviceId: args[1], callId: args[2], action: .decline)
        case "hangup":
            guard args.count >= 3 else { throw RelayCLIError.invalidArguments("Usage: relay calls hangup <deviceId> <callId>") }
            return .callAction(deviceId: args[1], callId: args[2], action: .hangUp)
        case "dial":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay calls dial <number>") }
            return .dial(target: target, number: args[1])
        case "clear-notice":
            guard args.count >= 2 else { throw RelayCLIError.invalidArguments("Usage: relay calls clear-notice <deviceId>") }
            return .clearCallNotice(deviceId: args[1])
        default:
            throw RelayCLIError.invalidArguments("Unknown calls subcommand '\(args.first ?? "")'")
        }
    }

    private static func parseRing(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "start": return .ring(target: target, start: true)
        case "stop": return .ring(target: target, start: false)
        default: throw RelayCLIError.invalidArguments("Usage: relay ring start | stop")
        }
    }

    private static func parseMedia(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        switch args.first {
        case "play": return .mediaCommand(target: target, command: .play, positionMs: nil)
        case "pause": return .mediaCommand(target: target, command: .pause, positionMs: nil)
        case "next": return .mediaCommand(target: target, command: .next, positionMs: nil)
        case "previous": return .mediaCommand(target: target, command: .previous, positionMs: nil)
        case "seek":
            guard args.count >= 2, let ms = Int64(args[1]) else {
                throw RelayCLIError.invalidArguments("Usage: relay media seek <positionMs>")
            }
            return .mediaCommand(target: target, command: .seek, positionMs: ms)
        default:
            throw RelayCLIError.invalidArguments("Usage: relay media play|pause|next|previous|seek <ms>")
        }
    }

    private static func parseLink(_ args: [String], target: DeviceTarget) throws -> RelayCommand {
        guard args.first == "open", args.count >= 2 else {
            throw RelayCLIError.invalidArguments("Usage: relay link open <url>")
        }
        return .openLink(target: target, url: args[1])
    }

    private static func parseMirror(_ args: [String]) throws -> RelayCommand {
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

    private static func parsePhotos(_ args: [String]) throws -> RelayCommand {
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
}
