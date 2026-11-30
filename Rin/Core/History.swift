import Foundation

enum Metric: Int, CaseIterable, Codable {
    case cpu, cpuUser, cpuSystem, gpu, memory, memoryPressure, swap
    case netDown, netUp, diskRead, diskWrite, battery
    case cpuTemp, gpuTemp, fan, power
    // The last five are no longer recorded; they keep their places so saved history still lines up.
    case charging, gpuRenderer, gpuTiler, videoDecode, videoEncode, fps
}

enum TimeRange: String, CaseIterable, Identifiable {
    case m5, m30, h1, h24, d7, d30

    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .m5: return 300
        case .m30: return 1800
        case .h1: return 3600
        case .h24: return 86_400
        case .d7: return 604_800
        case .d30: return 2_592_000
        }
    }

    var title: String {
        switch self {
        case .m5: return L10n.Range.m5
        case .m30: return L10n.Range.m30
        case .h1: return L10n.Range.h1
        case .h24: return L10n.Range.h24
        case .d7: return L10n.Range.d7
        case .d30: return L10n.Range.d30
        }
    }
}

struct ChartPoint: Identifiable, Equatable {
    var date: Date
    var value: Double
    var id: Date { date }
}

/// Aggregated history bucket (one minute or five minutes).
struct HistoryBucket: Codable {
    var start: TimeInterval
    var avg: [Float]
    var max: [Float]
    /// Busiest processes at the bucket's highest CPU sample, for the peak lookback.
    var top: [PeakProcess]
}

struct PeakMarker: Identifiable, Equatable {
    var date: Date
    var value: Double
    var top: [PeakProcess]
    var id: Date { date }
}

/// Raw samples for the short ranges plus minute / five-minute buckets for 24 h and 7 days.
/// Buckets persist across launches; raw samples are memory only.
final class History {
    private static let rawCapacity = 3600
    private static let minuteCapacity = 1440
    private static let fiveCapacity = 2016
    private let metricCount = Metric.allCases.count

    private var rawDates: [Date] = []
    private var raw: [[Float]]
    private(set) var minutes: [HistoryBucket] = []
    private(set) var fives: [HistoryBucket] = []

    private var minuteAcc = Accumulator(span: 60)
    private var fiveAcc = Accumulator(span: 300)
    /// Set by tests: where its files go, written even with persistence off.
    private let folder: URL?
    private var journalSize: UInt64 = 0

    private struct Accumulator {
        let span: TimeInterval
        var start: TimeInterval = 0
        /// Samples in the bucket, and per metric how many were read: a module that wasn't read
        /// for part of the bucket (switched off, or only watched while a view was open) leaves
        /// those samples out instead of counting them as zero.
        var count = 0
        var counts: [Int] = []
        var sum: [Double] = []
        var max: [Float] = []
        var topCPU: Float = -1
        var top: [PeakProcess] = []

        mutating func reset(at start: TimeInterval, metrics: Int) {
            self.start = start
            count = 0
            counts = [Int](repeating: 0, count: metrics)
            sum = [Double](repeating: 0, count: metrics)
            max = [Float](repeating: -.greatestFiniteMagnitude, count: metrics)
            topCPU = -1
            top = []
        }

        /// A metric with no reading in the bucket is NaN in both, a gap in the charts.
        func bucket() -> HistoryBucket {
            HistoryBucket(start: start,
                          avg: sum.indices.map { counts[$0] > 0 ? Float(sum[$0] / Double(counts[$0])) : .nan },
                          max: max.indices.map { counts[$0] > 0 ? max[$0] : .nan },
                          top: top)
        }
    }

    /// Only a write creates the folder: a read that made an empty "Rin" folder would make the
    /// rename from Hum skip moving the old one over.
    private var directory: URL {
        folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Rin", isDirectory: true)
    }
    /// Everything as of the last save.
    private var fileURL: URL { directory.appendingPathComponent("history.plist") }
    /// Each bucket finished since the last save, appended as it closes, so the history on disk is
    /// never more than a minute behind without rewriting the whole file (1–2 MB) to get there.
    private var journalURL: URL { directory.appendingPathComponent("history.journal") }
    /// About a day of buckets (some 600 bytes each); past it a save folds them into the plist.
    private static let journalLimit: UInt64 = 1_000_000
    private var writes: Bool { folder != nil || SettingsStore.persistenceEnabled }

