/// Performance check: what limits playback, measured link by link (disk, server, network, device, screen).
/// Every measured field is optional: a value that cannot be read on a machine is missing, never guessed.

/// `GET /performance/machine`: state of the server's machine right now.
public struct MachineStatus: Codable, Sendable, Equatable {
    public var model: String?
    public var cores: Int?
    public var memoryTotal: Int64?
    public var memoryAvailable: Int64?
    /// Bytes per second read back from swap; swap that is merely filled does no harm.
    public var swapInPerSecond: Double?
    public var temperatureCelsius: Double?
    /// Current clock in percent of the highest one; low values are normal while idle.
    public var clockPercent: Double?
    /// The board reports too little voltage (Raspberry Pi).
    public var undervoltage: Bool?
    /// Processor time of the server and of all other programs, percent of all cores.
    public var ownCPUPercent: Double?
    public var foreignCPUPercent: Double?
    /// Waiting for disks caused by other programs, percent.
    public var foreignIowaitPercent: Double?
    public var network: ServerLink?
    public var disks: [SourceDisk]
    /// What the server itself does in the background right now (`ingest`, `checksums`, `conversion`).
    public var background: [String]
    /// Somebody is watching: a check started now would disturb and be disturbed.
    public var playbackRunning: Bool
    /// The server runs in a container and sees only a virtual network card.
    public var container: Bool

    public init(model: String? = nil, cores: Int? = nil, memoryTotal: Int64? = nil, memoryAvailable: Int64? = nil,
                swapInPerSecond: Double? = nil, temperatureCelsius: Double? = nil, clockPercent: Double? = nil,
                undervoltage: Bool? = nil, ownCPUPercent: Double? = nil, foreignCPUPercent: Double? = nil,
                foreignIowaitPercent: Double? = nil, network: ServerLink? = nil, disks: [SourceDisk] = [],
                background: [String] = [], playbackRunning: Bool = false, container: Bool = false) {
        self.model = model
        self.cores = cores
        self.memoryTotal = memoryTotal
        self.memoryAvailable = memoryAvailable
        self.swapInPerSecond = swapInPerSecond
        self.temperatureCelsius = temperatureCelsius
        self.clockPercent = clockPercent
        self.undervoltage = undervoltage
        self.ownCPUPercent = ownCPUPercent
        self.foreignCPUPercent = foreignCPUPercent
        self.foreignIowaitPercent = foreignIowaitPercent
        self.network = network
        self.disks = disks
        self.background = background
        self.playbackRunning = playbackRunning
        self.container = container
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case model, cores, memoryTotal = "memory_total", memoryAvailable = "memory_available"
        case swapInPerSecond = "swap_in_per_second", temperatureCelsius = "temperature_celsius"
        case clockPercent = "clock_percent", undervoltage, ownCPUPercent = "own_cpu_percent"
        case foreignCPUPercent = "foreign_cpu_percent", foreignIowaitPercent = "foreign_iowait_percent"
        case network, disks, background, playbackRunning = "playback_running", container
    }
}

/// The network card a request came in on.
public struct ServerLink: Codable, Sendable, Equatable {
    public var name: String
    public var wireless: Bool
    /// Negotiated speed; missing for Wi-Fi, virtual cards and in containers.
    public var speedMbit: Int?
    public var fullDuplex: Bool?
    /// Counters since the machine started.
    public var received: UInt64?
    public var sent: UInt64?
    public var errors: UInt64?

    public init(name: String, wireless: Bool = false, speedMbit: Int? = nil, fullDuplex: Bool? = nil,
                received: UInt64? = nil, sent: UInt64? = nil, errors: UInt64? = nil) {
        self.name = name
        self.wireless = wireless
        self.speedMbit = speedMbit
        self.fullDuplex = fullDuplex
        self.received = received
        self.sent = sent
        self.errors = errors
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, wireless, speedMbit = "speed_mbit", fullDuplex = "full_duplex"
        case received = "received_packets", sent = "sent_packets", errors
    }
}

/// The storage behind one source.
public struct SourceDisk: Codable, Sendable, Equatable {
    public var sourceId: String
    /// Name of the source as in `GET /sources`.
    public var name: String
    public var reachable: Bool
    /// `nfs`, `smb` ...: the files are on another machine.
    public var networkDrive: Bool
    /// Slowest USB connection on the way to the disks, in Mbit/s; missing if not USB.
    public var usbMbit: Int?
    /// `raid1`, `raid5` ...
    public var raid: String?
    public var raidDegraded: Bool?
    public var raidSyncing: Bool?
    /// Share of time the busiest disk had work, and how long a read waited, since the previous reading.
    public var busyPercent: Double?
    public var readWaitMs: Double?
    public var freeBytes: Int64?

