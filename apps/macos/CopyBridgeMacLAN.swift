import AppKit
import Darwin

let home = FileManager.default.homeDirectoryForCurrentUser
let root = home.appendingPathComponent("Library/Application Support/CopyBridgeMacLAN")
let socketPath = "session.sock"
let label = "local.copybridge.maclan"
let executable = "Applications/CopyBridgeMacLAN.app/Contents/MacOS/CopyBridgeMacLAN"

func log(_ event: String) {
    print("\(ISO8601DateFormatter().string(from: Date())) \(event)")
    fflush(stdout)
}

struct LANAddress: Equatable {
    let value: String
    let prefix: ArraySlice<UInt8>

    init?(_ value: String) {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = fields.compactMap { UInt8($0) }
        guard fields.count == 4, bytes.count == 4, bytes.map(String.init).joined(separator: ".") == value,
              bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
                || (bytes[0] == 192 && bytes[1] == 168),
              (1...254).contains(bytes[3]) else { return nil }
        self.value = value
        prefix = bytes.prefix(3)
    }

    func matches(_ other: LANAddress) -> Bool {
        prefix == other.prefix && value != other.value
    }

    // Only use a live Ethernet/Wi-Fi interface, never a tunnel or loopback address.
    static func localAddresses() -> [LANAddress] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let start = first else { return [] }
        defer { freeifaddrs(first) }
        var addresses: [LANAddress] = []
        for ptr in sequence(first: start, next: { $0.pointee.ifa_next }) {
            let item = ptr.pointee
            guard let raw = item.ifa_addr, raw.pointee.sa_family == AF_INET,
                  String(cString: item.ifa_name).hasPrefix("en"),
                  item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  item.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(raw, socklen_t(raw.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0, let address = LANAddress(String(cString: host)) {
                addresses.append(address)
            }
        }
        return addresses
    }

    static func validConnection(_ value: String, local: [LANAddress]) -> Bool {
        let fields = value.split(separator: " ")
        guard fields.count == 4, fields[3] == "22",
              let port = UInt16(fields[1]), port > 0,
              let client = LANAddress(String(fields[0])), let server = LANAddress(String(fields[2])) else {
            return false
        }
        return local.contains(server) && !local.contains(client) && server.matches(client)
    }
}

struct Destination {
    let address: LANAddress
    let user: String

    init?(_ ip: String, _ user: String) {
        guard let address = LANAddress(ip), (1...64).contains(user.utf8.count),
              user.first != "-", user.first != ".",
              user.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { return nil }
        self.address = address
        self.user = user
    }

    func sshClient(local: [LANAddress]) throws -> Process {
        guard !local.contains(address), let source = local.first(where: address.matches) else {
            throw Failure.noLAN
        }
        // Do not load aliases, proxy/jump rules, control sockets or credentials from other sessions.
        let ssh = Process()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        ssh.standardError = FileHandle.nullDevice
        ssh.arguments = [
            "-F", "/dev/null", "-4", "-T", "-b", source.value, "-p", "22", "-l", user,
            "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
            "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
            "-o", "GlobalKnownHostsFile=/dev/null", "-o", "UserKnownHostsFile=~/.ssh/copybridge_maclan_known_hosts",
            "-o", "IdentityFile=~/.ssh/copybridge_maclan", "-o", "IdentitiesOnly=yes",
            "-o", "IdentityAgent=none", "-o", "PreferredAuthentications=publickey",
            "-o", "ServerAliveInterval=4", "-o", "ServerAliveCountMax=2",
            "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
            "-o", "ProxyCommand=none", "-o", "ControlPath=none", address.value,
            "exec \"$HOME/\(executable)\" --relay"
        ]
        return ssh
    }
}

struct Retry {
    private var delay: UInt32 = 2
    mutating func next() -> UInt32 {
        defer { delay = min(30, delay * 2) }
        return delay
    }
}

enum Role {
    case listen
    case connect(Destination)

    init(_ args: [String]) throws {
        if args == ["--listen"] {
            self = .listen
        } else if args.count == 3, args[0] == "--connect", let destination = Destination(args[1], args[2]) {
            self = .connect(destination)
        } else { throw Failure.invalid }
    }