    private struct Stored: Codable {
        var minutes: [HistoryBucket]
        var fives: [HistoryBucket]
    }

    /// Which list a journal record belongs to.
    private enum Span: UInt8 { case minute = 0, five = 1 }

    init(folder: URL? = nil) {
        raw = [[Float]](repeating: [], count: Metric.allCases.count)
        self.folder = folder
        // Unit tests start from nothing unless they give it a folder; snapshots still read it (they only never write).
        if folder != nil || !RinMain.isRunningTests { load() }
    }

    // MARK: Recording

    func record(_ s: Snapshot) {
        var values = [Float](repeating: .nan, count: metricCount)
        // Modules switched off record nothing, so their charts show a gap rather than zeros.
        let on = { s.monitored.contains($0) || s.recorded.contains($0) }
        if on(.cpu) {
            values[Metric.cpu.rawValue] = Float(s.cpu.total * 100)
            values[Metric.cpuUser.rawValue] = Float(s.cpu.user * 100)
            values[Metric.cpuSystem.rawValue] = Float(s.cpu.system * 100)
        }
        if on(.gpu) {
            values[Metric.gpu.rawValue] = Float(s.gpu.utilization * 100)
        }
        if on(.memory) {
            values[Metric.memory.rawValue] = Float(s.memory.usedFraction * 100)
            values[Metric.memoryPressure.rawValue] = Float(s.memory.pressureLevel * 100)
            values[Metric.swap.rawValue] = Float(Double(s.memory.swapUsed) / 1_073_741_824)
        }
        if on(.network) {
            values[Metric.netDown.rawValue] = Float(s.network.down)
            values[Metric.netUp.rawValue] = Float(s.network.up)
        }
        if on(.disk) {
            values[Metric.diskRead.rawValue] = Float(s.disk.read)
            values[Metric.diskWrite.rawValue] = Float(s.disk.write)
        }
        if on(.battery), s.battery.hasBattery {
            values[Metric.battery.rawValue] = Float(s.battery.level * 100)
            values[Metric.charging.rawValue] = s.battery.isCharging ? 1 : 0
        }
        if on(.sensors) {
            if let t = s.sensors.cpuAverage { values[Metric.cpuTemp.rawValue] = Float(t) }
            if let t = s.sensors.value(.gpu) { values[Metric.gpuTemp.rawValue] = Float(t) }
            if let f = s.sensors.fans.first { values[Metric.fan.rawValue] = Float(f.rpm) }
            if let p = s.sensors.systemPower { values[Metric.power.rawValue] = Float(p) }
        }

        rawDates.append(s.date)
        for i in 0..<metricCount { raw[i].append(values[i]) }
        if rawDates.count > Self.rawCapacity {
            let drop = rawDates.count - Self.rawCapacity
            rawDates.removeFirst(drop)
            for i in 0..<metricCount { raw[i].removeFirst(drop) }
        }

        let t = s.date.timeIntervalSince1970
        accumulate(&minuteAcc, values: values, t: t, top: s.topCPUNow) {
            minutes.append($0); trim(&minutes, Self.minuteCapacity); journal($0, .minute)
        }
        accumulate(&fiveAcc, values: values, t: t, top: s.topCPUNow) {
            fives.append($0); trim(&fives, Self.fiveCapacity); journal($0, .five)
        }
    }

    private func trim(_ list: inout [HistoryBucket], _ capacity: Int) {
        if list.count > capacity { list.removeFirst(list.count - capacity) }
    }

