// Compile with -D MAC_LAN_TEST. Only unique pasteboards and local socket pairs are used.
import AppKit
import Darwin

func check(_ ok: Bool, _ description: String, line: UInt = #line) {
    guard ok else {
        fputs("FAIL line \(line): \(description)\n", stderr)
        exit(1)
    }
}

func put(_ text: String, on board: NSPasteboard) {
    board.clearContents()
    check(board.setString(text, forType: .string), "write fixture")
}

func sockets(timeout: Duration = .seconds(3), _ body: (Channel, Channel) throws -> Void) throws {
    var pair = [Int32](repeating: -1, count: 2)
    check(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, "socket pair")
    defer { close(pair[0]); close(pair[1]) }
    try body(Channel(input: pair[0], output: pair[0], timeout: timeout),
             Channel(input: pair[1], output: pair[1], timeout: timeout))
}

func transferTests(_ a: NSPasteboard, _ b: NSPasteboard) throws {
    try sockets { left, right in
        let sender = Peer(board: a), listener = Peer(board: b)
        func round() throws {
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                do { try listener.exchange(right, leader: false) }
                catch { check(false, "listener exchange") }
                done.signal()
            }
            try sender.exchange(left, leader: true)
            check(done.wait(timeout: .now() + 4) == .success, "round trip")
        }
        put("before handshake", on: a)
        put("also offline", on: b)
        try round()
        try round()
        check(a.string(forType: .string) == "before handshake" && b.string(forType: .string) == "also offline",
              "changes during SSH startup must not be replayed")

        for (src, dst) in [(a, b), (b, a)] {
            let text = "测试\n\t🧪 " + UUID().uuidString
            put(text, on: src)
            try round()
            check(dst.data(forType: .string) == Data(text.utf8), "exact UTF-8")
            check(dst.string(forType: Payload.quarantine) == "1" && dst.types?.contains(Payload.origin) == true,
                  "received items marked for both clients")
            let counts = [src.changeCount, dst.changeCount]
            try round()
            try round()
            check(counts == [src.changeCount, dst.changeCount], "no echo after acknowledgement")

            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 32, bitsPerPixel: 32)!
            for i in 0..<64 {
                let value = UInt8((i + i / 8).isMultiple(of: 2) ? 0 : 255)
                for channel in 0..<4 { bitmap.bitmapData![4 * i + channel] = channel == 3 ? 255 : value }
            }
            let format: NSPasteboard.PasteboardType = src === a ? .tiff : .png
            let data = bitmap.representation(using: format == .tiff ? .tiff : .png, properties: [:])!
            src.clearContents()
            check(src.setData(data, forType: format), "write image")
            try round()
            func pixels(_ image: Data?) -> Data? {
                guard let data = image, let cg = NSBitmapImageRep(data: data)?.cgImage,
                      cg.width == 8, cg.height == 8,
                      let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return nil }
                context.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
                return Data(bytes: context.data!, count: 256)
            }
            let expected = pixels(data)
            check(expected != nil && pixels(dst.data(forType: .png)) == expected, "RGBA mismatch")
            try round()
        }

        put("local A", on: a)
        put("local B", on: b)
        try round()
        try round()
        check(a.string(forType: .string) == "local A" && b.string(forType: .string) == "local B",
              "simultaneous copies stay local")
        put(String(repeating: "a", count: Payload.maxText), on: a)
        try round()
        check(b.data(forType: .string)?.count == Payload.maxText, "partial socket writes at text limit")
    }

    put("between sessions", on: b)
    let peer = Peer(board: b)
    let count = b.changeCount
    try peer.receive(Packet(generation: 1, expected: nil, offer: nil, accepted: nil), local: nil)
    check(peer.observe() == nil, "fresh session has no pending offer")
    let offer = Payload(id: UUID(), kind: .text, bytes: Data("late".utf8))
    try peer.receive(Packet(generation: 2, expected: count - 1, offer: offer, accepted: nil), local: nil)
    check(b.changeCount == count, "stale generation")
    put("newer", on: b)
    try peer.receive(Packet(generation: 3, expected: count, offer: offer, accepted: nil), local: nil)
    check(b.string(forType: .string) == "newer", "changed after last observation")
    do {
        try Peer(board: b).receive(Packet(generation: 4, expected: b.changeCount, offer: offer, accepted: nil), local: nil)
        check(false, "payload in handshake")
    } catch Failure.invalid {}
    print("PASS bidirectional text, PNG, TIFF, no echo, conflicts, reconnect, stale offers")
}

func exclusionTests(_ board: NSPasteboard) {
    for type in ["com.copybridge.sensitive", "com.copybridge.origin", "com.copybridge.lan.test",
                 "org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType", "com.agilebits.onepassword",
                 "de.petermaurer.TransientPasteboardType", "com.apple.is-remote-clipboard", "public.file-url",
                 "com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-content-type",
                 "org.nspasteboard.AutoGeneratedType"] {
        let item = NSPasteboardItem()
        item.setString("ignored", forType: .string)
        item.setString("1", forType: NSPasteboard.PasteboardType(type))
        board.clearContents()
        check(board.writeObjects([item]), "write exclusion fixture")
        check(Payload.read(board, at: board.changeCount) == nil, "exclusion " + type)
    }
    board.clearContents()
    check(board.writeObjects(["a" as NSString, "b" as NSString]), "multiple items")
    check(Payload.read(board, at: board.changeCount) == nil, "multiple items ignored")
    put(String(repeating: "a", count: Payload.maxText + 1), on: board)
    check(Payload.read(board, at: board.changeCount) == nil, "outgoing text too large")
    let count = board.changeCount
    for bytes in [Data([0xff]), Data([0]), Data(count: Payload.maxText + 1)] {
        let bad = Payload(id: UUID(), kind: .text, bytes: bytes)
        check(bad.publish(to: board, replacing: count) == nil && count == board.changeCount, "invalid text rejected")
    }
    let bad = Payload(id: UUID(), kind: .image, bytes: Data([137, 80, 78, 71, 13, 10, 26, 10]))
    check(bad.publish(to: board, replacing: count) == nil && count == board.changeCount, "invalid PNG rejected")
    print("PASS sensitive, transient, remote, file, multi-item, byte limits, malformed payloads")
}