    public init(sourceId: String, name: String, reachable: Bool = true, networkDrive: Bool = false, usbMbit: Int? = nil,
                raid: String? = nil, raidDegraded: Bool? = nil, raidSyncing: Bool? = nil, busyPercent: Double? = nil,
                readWaitMs: Double? = nil, freeBytes: Int64? = nil) {
        self.sourceId = sourceId
        self.name = name
        self.reachable = reachable
        self.networkDrive = networkDrive
        self.usbMbit = usbMbit
        self.raid = raid
        self.raidDegraded = raidDegraded
        self.raidSyncing = raidSyncing
        self.busyPercent = busyPercent
        self.readWaitMs = readWaitMs
        self.freeBytes = freeBytes
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case sourceId = "source_id", name, reachable, networkDrive = "network_drive", usbMbit = "usb_mbit", raid
        case raidDegraded = "raid_degraded", raidSyncing = "raid_syncing", busyPercent = "busy_percent"
        case readWaitMs = "read_wait_ms", freeBytes = "free_bytes"
    }
}

/// Reading speed of one source, measured past the page cache.
public struct DiskProbe: Codable, Sendable, Equatable {
    public var sourceId: String
    public var name: String
    /// Median of several places in different files.
    public var sequentialMbit: Double?
    public var slowestMbit: Double?
    /// Median and worst time of a small read at a random place.
    public var seekMs: Double?
    public var seekMsMax: Double?
    /// First access; far above the others when the disk had to spin up.
    public var firstAccessMs: Double?
    /// False: the system could not bypass its cache, the speed may be too good to be true.
    public var uncached: Bool
    /// Why nothing was measured: `no_files`, `unreachable`, `read_error`, `timeout`.
    public var failure: String?

    public init(sourceId: String, name: String, sequentialMbit: Double? = nil, slowestMbit: Double? = nil, seekMs: Double? = nil,
                seekMsMax: Double? = nil, firstAccessMs: Double? = nil, uncached: Bool = true, failure: String? = nil) {
        self.sourceId = sourceId
        self.name = name
        self.sequentialMbit = sequentialMbit
        self.slowestMbit = slowestMbit
        self.seekMs = seekMs
        self.seekMsMax = seekMsMax
        self.firstAccessMs = firstAccessMs
        self.uncached = uncached
        self.failure = failure
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case sourceId = "source_id", name, sequentialMbit = "sequential_mbit", slowestMbit = "slowest_mbit"
        case seekMs = "seek_ms", seekMsMax = "seek_ms_max", firstAccessMs = "first_access_ms", uncached, failure
    }
}

/// One download as the device saw it, second by second.
public struct TransferProbe: Codable, Sendable, Equatable {
    public var averageMbit: Double
    /// Slowest full second after the start-up phase.
    public var worstSecondMbit: Double
    public var seconds: Double
    public var bytes: Int64
    /// Response time of small requests, without and with load on the line.
    public var idleMs: Double?
    public var loadedMs: Double?
    /// Spread of the idle response times (95th minus 5th percentile).
    public var jitterMs: Double?
    /// The transfer broke off before its time.
    public var interrupted: Bool
    /// Speed of every full second from the first byte on, for the curve; missing in reports of older apps.
    public var perSecondMbit: [Double]?

    public init(averageMbit: Double, worstSecondMbit: Double, seconds: Double, bytes: Int64, idleMs: Double? = nil,
                loadedMs: Double? = nil, jitterMs: Double? = nil, interrupted: Bool = false, perSecondMbit: [Double]? = nil) {
        self.averageMbit = averageMbit
        self.worstSecondMbit = worstSecondMbit
        self.seconds = seconds
        self.bytes = bytes
        self.idleMs = idleMs
        self.loadedMs = loadedMs
        self.jitterMs = jitterMs
        self.interrupted = interrupted
        self.perSecondMbit = perSecondMbit
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case averageMbit = "average_mbit", worstSecondMbit = "worst_second_mbit", seconds, bytes
        case idleMs = "idle_ms", loadedMs = "loaded_ms", jitterMs = "jitter_ms", interrupted, perSecondMbit = "per_second_mbit"
    }
}

/// How the device is connected and what it can do.
public struct PlayerStatus: Codable, Sendable, Equatable {
    public struct Link: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let wired: Self = "wired"
        public static let wifi: Self = "wifi"
        public static let cellular: Self = "cellular"
        public static let other: Self = "other"

