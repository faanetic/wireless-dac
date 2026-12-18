import Foundation

struct JitterStats {
    var received = 0, lost = 0, late = 0, underruns = 0, overflows = 0, resets = 0
    var depth = 0, target = 0
}

enum JitterResult {
    case packet(Data)   // paket berikutnya sesuai urutan
    case lost           // paket hilang -> pemutar menyisipkan hening
    case notReady       // sedang mengisi buffer awal / underrun
}

/// Jitter buffer berbasis sequenceNumber (UInt32, wrap-around aman).
/// - Mengurutkan ulang paket yang tertukar.
/// - Menunggu `target` paket sebelum mulai memutar (priming).
/// - Underrun -> priming ulang. Overflow (drift clock) -> buang paket tertua.
final class JitterBuffer {
    private let capacity = 128
    private var slots: [Data?]
    private var slotSeq: [UInt32]
    private let lock = NSLock()
    private var nextSeq: UInt32 = 0
    private var highest: UInt32 = 0
    private var started = false
    private var primed = false
    private var target: Int
    private var stats = JitterStats()
    private var lastPush = ProcessInfo.processInfo.systemUptime

    init(targetDepth: Int) {
        target = targetDepth
        slots = [Data?](repeating: nil, count: capacity)
        slotSeq = [UInt32](repeating: 0, count: capacity)
    }

    func setTarget(_ n: Int) { lock.lock(); target = max(2, min(n, 48)); lock.unlock() }
    func reset() { lock.lock(); clearLocked(); stats = JitterStats(); lock.unlock() }

    func snapshot() -> JitterStats {
        lock.lock(); defer { lock.unlock() }
        var s = stats; s.depth = depthLocked(); s.target = target
        return s
    }

    func push(seq: UInt32, payload: Data) {
        lock.lock(); defer { lock.unlock() }
        stats.received += 1
        lastPush = ProcessInfo.processInfo.systemUptime

        if !started {
            restartLocked(at: seq, counted: false)
        } else {
            let diff = Int32(bitPattern: seq &- nextSeq)
            if diff < 0 {
                if diff > -Int32(capacity) { stats.late += 1; return }   // sudah lewat -> buang
                restartLocked(at: seq, counted: true)                    // sender restart
            } else if diff >= Int32(capacity) {
                restartLocked(at: seq, counted: true)                    // lompatan besar
            }
        }

        let idx = Int(seq % UInt32(capacity))
        slots[idx] = payload
        slotSeq[idx] = seq
        if Int32(bitPattern: seq &- highest) > 0 { highest = seq }

        // Overflow: buffer terlalu penuh (mis. clock Android lebih cepat) -> loncat maju.
        if depthLocked() > target * 2 + 8 {
            let newNext = highest &- UInt32(target) &+ 1
            var s = nextSeq
            while s != newNext { slots[Int(s % UInt32(capacity))] = nil; s &+= 1 }
            nextSeq = newNext
            stats.overflows += 1
        }
    }

    func pop() -> JitterResult {
        lock.lock(); defer { lock.unlock() }
        guard started else { return .notReady }
        // Stream berhenti > 1 detik -> reset total (siap untuk sesi baru).
        if ProcessInfo.processInfo.systemUptime - lastPush > 1.0 { clearLocked(); return .notReady }

        let depth = depthLocked()
        if !primed {
            if depth >= target { primed = true } else { return .notReady }
        }
        if depth == 0 { primed = false; stats.underruns += 1; return .notReady }

        let idx = Int(nextSeq % UInt32(capacity))
        if let d = slots[idx], slotSeq[idx] == nextSeq {
            slots[idx] = nil
            nextSeq &+= 1
            return .packet(d)
        }
        nextSeq &+= 1            // paket berikutnya sudah ada, tapi yang ini tidak -> hilang
        stats.lost += 1
        return .lost
    }

    // MARK: - private
    private func depthLocked() -> Int {
        max(0, Int(Int32(bitPattern: highest &- nextSeq &+ 1)))
    }
    private func clearLocked() {
        for i in 0..<capacity { slots[i] = nil }
        started = false; primed = false
    }
    private func restartLocked(at seq: UInt32, counted: Bool) {
        for i in 0..<capacity { slots[i] = nil }
        nextSeq = seq; highest = seq; started = true; primed = false
        if counted { stats.resets += 1 }
    }
}