func transportTests() throws {
    for size in [0, Channel.maxFrame + 1] {
        try sockets { a, b in
            var length = UInt32(size).bigEndian
            check(Darwin.write(a.output, &length, 4) == 4, "header")
            do { _ = try b.read(); check(false, "invalid frame size accepted") }
            catch Failure.invalid {}
        }
    }
    try sockets(timeout: .milliseconds(100)) { a, b in
        do { _ = try b.read(); check(false, "idle channel") }
        catch Failure.disconnected {}
        let large = Payload(id: UUID(), kind: .text, bytes: Data(count: Payload.maxText))
        do {
            try a.write(Packet(generation: 1, expected: 1, offer: large, accepted: nil))
            check(false, "unresponsive peer")
        } catch Failure.disconnected {}
    }
    var retry = Retry()
    check((0..<7).map { _ in retry.next() } == [2, 4, 8, 16, 30, 30, 30], "bounded reconnect")
    print("PASS frame bounds, stalled reader/writer, bounded retries")
}

func configurationTests() throws {
    func ip(_ parts: Int...) -> String { parts.map(String.init).joined(separator: ".") }
    let local = LANAddress(ip(10, 2, 3, 4))!
    let peer = ip(10, 2, 3, 5)
    let remote = Destination(peer, "peer_user")!
    for value in [ip(127, 0, 0, 1), ip(172, 32, 0, 1), ip(10, 2, 3, 255), ip(10, 2, 3, 0),
                  peer + ";", peer + "\n", "-o", "host.invalid", "0" + peer, ""] {
        check(LANAddress(value) == nil, "address grammar")
    }
    for value in ["", "-v", "two words", "a@b", "a\nb", "x;y"] {
        check(Destination(peer, value) == nil, "login grammar")
    }
    for addresses in [[], [remote.address], [LANAddress(ip(10, 2, 8, 2))!]] {
        check((try? remote.sshClient(local: addresses)) == nil, "fail closed outside allowed LAN")
    }
    let connection = "\(peer) 55555 \(local.value) "
    check(LANAddress.validConnection(connection + "22", local: [local]), "direct connection")
    check(!LANAddress.validConnection(connection + "23", local: [local]), "unexpected port")
    check(!LANAddress.validConnection(connection + "22", local: []), "unknown server")
    check(!LANAddress.validConnection("\(ip(10, 2, 4, 5)) 1234 \(local.value) 22", local: [local]), "foreign network")
    let ssh = try remote.sshClient(local: [local])
    let args = ssh.arguments!
    check(args.starts(with: ["-F", "/dev/null"]) && args.contains("ProxyCommand=none") &&
          args.contains("ControlPath=none") && args.contains("ClearAllForwardings=yes") &&
          args.contains("StrictHostKeyChecking=yes") && args.contains("IdentityAgent=none") &&
          args.contains("IdentitiesOnly=yes") && args.contains("BatchMode=yes") &&
          args.contains("IdentityFile=~/.ssh/copybridge_maclan") && args.contains(local.value) &&
          args.suffix(2).first == peer && args.last?.hasSuffix("--relay") == true, "isolated SSH")
    check(Set(ssh.environment!.keys) == ["HOME", "PATH", "LC_ALL"], "child environment")
    // Ask the system client to parse the actual options and exit without connecting.
    let pipe = Pipe()
    ssh.arguments = ["-G"] + args
    ssh.standardInput = FileHandle.nullDevice
    ssh.standardOutput = pipe
    try ssh.run()
    let settings = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: "\n")
    ssh.waitUntilExit()
    check(ssh.terminationStatus == 0 && settings.contains("clearallforwardings yes") &&
          settings.contains("identityagent none") && settings.contains("forwardagent no") &&
          !settings.contains(where: { $0.hasPrefix("proxycommand ") || $0.hasPrefix("proxyjump ") }),
          "effective SSH options")
    for args in [["--listen"], ["--connect", peer, "peer_user"]] {
        let data = try Role(args).agentPlist()
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        let command = plist["ProgramArguments"] as! [String]
        check(plist["Label"] as? String == "local.copybridge.maclan" && command.dropFirst().elementsEqual(args) &&
              plist["KeepAlive"] as? Bool == true && plist["LimitLoadToSessionType"] as? String == "Aqua",
              "LaunchAgent for either role")
    }
    for args in [[], ["--listen", "extra"], ["--connect"], ["--connect", peer, "-bad"]] {
        check((try? Role(args)) == nil, "bad installation parameters")
    }
    print("PASS LAN restrictions, SSH isolation, role validation, LaunchAgent settings")
}

@main
struct Tests {
    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        let a = NSPasteboard.withUniqueName(), b = NSPasteboard.withUniqueName()
        defer { a.releaseGlobally(); b.releaseGlobally() }
        try configurationTests()
        try transportTests()
        try transferTests(a, b)
        exclusionTests(a)
    }
}
