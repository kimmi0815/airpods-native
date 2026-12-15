import AirPodsNative
import Darwin
import Foundation
import PodSensors

struct StreamOptions {
    var accel = RawIMU.Rate.hz400
    var gyro = RawIMU.Rate.hz200
    var sensor = RawIMU.Selection.both
    var reconnect = false

    init?(_ args: [String]) {
        let rates: [String: RawIMU.Rate] = ["50": .hz50, "200": .hz200, "250": .hz250, "400": .hz400, "800": .hz800]
        var seen = Set<String>()
        for arg in args {
            let parts = arg.components(separatedBy: "=")
            let name = parts[0]
            guard seen.insert(name).inserted else { return nil }
            if arg == "--reconnect" { reconnect = true; continue }
            guard parts.count == 2 else { return nil }
            switch name {
            case "--accel-hz": guard let rate = rates[parts[1]] else { return nil }; accel = rate
            case "--gyro-hz": guard let rate = rates[parts[1]] else { return nil }; gyro = rate
            case "--sensor": guard let selection = RawIMU.Selection(rawValue: parts[1]) else { return nil }; sensor = selection
            default: return nil
            }
        }
    }
}

private final class StopRequest {
    private let lock = NSLock()
    private var requested = false
    func stop() { lock.withLock { requested = true } }
    var isSet: Bool { lock.withLock { requested } }

    // Only one reader owns this parser. The startup check hands it to the worker.
    private let command = Array("stop\n".utf8)
    private var matched = 0

    private func readInput() {
        var buf = [UInt8](repeating: 0, count: 512)
        let count = read(STDIN_FILENO, &buf, buf.count)
        if count < 0 && errno == EINTR { return }
        guard count > 0 else { stop(); return }
        for byte in buf.prefix(count) {
            if matched < command.count && byte == command[matched] {
                matched += 1
                if matched == command.count { stop(); return }
            } else {
                matched = byte == 10 ? 0 : command.count
            }
        }
    }

    func consumePendingInput() {
        var fd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        if poll(&fd, 1, 0) > 0 { readInput() }
    }

    func watchInput() {
        while !isSet { readInput() }
    }
}

// Preserve the archive encoder. Only the continuous CLI adds these decoded fields.
struct StreamRow: Encodable {
    let report: MotionReport
    enum Fields: CodingKey { case counter16, reportedTemperatureCelsius }
    func encode(to encoder: Encoder) throws {
        try report.encode(to: encoder)
        var fields = encoder.container(keyedBy: Fields.self)
        try fields.encode(report.counter16, forKey: .counter16)
        try fields.encode(report.reportedTemperatureCelsius, forKey: .reportedTemperatureCelsius)
    }
}

private func writeRow(_ data: Data, stop: StopRequest) -> Bool {
    data.withUnsafeBytes { bytes in
        var sent = 0
        while sent < bytes.count {
            let n = write(STDOUT_FILENO, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
            if n > 0 { sent += n; continue }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if stop.isSet { return true }
                var fd = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
                _ = poll(&fd, 1, 20)
                continue
            }
            return false
        }
        return true
    }
}

func runIMUStream(_ args: [String]) -> Int32 {
    func statusLine(_ status: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: status) {
            try? FileHandle.standardError.write(contentsOf: data + Data([10]))
        }
    }
    guard let options = StreamOptions(args), let address = ProcessInfo.processInfo.environment["PODS_ADDRESS"],
          !address.isEmpty else { statusLine(["stage": "invalidArguments"]); return 64 }

    let stop = StopRequest()
    signal(SIGPIPE, SIG_IGN)
    let signals = [SIGTERM, SIGINT].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { stop.stop() }
        source.activate()
        return source
    }
    defer { signals.forEach { $0.cancel() } }
    // Consume already pending EOF/commands before looking up or reconnecting a peer.
    stop.consumePendingInput()
    DispatchQueue.global().async { stop.watchInput() }
    let flags = fcntl(STDOUT_FILENO, F_GETFL)
    guard flags >= 0, fcntl(STDOUT_FILENO, F_SETFL, flags | O_NONBLOCK) == 0 else {
        statusLine(["stage": "outputFailed"]); return 2
    }
    defer { _ = fcntl(STDOUT_FILENO, F_SETFL, flags) }
    let encoder = JSONEncoder()
    var outputFailed = false
    var status = RawIMU.stream(pairedAddress: address, rate: options.accel, selection: options.sensor,
                               gyroRate: options.gyro, reconnect: options.reconnect, shouldStop: { stop.isSet }) { report in
        guard !stop.isSet else { return }
        guard let data = try? encoder.encode(StreamRow(report: report)), writeRow(data + Data([10]), stop: stop) else {
            outputFailed = true
            stop.stop()
            return
        }
    }
    if outputFailed { status["stage"] = "outputFailed" }
    statusLine(status)
    let attempted = status["stopAttempts"] as? Int ?? 0
    return status["stage"] as? String == "stopped"
        && (status["stopWrites"] as? Int ?? 0) == attempted ? 0 : 2
}
