import Foundation
import CPulseAtomics
import CoreAudio

/// Single-producer / single-consumer lock-free ring of mono Float32 samples.
/// The `write*` methods are real-time safe: no locks, no allocation, no ARC traffic
/// on the hot path beyond the `self` reference you already hold.
public final class SPSCFloatRing: @unchecked Sendable {
    public let raw: OpaquePointer

    public init(capacity: Int) {
        guard let r = pd_ring_create(UInt64(max(capacity, 1024))) else {
            fatalError("SPSCFloatRing: allocation failed")
        }
        raw = r
    }

    deinit { pd_ring_destroy(raw) }

    public var capacity: Int { Int(pd_ring_capacity(raw)) }

    // MARK: Producer (real-time safe)

    @inline(__always) @discardableResult
    public func write(_ src: UnsafePointer<Float>, count: Int) -> Int {
        Int(pd_ring_write(raw, src, UInt64(count)))
    }

    /// Downmixes a Float32 AudioBufferList (interleaved or planar) to mono.
    @inline(__always) @discardableResult
    public func writeDownmix(_ abl: UnsafePointer<AudioBufferList>, frames: Int) -> Int {
        Int(pd_ring_write_downmix_abl(raw, abl, UInt64(frames)))
    }

    @inline(__always) @discardableResult
    public func writeDownmix(interleaved src: UnsafePointer<Float>, frames: Int, channels: Int) -> Int {
        Int(pd_ring_write_downmix_interleaved(raw, src, UInt64(frames), UInt32(channels)))
    }

    @inline(__always) @discardableResult
    public func writeDownmix(interleavedInt16 src: UnsafePointer<Int16>, frames: Int, channels: Int) -> Int {
        Int(pd_ring_write_downmix_interleaved_i16(raw, src, UInt64(frames), UInt32(channels)))
    }

    // MARK: Consumer

    public var available: Int { Int(pd_ring_available(raw)) }

    @discardableResult
    public func read(into dst: UnsafeMutablePointer<Float>, count: Int) -> Int {
        Int(pd_ring_read(raw, dst, UInt64(count)))
    }

    @discardableResult
    public func skip(_ count: Int) -> Int { Int(pd_ring_skip(raw, UInt64(count))) }

    /// Total samples ever written (monotonic sample index of the producer).
    public var totalWritten: UInt64 { pd_ring_total_written(raw) }
    /// Total samples ever read (monotonic sample index of the consumer).
    public var totalRead: UInt64 { pd_ring_total_read(raw) }
    public var dropped: UInt64 { pd_ring_dropped(raw) }

    /// Only call while no producer/consumer is running.
    public func reset() { pd_ring_reset(raw) }
}

/// Publishes a trivially-copyable value from ONE writer thread to ANY number of
/// reader threads without locks (seqlock). Readers always get a consistent copy.
public final class SeqLockBox<Value: BitwiseCopyable>: @unchecked Sendable {
    private let raw: OpaquePointer

    public init(_ initial: Value) {
        guard let s = pd_seqlock_create(MemoryLayout<Value>.size) else {
            fatalError("SeqLockBox: allocation failed")
        }
        raw = s
        write(initial)
    }

    deinit { pd_seqlock_destroy(raw) }

    /// Single writer only. Real-time safe.
    @inline(__always)
    public func write(_ value: Value) {
        withUnsafePointer(to: value) { pd_seqlock_write(raw, UnsafeRawPointer($0)) }
    }

    /// Any thread. Lock-free (retries while a write is in progress).
    @inline(__always)
    public func read() -> Value {
        withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { buf in
            pd_seqlock_read(raw, UnsafeMutableRawPointer(buf.baseAddress!))
            return buf.baseAddress!.pointee
        }
    }

    /// Bumps by 2 on every write; use to detect "new value since last read".
    public var version: UInt64 { pd_seqlock_version(raw) }
}

/// A 64-bit atomic integer (acquire/release semantics). Real-time safe.
public final class AtomicU64: @unchecked Sendable {
    private let p: UnsafeMutablePointer<UInt64>
    public init(_ v: UInt64 = 0) {
        p = .allocate(capacity: 1)
        p.initialize(to: v)
    }
    deinit { p.deallocate() }
    @inline(__always) public func load() -> UInt64 { pd_atomic_load_u64(p) }
    @inline(__always) public func store(_ v: UInt64) { pd_atomic_store_u64(p, v) }
    @inline(__always) @discardableResult public func add(_ v: UInt64) -> UInt64 { pd_atomic_add_u64(p, v) }
    @inline(__always) @discardableResult public func exchange(_ v: UInt64) -> UInt64 { pd_atomic_exchange_u64(p, v) }
    @inline(__always) public func compareExchange(expected: UInt64, desired: UInt64) -> Bool {
        pd_atomic_cas_u64(p, expected, desired)
    }
}

/// Atomic Double stored as its bit pattern.
public final class AtomicDouble: @unchecked Sendable {
    private let a: AtomicU64
    public init(_ v: Double = 0) { a = AtomicU64(v.bitPattern) }
    @inline(__always) public func load() -> Double { Double(bitPattern: a.load()) }
    @inline(__always) public func store(_ v: Double) { a.store(v.bitPattern) }
}

/// Atomic Bool.
public final class AtomicBool: @unchecked Sendable {
    private let a: AtomicU64
    public init(_ v: Bool = false) { a = AtomicU64(v ? 1 : 0) }
    @inline(__always) public func load() -> Bool { a.load() != 0 }
    @inline(__always) public func store(_ v: Bool) { a.store(v ? 1 : 0) }
}