    private func accumulate(_ acc: inout Accumulator, values: [Float], t: TimeInterval, top: [PeakProcess], emit: (HistoryBucket) -> Void) {
        let start = (t / acc.span).rounded(.down) * acc.span
        if acc.sum.isEmpty { acc.reset(at: start, metrics: metricCount) }
        if start != acc.start {
            if acc.count > 0 { emit(acc.bucket()) }
            acc.reset(at: start, metrics: metricCount)
        }
        acc.count += 1
        for i in 0..<metricCount where !values[i].isNaN {
            acc.counts[i] += 1
            acc.sum[i] += Double(values[i])
            acc.max[i] = Swift.max(acc.max[i], values[i])
        }
        let cpu = values[Metric.cpu.rawValue]
        if cpu > acc.topCPU {
            acc.topCPU = cpu
            acc.top = top
        }
    }

    // MARK: Queries

    /// Points for a chart, at most ~`maxPoints` (raw ranges are averaged down when dense).
    func downloadShare(_ down: Double) -> Double { share(down, of: .netDown) }
    func uploadShare(_ up: Double) -> Double { share(up, of: .netUp) }

    /// A speed has no natural 100%: how much of its own last hour's peak this one is, with a floor so a quiet line stays low.
    private func share(_ rate: Double, of metric: Metric) -> Double {
        rate / max(points(metric, range: .h1).map(\.value).max() ?? 0, rate, 10_000)
    }

    func points(_ metric: Metric, range: TimeRange, now: Date = Date(), maxPoints: Int = 300) -> [ChartPoint] {
        let from = now.addingTimeInterval(-range.seconds)
        switch range {
        case .m5, .m30, .h1:
            guard let first = rawDates.firstIndex(where: { $0 >= from }) else { return [] }
            let series = raw[metric.rawValue]
            let count = rawDates.count - first
            let stride = Swift.max(1, count / maxPoints)
            var result: [ChartPoint] = []
            result.reserveCapacity(count / stride + 1)
            var i = first
            while i < rawDates.count {
                let end = Swift.min(i + stride, rawDates.count)
                var sum: Float = 0, n: Float = 0
                for j in i..<end where !series[j].isNaN { sum += series[j]; n += 1 }
                if n > 0 { result.append(ChartPoint(date: rawDates[i], value: Double(sum / n))) }
                i = end
            }
            return result
        case .h24, .d7, .d30:
            let list = range == .h24 ? minutes + [minuteAcc.bucket()].filter { _ in minuteAcc.count > 0 }
                                     : fives + [fiveAcc.bucket()].filter { _ in fiveAcc.count > 0 }
            return list.filter { $0.start >= from.timeIntervalSince1970 && !$0.avg[metric.rawValue].isNaN }.map {
                ChartPoint(date: Date(timeIntervalSince1970: $0.start), value: Double($0.avg[metric.rawValue]))
            }
        }
    }

    /// The most recent `count` samples, oldest first.
    func last(_ metric: Metric, count: Int) -> [Double] {
        raw[metric.rawValue].suffix(count).filter { !$0.isNaN }.map(Double.init)
    }

    func latest(_ metric: Metric, seconds: TimeInterval, now: Date = Date()) -> [Double] {
        let from = now.addingTimeInterval(-seconds)
        guard let first = rawDates.firstIndex(where: { $0 >= from }) else { return [] }
        // Unread samples are left out, so a sparkline starts where the readings do.
        return raw[metric.rawValue][first...].filter { !$0.isNaN }.map(Double.init)
    }

    /// Highest point inside a range (raw or bucketed), for "峰值" summaries.
    func maximum(_ metric: Metric, range: TimeRange, now: Date = Date()) -> Double? {
        points(metric, range: range, now: now, maxPoints: 100_000).map(\.value).max()
    }

    /// Up to `limit` well-separated CPU peaks in the last 24 hours, highest first.
    func cpuPeaks(limit: Int = 3, minimum: Double = 40, separation: TimeInterval = 1800, now: Date = Date()) -> [PeakMarker] {
        let from = now.timeIntervalSince1970 - 86_400
        var candidates = minutes.filter { $0.start >= from }
        if minuteAcc.count > 0 { candidates.append(minuteAcc.bucket()) }
        let cpu = Metric.cpu.rawValue
        let sorted = candidates.filter { !$0.max[cpu].isNaN }.sorted { $0.max[cpu] > $1.max[cpu] }
        var picked: [PeakMarker] = []
        for b in sorted {
            let v = Double(b.max[cpu])
            guard v >= minimum else { break }
            if picked.contains(where: { abs($0.date.timeIntervalSince1970 - b.start) < separation }) { continue }
            picked.append(PeakMarker(date: Date(timeIntervalSince1970: b.start), value: v, top: b.top))
            if picked.count == limit { break }
        }
        return picked
    }