        public static let known: [Self] = [.wired, .wifi, .cellular, .other]
    }
    public var model: String?
    public var system: String?
    public var link: Link?
    /// `minimal`, `moderate`, `good` (system 26 and later).
    public var linkQuality: String?
    public var away: Bool
    /// `nominal`, `fair`, `serious`, `critical`.
    public var thermal: String?
    public var lowPower: Bool?
    /// The device plays 4K HEVC in hardware.
    public var decodes4K: Bool?
    /// "Match Content" > frame rate: 24 frames per second judder without it. Only where the system tells (Apple TV).
    public var matchesFrameRate: Bool?
    public var hdr: Bool?
    public var audioOutput: String?
    public var audioChannels: Int?

    public init(model: String? = nil, system: String? = nil, link: Link? = nil, linkQuality: String? = nil, away: Bool = false,
                thermal: String? = nil, lowPower: Bool? = nil, decodes4K: Bool? = nil, matchesFrameRate: Bool? = nil,
                hdr: Bool? = nil, audioOutput: String? = nil, audioChannels: Int? = nil) {
        self.model = model
        self.system = system
        self.link = link
        self.linkQuality = linkQuality
        self.away = away
        self.thermal = thermal
        self.lowPower = lowPower
        self.decodes4K = decodes4K
        self.matchesFrameRate = matchesFrameRate
        self.hdr = hdr
        self.audioOutput = audioOutput
        self.audioChannels = audioChannels
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case model, system, link, linkQuality = "link_quality", away, thermal, lowPower = "low_power", decodes4K = "decodes_4k"
        case matchesFrameRate = "matches_frame_rate", hdr, audioOutput = "audio_output", audioChannels = "audio_channels"
    }
}

/// What films of one class need, in Mbit/s.
public struct Demand: Codable, Sendable, Equatable {
    public struct Class: OpenEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let dvd: Self = "dvd"
        public static let bluray: Self = "bluray"
        public static let uhd: Self = "uhd"

        public static let known: [Self] = [.dvd, .bluray, .uhd]
    }
    public var kind: Class
    public var averageMbit: Double
    public var peakMbit: Double
    /// Films of this class in the library; 0 = the numbers are typical values, not the library's own.
    public var films: Int

    public init(kind: Class, averageMbit: Double, peakMbit: Double, films: Int = 0) {
        self.kind = kind
        self.averageMbit = averageMbit
        self.peakMbit = peakMbit
        self.films = films
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, averageMbit = "average_mbit", peakMbit = "peak_mbit", films
    }

    /// Without a library: DVD and Blu-ray at the limits of their formats, 4K as measured on real discs.
    public static let typical = [Demand(kind: .dvd, averageMbit: 6, peakMbit: 10), Demand(kind: .bluray, averageMbit: 28, peakMbit: 48),
                                 Demand(kind: .uhd, averageMbit: 65, peakMbit: 128)]
}

/// Everything one check has measured; input of `PerformanceRules`.
public struct PerformanceMeasurement: Codable, Sendable, Equatable {
    public var machine: MachineStatus?
    public var disks: [DiskProbe]
    /// From the server's memory: network alone.
    public var network: TransferProbe?
    /// From a film file: disk, server and network together.
    public var film: TransferProbe?
    public var player: PlayerStatus
    public var demands: [Demand]

    public init(machine: MachineStatus? = nil, disks: [DiskProbe] = [], network: TransferProbe? = nil, film: TransferProbe? = nil,
                player: PlayerStatus = PlayerStatus(), demands: [Demand] = Demand.typical) {
        self.machine = machine
        self.disks = disks
        self.network = network
        self.film = film
        self.player = player
        self.demands = demands
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case machine, disks, network, film, player, demands }
}

extension Demand {
    /// Class of a picture size; nil without one.
    public static func kind(width: Int?, height: Int?) -> Class? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return width > 1920 || height > 1088 ? .uhd : width > 1024 || height > 576 ? .bluray : .dvd
    }

    /// What this one file needs; nil without size or bitrate.
    public init?(tech t: Tech) {
        guard let k = Self.kind(width: t.video?.width, height: t.video?.height), let b = t.bitrate, b > 0 else { return nil }
        let average = Double(b) / 1_000_000
        self.init(kind: k, averageMbit: average, peakMbit: max(average, Double(t.bitratePeak ?? 0) / 1_000_000), films: 1)
    }
}