    func agentPlist() throws -> Data {
        var args = [home.appendingPathComponent(executable).path]
        switch self {
        case .listen: args.append("--listen")
        case .connect(let peer): args += ["--connect", peer.address.value, peer.user]
        }
        let plist: [String: Any] = [
            "Label": label, "ProgramArguments": args, "RunAtLoad": true, "KeepAlive": true,
            "LimitLoadToSessionType": "Aqua", "ThrottleInterval": 3,
            "StandardOutPath": root.appendingPathComponent("events.log").path,
            "StandardErrorPath": root.appendingPathComponent("error.log").path
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}

#if !MAC_LAN_TEST
// A long home path can exceed sockaddr_un.sun_path. Both processes use the
// same private working directory, keeping the actual socket name short.
func enterPrivateDirectory() throws {
    var info = stat()
    guard chdir(root.path) == 0, stat(".", &info) == 0, info.st_uid == getuid(),
          info.st_mode & 0o077 == 0 else { throw Failure.unavailable }
}

// This command runs under SSH. Only the listener in the Aqua session accesses AppKit's pasteboard.
func relay() throws {
    guard let connection = ProcessInfo.processInfo.environment["SSH_CONNECTION"],
          LANAddress.validConnection(connection, local: LANAddress.localAddresses()) else {
        throw Failure.unavailable
    }
    try enterPrivateDirectory()
    let args = [strdup("nc"), strdup("-U"), strdup(socketPath), nil]
    defer { args.forEach { free($0) } }
    args.withUnsafeBufferPointer { _ = execv("/usr/bin/nc", $0.baseAddress!) }
    throw Failure.unavailable
}

func listenForPeer() throws {
    try enterPrivateDirectory()
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure.unavailable }
    defer { close(fd); unlink(socketPath) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let size = MemoryLayout<sockaddr_un>.size
    addr.sun_len = UInt8(size)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: socketPath.utf8) }
    unlink(socketPath)
    let result = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(size)) }
    }
    guard result == 0, listen(fd, 2) == 0 else { throw Failure.unavailable }
    log("LISTEN")
    while true {
        let client = accept(fd, nil, nil)
        if client < 0 && errno == EINTR { continue }
        guard client >= 0 else { throw Failure.disconnected }
        defer { close(client) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { continue }
        do {
            try Peer(board: .general).run(Channel(input: client, output: client), leader: false)
        } catch { log("DISCONNECTED") }
    }
}

func connect(_ destination: Destination, retry: inout Retry) throws {
    let ssh = try destination.sshClient(local: LANAddress.localAddresses())
    let outgoing = Pipe(), incoming = Pipe()
    ssh.standardInput = outgoing
    ssh.standardOutput = incoming
    try ssh.run()
    defer {
        try? outgoing.fileHandleForWriting.close()
        try? incoming.fileHandleForReading.close()
        if ssh.isRunning { ssh.terminate() }
        ssh.waitUntilExit()
    }
    let pipe = try Channel(input: incoming.fileHandleForReading.fileDescriptor,
                           output: outgoing.fileHandleForWriting.fileDescriptor)
    let peer = Peer(board: .general)
    try peer.exchange(pipe, leader: true)
    retry = Retry()
    try peer.run(pipe, leader: true)
}

@main
struct MacLAN {
    static func main() {
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            if args == ["--relay"] { try relay(); return }
            if args.first == "--print-agent" {
                let role = try Role(Array(args.dropFirst()))
                FileHandle.standardOutput.write(try role.agentPlist())
                return
            }
            let role = try Role(args)
            let lock = open(root.appendingPathComponent("instance.lock").path,
                            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.unavailable }
            switch role {
            case .listen: try listenForPeer()
            case .connect(let destination):
                var retry = Retry()
                while true {
                    autoreleasepool {
                        do { try connect(destination, retry: &retry) }
                        catch Failure.noLAN { log("NO_MATCHING_LAN") }
                        catch { log("DISCONNECTED") }
                    }
                    sleep(retry.next())
                }
            }
        } catch {
            fputs("Mac LAN unavailable. Check role, private IPv4 address, login name and installation.\n", stderr)
            exit(2)
        }
    }
}
#endif