    /// The minute bucket nearest to `date` (for hovering the 24 h chart).
    func bucket(near date: Date) -> HistoryBucket? {
        let t = date.timeIntervalSince1970
        var all = minutes
        if minuteAcc.count > 0 { all.append(minuteAcc.bucket()) }
        return all.min { abs($0.start - t) < abs($1.start - t) }
    }

    // MARK: Persistence

    private static var encoder: PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }

    /// Rewrites the plist with everything and empties the journal. At launch when the journal has
    /// something, at quit, and when the journal grows past its limit.
    func save() {
        guard writes, let data = try? Self.encoder.encode(Stored(minutes: minutes, fives: fives)) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch { return }
        try? FileManager.default.removeItem(at: journalURL)
        journalSize = 0
    }

    /// Appends a finished bucket: a byte for its list, its length (4 bytes, little-endian), then the bucket.
    private func journal(_ bucket: HistoryBucket, _ span: Span) {
        guard writes, let payload = try? Self.encoder.encode(bucket) else { return }
        var record = Data([span.rawValue])
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { record.append(contentsOf: $0) }
        record.append(payload)
        do {
            if !FileManager.default.fileExists(atPath: journalURL.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                guard FileManager.default.createFile(atPath: journalURL.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            }
            let handle = try FileHandle(forWritingTo: journalURL)
            defer { try? handle.close() }
            journalSize = try handle.seekToEnd() + UInt64(record.count)
            try handle.write(contentsOf: record)
        } catch {
            // A record cut short would garble the ones after it: start over from a full save.
            save()
            return
        }
        if journalSize > Self.journalLimit { save() }
    }

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? PropertyListDecoder().decode(Stored.self, from: data) {
            minutes = stored.minutes.compactMap(fitted)
            fives = stored.fives.compactMap(fitted)
        }
        let journaled = (try? Data(contentsOf: journalURL)) ?? Data()
        for (span, bucket) in Self.records(in: journaled) {
            guard let bucket = fitted(bucket) else { continue }
            // Already in the plist when a save stopped before it emptied the journal.
            switch span {
            case .minute: if bucket.start > minutes.last?.start ?? -.infinity { minutes.append(bucket) }
            case .five: if bucket.start > fives.last?.start ?? -.infinity { fives.append(bucket) }
            }
        }
        let now = Date().timeIntervalSince1970
        minutes = Array(minutes.filter { $0.start >= now - 86_400 }.suffix(Self.minuteCapacity))
        fives = Array(fives.filter { $0.start >= now - 604_800 }.suffix(Self.fiveCapacity))
        // Fold the journal in, which also drops a record a crash cut short.
        if !journaled.isEmpty { save() }
    }

    /// The journal's records in order, up to the first one that is cut short.
    private static func records(in data: Data) -> [(Span, HistoryBucket)] {
        var result: [(Span, HistoryBucket)] = []
        let bytes = [UInt8](data)
        var i = 0
        while i + 5 <= bytes.count {
            let length = Int(bytes[i + 1]) | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]) << 16 | Int(bytes[i + 4]) << 24
            guard let span = Span(rawValue: bytes[i]), i + 5 + length <= bytes.count else { break }
            if let bucket = try? PropertyListDecoder().decode(HistoryBucket.self, from: Data(bytes[(i + 5)..<(i + 5 + length)])) {
                result.append((span, bucket))
            }
            i += 5 + length
        }
        return result
    }

    /// Buckets saved before metrics were added are padded rather than dropped.
    private func fitted(_ b: HistoryBucket) -> HistoryBucket? {
        guard b.avg.count <= metricCount, b.max.count == b.avg.count else { return nil }
        var b = b
        b.avg += [Float](repeating: .nan, count: metricCount - b.avg.count)
        b.max += [Float](repeating: .nan, count: metricCount - b.max.count)
        return b
    }
}
