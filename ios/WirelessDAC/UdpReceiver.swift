import Foundation

enum UdpError: Error, LocalizedError {
    case socket(Int32), bind(Int32)
    var errorDescription: String? {
        switch self {
        case .socket(let e): return "socket() gagal (errno \(e))"
        case .bind(let e):   return "bind() gagal (errno \(e)) – port sedang dipakai?"
        }
    }
}

/// Penerima UDP berbasis POSIX socket. Loop recv() berjalan di queue QoS .userInteractive.
final class UdpReceiver {
    private let queue = DispatchQueue(label: "dac.udp.rx", qos: .userInteractive)
    private let lock = NSLock()
    private var _running = false
    private var running: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _running }
        set { lock.lock(); _running = newValue; lock.unlock() }
    }

    func start(port: UInt16, handler: @escaping (UInt32, Data) -> Void) throws {
        stop()
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw UdpError.socket(errno) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var rcvbuf: Int32 = 512 * 1024
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)          // supaya loop bisa berhenti
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: 0)                     // INADDR_ANY
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { let e = errno; close(fd); throw UdpError.bind(e) }

        running = true
        queue.async { [weak self] in
            var buf = [UInt8](repeating: 0, count: 2048)
            while let self = self, self.running {
                let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, 2048, 0) }
                if n < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                    break
                }
                // 4 byte header + payload kelipatan 4 byte (frame stereo 16-bit)
                guard n > 4, (n - 4) % 4 == 0 else { continue }
                let seq = (UInt32(buf[0]) << 24) | (UInt32(buf[1]) << 16) | (UInt32(buf[2]) << 8) | UInt32(buf[3])
                handler(seq, Data(buf[4..<n]))
            }
            close(fd)
        }
    }

    func stop() { running = false }
}
