//! Metrics Collection Module
//!
//! Provides observability and performance monitoring for the logging system.
//! Tracks record counts, throughput, latency, and error rates.
//!
//! Tracked Metrics:
//! - Record Counts: Total, per-level, dropped, errors
//! - Throughput: Records/bytes per second
//! - Latency: Min/max/average processing time
//! - Per-Sink: Individual sink statistics
//!
//! Export Formats:
//! - Text: Human-readable format
//! - JSON: Structured JSON output
//! - Prometheus: Prometheus exposition format
//! - StatsD: StatsD metric format
//!
//! Features:
//! - Lock-free atomic counters for hot paths
//! - Configurable history retention
//! - Threshold-based alerting callbacks
//! - Histogram for latency distribution
//!
//! Performance:
//! - Minimal overhead (1-2% CPU for enabled metrics)
//! - Atomic operations for thread safety

const std = @import("std");
const Config = @import("config.zig").Config;
const Level = @import("level.zig").Level;
const Constants = @import("constants.zig");
const Utils = @import("utils.zig");

/// Metrics collection for logging system observability and performance monitoring.
/// Metrics collection for logging system observability and performance monitoring.
///
/// Tracks various statistics about logging operations including record counts,
/// throughput, latency, and per-sink metrics.
pub const Metrics = struct {
    /// Metric types for threshold notifications.
    pub const MetricType = enum {
        /// Total records logged.
        total_records,
        /// Total bytes written.
        total_bytes,
        /// Records dropped due to overflow.
        dropped_records,
        /// Total error count.
        error_count,
        /// Records per second throughput.
        records_per_second,
        /// Bytes per second throughput.
        bytes_per_second,
    };

    /// Error event types for callbacks.
    pub const ErrorEvent = enum {
        /// Records dropped due to capacity.
        records_dropped,
        /// Sink write failure.
        sink_write_error,
        /// Buffer overflow occurred.
        buffer_overflow,
        /// Record dropped by sampling.
        sampling_drop,
    };

    /// Per-sink metrics for fine-grained observability.
    pub const SinkMetrics = struct {
        /// Sink name identifier.
        name: []const u8,
        /// Total records written to this sink.
        records_written: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Total bytes written to this sink.
        bytes_written: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Number of write errors for this sink.
        write_errors: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Number of flush operations for this sink.
        flush_count: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),

        /// Get total records written.
        pub fn getRecordsWritten(self: *const SinkMetrics) u64 {
            return Utils.atomicLoadU64(&self.records_written);
        }

        /// Get total bytes written.
        pub fn getBytesWritten(self: *const SinkMetrics) u64 {
            return Utils.atomicLoadU64(&self.bytes_written);
        }

        /// Get write errors count.
        pub fn getWriteErrors(self: *const SinkMetrics) u64 {
            return Utils.atomicLoadU64(&self.write_errors);
        }

        /// Get flush count.
        pub fn getFlushCount(self: *const SinkMetrics) u64 {
            return Utils.atomicLoadU64(&self.flush_count);
        }

        /// Check if any records have been written.
        pub fn hasWritten(self: *const SinkMetrics) bool {
            return self.getRecordsWritten() > 0;
        }

        /// Check if any errors have occurred.
        pub fn hasErrors(self: *const SinkMetrics) bool {
            return self.getWriteErrors() > 0;
        }

        /// Get write error rate for this sink.
        pub fn getErrorRate(self: *const SinkMetrics) f64 {
            return Utils.calculateErrorRate(
                Utils.atomicLoadU64(&self.write_errors),
                Utils.atomicLoadU64(&self.records_written),
            );
        }

        /// Get success rate (0.0 - 1.0).
        pub fn getSuccessRate(self: *const SinkMetrics) f64 {
            return 1.0 - self.getErrorRate();
        }

        /// Get average bytes per record.
        pub fn avgBytesPerRecord(self: *const SinkMetrics) f64 {
            return Utils.calculateAverage(
                Utils.atomicLoadU64(&self.bytes_written),
                Utils.atomicLoadU64(&self.records_written),
            );
        }

        /// Get average records per flush.
        pub fn avgRecordsPerFlush(self: *const SinkMetrics) f64 {
            return Utils.calculateAverage(
                Utils.atomicLoadU64(&self.records_written),
                Utils.atomicLoadU64(&self.flush_count),
            );
        }

        /// Calculate throughput (bytes per second).
        pub fn throughputBytesPerSecond(self: *const SinkMetrics, elapsed_seconds: f64) f64 {
            return Utils.safeFloatDiv(
                @as(f64, @floatFromInt(Utils.atomicLoadU64(&self.bytes_written))),
                elapsed_seconds,
            );
        }

        /// Reset all statistics to initial state.
        pub fn reset(self: *SinkMetrics) void {
            self.records_written.store(0, .monotonic);
            self.bytes_written.store(0, .monotonic);
            self.write_errors.store(0, .monotonic);
            self.flush_count.store(0, .monotonic);
        }

        /// Alias for getRecordsWritten
        pub const records = getRecordsWritten;
        pub const written = getRecordsWritten;

        /// Alias for getBytesWritten
        pub const bytes = getBytesWritten;
        pub const bytesWritten = getBytesWritten;

        /// Alias for getWriteErrors
        pub const writeErrors = getWriteErrors;
        pub const errors = getWriteErrors;

        /// Alias for getFlushCount
        pub const flushes = getFlushCount;
        pub const flushCount = getFlushCount;

        /// Alias for hasWritten
        pub const hasData = hasWritten;
        pub const isActive = hasWritten;

        /// Alias for hasErrors
        // Removed to avoid ambiguity with Metrics.hasErrors

        /// Alias for getErrorRate
        pub const errorRate = getErrorRate;
        pub const failureRate = getErrorRate;

        /// Alias for getSuccessRate
        pub const successRate = getSuccessRate;
        pub const success = getSuccessRate;

        /// Alias for avgBytesPerRecord
        pub const avgBytes = avgBytesPerRecord;
        pub const bytesPerRecord = avgBytesPerRecord;

        /// Alias for avgRecordsPerFlush
        pub const avgRecords = avgRecordsPerFlush;
        pub const recordsPerFlush = avgRecordsPerFlush;

        /// Alias for throughputBytesPerSecond
        pub const throughput = throughputBytesPerSecond;
        pub const bytesPerSecond = throughputBytesPerSecond;
    };

    /// Snapshot of current metrics for reporting.
    pub const Snapshot = struct {
        /// Total records logged.
        total_records: u64,
        /// Total bytes written.
        total_bytes: u64,
        /// Records dropped due to overflow.
        dropped_records: u64,
        /// Total error count.
        error_count: u64,
        /// Time since metrics start in milliseconds.
        uptime_ms: i64,
        /// Current records per second.
        records_per_second: f64,
        /// Current bytes per second.
        bytes_per_second: f64,
        /// Record counts per level (indexed by LevelIndex).
        level_counts: [Constants.LevelConstants.count]u64,

        /// Get drop rate (0.0 - 1.0).
        pub fn getDropRate(self: *const Snapshot) f64 {
            return Utils.calculateRate(self.dropped_records, self.total_records);
        }

        /// Alias for getDropRate
        pub const dropRate = getDropRate;
        pub const dropPercentage = getDropRate;
    };

    /// Aggregated latency view built from raw counters and histogram buckets.
    pub const LatencySummary = struct {
        /// Total latency samples available in histogram buckets.
        samples: u64,
        /// Minimum observed latency in nanoseconds.
        min_ns: u64,
        /// Maximum observed latency in nanoseconds.
        max_ns: u64,
        /// Average latency in nanoseconds.
        avg_ns: u64,
        /// 50th percentile latency in nanoseconds.
        p50_ns: u64,
        /// 95th percentile latency in nanoseconds.
        p95_ns: u64,
        /// 99th percentile latency in nanoseconds.
        p99_ns: u64,

        /// Returns true when at least one latency sample is present.
        pub fn hasSamples(self: *const LatencySummary) bool {
            return self.samples > 0;
        }

        /// Alias for hasSamples
        pub const hasData = hasSamples;
    };

    /// Level index mapping for metrics array.
    /// Re-exported from Constants.LevelConstants.LevelIndex for consistency.
    pub const LevelIndex = Constants.LevelConstants.LevelIndex;

    /// Re-export MetricsConfig from global config.
    pub const MetricsConfig = Config.MetricsConfig;

    /// Mutual exclusion for thread-safe operations.
    mutex: std.Io.Mutex = std.Io.Mutex.init,
    /// Metrics configuration.
    config: MetricsConfig = .{},

    /// Total records logged.
    total_records: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
    /// Total bytes written.
    total_bytes: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
    /// Records dropped due to overflow.
    dropped_records: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
    /// Total error count.
    error_count: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),

    /// Per-level record counts.
    level_counts: [Constants.LevelConstants.count]std.atomic.Value(Constants.AtomicUnsigned) = [_]std.atomic.Value(Constants.AtomicUnsigned){std.atomic.Value(Constants.AtomicUnsigned).init(0)} ** Constants.LevelConstants.count,

    /// Metrics collection start time.
    start_time: i64,
    /// Timestamp of last record logged.
    last_record_time: std.atomic.Value(Constants.AtomicSigned) = std.atomic.Value(Constants.AtomicSigned).init(0),

    /// Total latency in nanoseconds (for average calculation).
    total_latency_ns: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
    /// Minimum latency observed in nanoseconds.
    min_latency_ns: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(std.math.maxInt(Constants.AtomicUnsigned)),
    /// Maximum latency observed in nanoseconds.
    max_latency_ns: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),

    /// Histogram buckets for latency distribution.
    histogram: [Constants.MetricsConstants.histogram_boundaries.len]std.atomic.Value(Constants.AtomicUnsigned) = [_]std.atomic.Value(Constants.AtomicUnsigned){std.atomic.Value(Constants.AtomicUnsigned).init(0)} ** Constants.MetricsConstants.histogram_boundaries.len,

    /// Histogram buckets for latency distribution per log level.
    level_histograms: [Constants.LevelConstants.count][Constants.MetricsConstants.histogram_boundaries.len]std.atomic.Value(Constants.AtomicUnsigned) = [_][Constants.MetricsConstants.histogram_boundaries.len]std.atomic.Value(Constants.AtomicUnsigned){[_]std.atomic.Value(Constants.AtomicUnsigned){std.atomic.Value(Constants.AtomicUnsigned).init(0)} ** Constants.MetricsConstants.histogram_boundaries.len} ** Constants.LevelConstants.count,

    /// Snapshot history for trend analysis.
    history: std.ArrayList(Snapshot),

    /// Per-sink metrics list.
    sink_metrics: std.ArrayList(SinkMetrics),
    /// Memory allocator.
    allocator: std.mem.Allocator,

    /// Callback invoked when a record is logged.
    /// Parameters: (level: Level, bytes: u64)
    on_record_logged: ?*const fn (Level, u64) void = null,

    /// Callback invoked when metrics snapshot is taken.
    /// Parameters: (snapshot: *const Snapshot)
    on_metrics_snapshot: ?*const fn (*const Snapshot) void = null,

    /// Callback invoked when metrics exceed thresholds.
    /// Parameters: (metric: MetricType, value: u64, threshold: u64)
    on_threshold_exceeded: ?*const fn (MetricType, u64, u64) void = null,

    /// Callback invoked when errors or dropped records detected.
    /// Parameters: (event_type: ErrorEvent, count: u64)
    on_error_detected: ?*const fn (ErrorEvent, u64) void = null,

    /// Maps a Level enum value to a LevelIndex for the metrics array.
    /// Performance: O(1) - direct switch without allocations
    fn levelToIndex(level: Level) u4 {
        const LI = LevelIndex;
        return switch (level) {
            .trace => @intFromEnum(LI.trace),
            .debug => @intFromEnum(LI.debug),
            .info => @intFromEnum(LI.info),
            .notice => @intFromEnum(LI.notice),
            .success => @intFromEnum(LI.success),
            .warning => @intFromEnum(LI.warning),
            .err => @intFromEnum(LI.err),
            .fail => @intFromEnum(LI.fail),
            .critical => @intFromEnum(LI.critical),
            .fatal => @intFromEnum(LI.fatal),
        };
    }

    /// Maps an index back to a histogram bucket boundary (in nanoseconds).
    fn histogramBucketBoundary(bucket: usize) u64 {
        return if (bucket < Constants.MetricsConstants.histogram_boundaries.len) Constants.MetricsConstants.histogram_boundaries[bucket] else std.math.maxInt(u64);
    }

    /// Returns the total number of histogram samples.
    fn histogramSampleCount(self: *const Metrics) u64 {
        var total: u64 = 0;
        for (0..self.histogram.len) |i| {
            total += @as(u64, self.histogram[i].load(.monotonic));
        }
        return total;
    }

    /// Maps a LevelIndex back to a Level name string.
    pub fn indexToLevelName(index: usize) []const u8 {
        return if (index < Constants.MetricsConstants.level_names.len) Constants.MetricsConstants.level_names[index] else "UNKNOWN";
    }

    /// Initializes a new Metrics instance with default configuration.
    pub fn init(allocator: std.mem.Allocator) Metrics {
        return initWithConfig(allocator, .{});
    }

    /// Alias for init().
    pub const create = init;

    /// Initializes a new Metrics instance with custom configuration.
    pub fn initWithConfig(allocator: std.mem.Allocator, config: MetricsConfig) Metrics {
        return .{
            .start_time = Utils.currentMillis(),
            .sink_metrics = .empty,
            .history = .empty,
            .allocator = allocator,
            .config = config,
        };
    }

    /// Releases all resources associated with the metrics.
    pub fn deinit(self: *Metrics) void {
        for (self.sink_metrics.items) |metric| {
            self.allocator.free(metric.name);
        }
        self.sink_metrics.deinit(self.allocator);
        self.history.deinit(self.allocator);
    }

    /// Alias for deinit().
    pub const destroy = deinit;

    /// Sets the callback for record logged events.
    pub fn setRecordLoggedCallback(self: *Metrics, callback: *const fn (Level, u64) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_record_logged = callback;
    }

    /// Sets the callback for metrics snapshot events.
    pub fn setSnapshotCallback(self: *Metrics, callback: *const fn (*const Snapshot) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_metrics_snapshot = callback;
    }

    /// Sets the callback for threshold exceeded events.
    pub fn setThresholdCallback(self: *Metrics, callback: *const fn (MetricType, u64, u64) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_threshold_exceeded = callback;
    }

    /// Sets the callback for error detected events.
    pub fn setErrorCallback(self: *Metrics, callback: *const fn (ErrorEvent, u64) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_error_detected = callback;
    }

    /// Returns the current configuration.
    pub fn getConfig(self: *const Metrics) MetricsConfig {
        return self.config;
    }

    /// Checks if metrics collection is enabled.
    pub fn isEnabled(self: *const Metrics) bool {
        return self.config.enabled;
    }

    /// Records a new log record.
    /// Basic counting always works; advanced features (thresholds, callbacks) require config.enabled = true.
    pub fn recordLog(self: *Metrics, level: Level, bytes: u64) void {
        _ = self.total_records.fetchAdd(1, .monotonic);
        _ = self.total_bytes.fetchAdd(@truncate(bytes), .monotonic);

        if (self.config.track_levels) {
            const level_index = levelToIndex(level);
            _ = self.level_counts[level_index].fetchAdd(1, .monotonic);
        }

        self.last_record_time.store(@truncate(Utils.currentMillis()), .monotonic);

        // Advanced features only when enabled
        if (self.config.enabled) {
            // Check thresholds
            self.checkThresholds();

            // Invoke callback if set
            if (self.on_record_logged) |callback| {
                callback(level, bytes);
            }
        }
    }

    /// Records a log with latency measurement.
    pub fn recordLogWithLatency(self: *Metrics, level: Level, bytes: u64, latency_ns: u64) void {
        self.recordLog(level, bytes);

        if (!self.config.track_latency) return;

        _ = self.total_latency_ns.fetchAdd(@truncate(latency_ns), .monotonic);

        // Update min latency
        var current_min = self.min_latency_ns.load(.monotonic);
        while (latency_ns < current_min) {
            const result = self.min_latency_ns.cmpxchgWeak(current_min, @truncate(latency_ns), .monotonic, .monotonic);
            if (result) |new_current| {
                current_min = new_current;
            } else {
                break;
            }
        }

        // Update max latency
        var current_max = self.max_latency_ns.load(.monotonic);
        while (latency_ns > current_max) {
            const result = self.max_latency_ns.cmpxchgWeak(current_max, @truncate(latency_ns), .monotonic, .monotonic);
            if (result) |new_current| {
                current_max = new_current;
            } else {
                break;
            }
        }

        // Update histogram if enabled
        if (self.config.enable_histogram) {
            const bucket = self.getHistogramBucket(latency_ns);
            if (bucket < self.histogram.len) {
                _ = self.histogram[bucket].fetchAdd(1, .monotonic);
                const level_index = levelToIndex(level);
                _ = self.level_histograms[level_index][bucket].fetchAdd(1, .monotonic);
            }
        }
    }

    /// Get histogram bucket for a latency value.
    fn getHistogramBucket(self: *const Metrics, latency_ns: u64) usize {
        _ = self;
        var bucket: usize = 0;
        while (bucket < Constants.MetricsConstants.histogram_boundaries.len) : (bucket += 1) {
            if (latency_ns <= Constants.MetricsConstants.histogram_boundaries[bucket]) {
                return bucket;
            }
        }
        return Constants.MetricsConstants.histogram_boundaries.len - 1;
    }

    /// Check thresholds and invoke callback if exceeded.
    fn checkThresholds(self: *Metrics) void {
        if (self.on_threshold_exceeded == null) return;

        const callback = self.on_threshold_exceeded.?;

        // Check error rate threshold
        if (self.config.error_rate_threshold > 0) {
            const err_rate = self.errorRate();
            if (err_rate > self.config.error_rate_threshold) {
                callback(.error_count, self.errorCount(), @intFromFloat(self.config.error_rate_threshold * 100));
            }
        }

        // Check drop rate threshold
        if (self.config.drop_rate_threshold > 0) {
            const drop_rate_val = self.dropRate();
            if (drop_rate_val > self.config.drop_rate_threshold) {
                callback(.dropped_records, self.droppedCount(), @intFromFloat(self.config.drop_rate_threshold * 100));
            }
        }

        // Check max records per second
        if (self.config.max_records_per_second > 0) {
            const rps = self.rate();
            if (rps > @as(f64, @floatFromInt(self.config.max_records_per_second))) {
                callback(.records_per_second, @intFromFloat(rps), self.config.max_records_per_second);
            }
        }
    }

    /// Records a dropped log record.
    pub fn recordDrop(self: *Metrics) void {
        _ = self.dropped_records.fetchAdd(1, .monotonic);
        if (self.on_error_detected) |callback| {
            callback(.records_dropped, self.droppedCount());
        }
    }

    /// Records an error.
    pub fn recordError(self: *Metrics) void {
        _ = self.error_count.fetchAdd(1, .monotonic);
        if (self.on_error_detected) |callback| {
            callback(.sink_write_error, self.errorCount());
        }
    }

    /// Adds a sink to track.
    ///
    /// Arguments:
    ///     name: The name of the sink.
    ///
    /// Returns:
    ///     The index of the sink in the metrics array.
    pub fn addSink(self: *Metrics, name: []const u8) !usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        const owned_name = try self.allocator.dupe(u8, name);
        try self.sink_metrics.append(self.allocator, .{ .name = owned_name });
        return self.sink_metrics.items.len - 1;
    }

    /// Records a successful write to a sink.
    ///
    /// Arguments:
    ///     sink_index: The index of the sink.
    ///     bytes: The number of bytes written.
    pub fn recordSinkWrite(self: *Metrics, sink_index: usize, bytes: u64) void {
        if (sink_index < self.sink_metrics.items.len) {
            _ = self.sink_metrics.items[sink_index].records_written.fetchAdd(@as(Constants.AtomicUnsigned, 1), .monotonic);
            _ = self.sink_metrics.items[sink_index].bytes_written.fetchAdd(@truncate(bytes), .monotonic);
        }
    }

    /// Records a write error on a sink.
    ///
    /// Arguments:
    ///     sink_index: The index of the sink.
    pub fn recordSinkError(self: *Metrics, sink_index: usize) void {
        if (sink_index < self.sink_metrics.items.len) {
            _ = self.sink_metrics.items[sink_index].write_errors.fetchAdd(@as(Constants.AtomicUnsigned, 1), .monotonic);
        }
    }

    /// Gets a snapshot of current metrics.
    ///
    /// Returns:
    ///     A snapshot of the current metrics state.
    pub fn getSnapshot(self: *Metrics) Snapshot {
        const uptime_ms = Utils.elapsedMs(self.start_time);

        const total_records = Utils.atomicLoadU64(&self.total_records);
        const total_bytes = Utils.atomicLoadU64(&self.total_bytes);

        var level_counts: [10]u64 = undefined;
        for (0..10) |i| {
            level_counts[i] = Utils.atomicLoadU64(&self.level_counts[i]);
        }

        return .{
            .total_records = total_records,
            .total_bytes = total_bytes,
            .dropped_records = Utils.atomicLoadU64(&self.dropped_records),
            .error_count = Utils.atomicLoadU64(&self.error_count),
            .uptime_ms = @as(i64, @intCast(uptime_ms)),
            .records_per_second = Utils.calculateThroughputMs(total_records, @as(i64, @intCast(uptime_ms))),
            .bytes_per_second = Utils.calculateThroughputMs(total_bytes, @as(i64, @intCast(uptime_ms))),
            .level_counts = level_counts,
        };
    }

    /// Takes a snapshot and optionally stores in history.
    pub fn takeSnapshot(self: *Metrics) !Snapshot {
        const snapshot = self.getSnapshot();

        // Store in history if configured
        if (self.config.history_size > 0) {
            self.mutex.lockUncancelable(Utils.io());
            defer self.mutex.unlock(Utils.io());

            // Remove oldest if at capacity
            if (self.history.items.len >= self.config.history_size) {
                _ = self.history.orderedRemove(0);
            }

            try self.history.append(self.allocator, snapshot);
        }

        // Invoke callback
        if (self.on_metrics_snapshot) |callback| {
            callback(&snapshot);
        }

        return snapshot;
    }

    /// Get snapshot history.
    pub fn getHistory(self: *const Metrics) []const Snapshot {
        return self.history.items;
    }

    /// Resets all metrics to zero.
    pub fn reset(self: *Metrics) void {
        self.total_records.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        self.total_bytes.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        self.dropped_records.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        self.error_count.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        self.start_time = Utils.currentMillis();

        // Reset latency
        self.total_latency_ns.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        self.min_latency_ns.store(std.math.maxInt(Constants.AtomicUnsigned), .monotonic);
        self.max_latency_ns.store(@as(Constants.AtomicUnsigned, 0), .monotonic);

        // Reset histogram
        for (0..Constants.MetricsConstants.histogram_boundaries.len) |i| {
            self.histogram[i].store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        }

        // Reset level histograms
        for (0..Constants.LevelConstants.count) |l| {
            for (0..Constants.MetricsConstants.histogram_boundaries.len) |i| {
                self.level_histograms[l][i].store(@as(Constants.AtomicUnsigned, 0), .monotonic);
            }
        }

        for (0..Constants.LevelConstants.count) |i| {
            self.level_counts[i].store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        }

        for (self.sink_metrics.items) |*metric| {
            metric.records_written.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
            metric.bytes_written.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
            metric.write_errors.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
            metric.flush_count.store(@as(Constants.AtomicUnsigned, 0), .monotonic);
        }

        // Clear history
        self.history.clearRetainingCapacity();
    }

    /// Export metrics in configured format.
    pub fn exportMetrics(self: *Metrics, allocator: std.mem.Allocator) ![]u8 {
        return switch (self.config.export_format) {
            .text => self.format(allocator),
            .json => self.exportJson(allocator),
            .prometheus => self.exportPrometheus(allocator),
            .statsd => self.exportStatsd(allocator),
        };
    }

    /// Export as JSON format.
    pub fn exportJson(self: *Metrics, allocator: std.mem.Allocator) ![]u8 {
        const snapshot = self.getSnapshot();
        return try std.fmt.allocPrint(allocator,
            \\{{"total_records":{d},"total_bytes":{d},"dropped":{d},"errors":{d},"uptime_ms":{d},"rps":{d:.2},"bps":{d:.2}}}
        , .{
            snapshot.total_records,
            snapshot.total_bytes,
            snapshot.dropped_records,
            snapshot.error_count,
            snapshot.uptime_ms,
            snapshot.records_per_second,
            snapshot.bytes_per_second,
        });
    }

    fn writePrometheusMetricName(self: *const Metrics, writer: anytype, name: []const u8) !void {
        try Utils.writeTelemetryMetricName(
            writer,
            self.config.metric_prefix,
            self.config.metric_separator,
            name,
            self.config.sanitize_names,
        );
    }

    fn writeStatsdMetricName(self: *const Metrics, writer: anytype, name: []const u8) !void {
        try Utils.writeTelemetryMetricName(
            writer,
            self.config.metric_prefix,
            self.config.statsd_separator,
            name,
            self.config.sanitize_names,
        );
    }

    fn writePrometheusHeader(self: *const Metrics, writer: anytype, name: []const u8, help: []const u8, metric_type: []const u8) !void {
        try writer.writeAll("# HELP ");
        try self.writePrometheusMetricName(writer, name);
        try writer.writeByte(' ');
        try writer.writeAll(help);
        try writer.writeByte('\n');
        try writer.writeAll("# TYPE ");
        try self.writePrometheusMetricName(writer, name);
        try writer.writeByte(' ');
        try writer.writeAll(metric_type);
        try writer.writeByte('\n');
    }

    fn writePrometheusUnsigned(self: *const Metrics, writer: anytype, name: []const u8, help: []const u8, metric_type: []const u8, value: u64) !void {
        try self.writePrometheusHeader(writer, name, help, metric_type);
        try self.writePrometheusMetricName(writer, name);
        try writer.writeByte(' ');
        try Utils.writeInt(writer, value);
        try writer.writeByte('\n');
    }

    /// Export as Prometheus format.
    pub fn exportPrometheus(self: *Metrics, allocator: std.mem.Allocator) ![]u8 {
        const snapshot = self.getSnapshot();
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        var list_writer = Utils.ArrayListWriter.init(&buf, allocator);
        const writer = &list_writer.writer;

        try self.writePrometheusUnsigned(writer, "records_total", "Total log records", "counter", snapshot.total_records);
        try self.writePrometheusUnsigned(writer, "bytes_total", "Total bytes logged", "counter", snapshot.total_bytes);
        try self.writePrometheusUnsigned(writer, "dropped_total", "Dropped records", "counter", snapshot.dropped_records);
        try self.writePrometheusUnsigned(writer, "errors_total", "Error count", "counter", snapshot.error_count);

        try self.writePrometheusHeader(writer, "records_per_second", "Records per second", "gauge");
        try self.writePrometheusMetricName(writer, "records_per_second");
        try writer.writeByte(' ');
        try writer.print("{d:.2}", .{snapshot.records_per_second});
        try writer.writeByte('\n');

        if (self.config.export_level_breakdown) {
            try self.writePrometheusHeader(writer, "level_records_total", "Log records by level", "counter");
            for (snapshot.level_counts, 0..) |count, i| {
                if (count == 0) continue;
                try self.writePrometheusMetricName(writer, "level_records_total");
                try writer.writeAll("{level=");
                try Utils.writePrometheusLabelValue(writer, indexToLevelName(i));
                try writer.writeAll("} ");
                try Utils.writeInt(writer, count);
                try writer.writeByte('\n');
            }
        }

        if (self.config.export_sink_breakdown) {
            try self.writePrometheusHeader(writer, "sink_records_total", "Log records by sink", "counter");
            try self.writePrometheusHeader(writer, "sink_errors_total", "Sink write errors", "counter");
            for (self.sink_metrics.items) |metric| {
                try self.writePrometheusMetricName(writer, "sink_records_total");
                try writer.writeAll("{sink=");
                try Utils.writePrometheusLabelValue(writer, metric.name);
                try writer.writeAll("} ");
                try Utils.writeInt(writer, metric.getRecordsWritten());
                try writer.writeByte('\n');

                try self.writePrometheusMetricName(writer, "sink_errors_total");
                try writer.writeAll("{sink=");
                try Utils.writePrometheusLabelValue(writer, metric.name);
                try writer.writeAll("} ");
                try Utils.writeInt(writer, metric.getWriteErrors());
                try writer.writeByte('\n');
            }
        }

        return buf.toOwnedSlice(allocator);
    }

    /// Export as StatsD format.
    pub fn exportStatsd(self: *Metrics, allocator: std.mem.Allocator) ![]u8 {
        const snapshot = self.getSnapshot();
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        var list_writer = Utils.ArrayListWriter.init(&buf, allocator);
        const writer = &list_writer.writer;

        try self.writeStatsdMetricName(writer, "records.total");
        try writer.print(":{d}|c\n", .{snapshot.total_records});
        try self.writeStatsdMetricName(writer, "bytes.total");
        try writer.print(":{d}|c\n", .{snapshot.total_bytes});
        try self.writeStatsdMetricName(writer, "dropped.total");
        try writer.print(":{d}|c\n", .{snapshot.dropped_records});
        try self.writeStatsdMetricName(writer, "errors.total");
        try writer.print(":{d}|c\n", .{snapshot.error_count});
        try self.writeStatsdMetricName(writer, "rps");
        try writer.print(":{d:.2}|g\n", .{snapshot.records_per_second});

        return buf.toOwnedSlice(allocator);
    }

    /// Get average latency in nanoseconds.
    pub fn avgLatencyNs(self: *const Metrics) u64 {
        const total = Utils.atomicLoadU64(&self.total_records);
        const latency = Utils.atomicLoadU64(&self.total_latency_ns);
        return if (total == 0) 0 else latency / total;
    }

    /// Get min latency in nanoseconds.
    pub fn minLatencyNs(self: *const Metrics) u64 {
        const min = self.min_latency_ns.load(.monotonic);
        if (min == std.math.maxInt(Constants.AtomicUnsigned)) return 0;
        return @as(u64, min);
    }

    /// Get max latency in nanoseconds.
    pub fn maxLatencyNs(self: *const Metrics) u64 {
        return @as(u64, self.max_latency_ns.load(.monotonic));
    }

    /// Get histogram data.
    pub fn getHistogram(self: *const Metrics) [20]u64 {
        var result: [20]u64 = undefined;
        for (0..20) |i| {
            result[i] = @as(u64, self.histogram[i].load(.monotonic));
        }
        return result;
    }

    /// Get histogram data for a specific level.
    pub fn getLevelHistogram(self: *const Metrics, level: Level) [20]u64 {
        const level_index = levelToIndex(level);
        var result: [20]u64 = undefined;
        for (0..20) |i| {
            result[i] = @as(u64, self.level_histograms[level_index][i].load(.monotonic));
        }
        return result;
    }

    /// Estimate latency at a percentile using histogram bucket boundaries.
    ///
    /// Percentile values are clamped to [0, 100].
    pub fn latencyPercentileNs(self: *const Metrics, percentile: f64) u64 {
        const clamped = if (percentile < 0.0)
            0.0
        else if (percentile > 100.0)
            100.0
        else
            percentile;

        if (clamped <= 0.0) return self.minLatencyNs();
        if (clamped >= 100.0) return self.maxLatencyNs();

        const total_samples = self.histogramSampleCount();
        if (total_samples == 0) return self.avgLatencyNs();

        const rank_f = (clamped / 100.0) * @as(f64, @floatFromInt(total_samples));
        const rank = @max(@as(u64, 1), @as(u64, @intFromFloat(@ceil(rank_f))));

        var cumulative: u64 = 0;
        for (0..self.histogram.len) |i| {
            const bucket_count = @as(u64, self.histogram[i].load(.monotonic));
            if (bucket_count == 0) continue;

            cumulative += bucket_count;
            if (cumulative >= rank) {
                const boundary = histogramBucketBoundary(i);
                return if (boundary == std.math.maxInt(u64)) self.maxLatencyNs() else boundary;
            }
        }

        return self.maxLatencyNs();
    }

    /// Estimate latency at a percentile in milliseconds.
    pub fn latencyPercentileMs(self: *const Metrics, percentile: f64) f64 {
        return @as(f64, @floatFromInt(self.latencyPercentileNs(percentile))) / @as(f64, @floatFromInt(Constants.TimeConstants.ns_per_ms));
    }

    /// Returns an aggregated latency summary.
    pub fn getLatencySummary(self: *const Metrics) LatencySummary {
        return .{
            .samples = self.histogramSampleCount(),
            .min_ns = self.minLatencyNs(),
            .max_ns = self.maxLatencyNs(),
            .avg_ns = self.avgLatencyNs(),
            .p50_ns = self.latencyPercentileNs(50.0),
            .p95_ns = self.latencyPercentileNs(95.0),
            .p99_ns = self.latencyPercentileNs(99.0),
        };
    }

    /// Returns total sink write errors across all tracked sinks.
    pub fn totalSinkErrors(self: *const Metrics) u64 {
        var total: u64 = 0;
        for (self.sink_metrics.items) |metric| {
            total += metric.getWriteErrors();
        }
        return total;
    }

    /// Returns total sink flush count across all tracked sinks.
    pub fn totalSinkFlushes(self: *const Metrics) u64 {
        var total: u64 = 0;
        for (self.sink_metrics.items) |metric| {
            total += metric.getFlushCount();
        }
        return total;
    }

    /// Returns age in milliseconds since the last recorded log entry.
    ///
    /// Returns null when no record has been logged yet.
    pub fn lastRecordAgeMs(self: *const Metrics) ?i64 {
        const last = @as(i64, self.last_record_time.load(.monotonic));
        if (last <= 0) return null;

        const age = Utils.currentMillis() - last;
        return if (age < 0) 0 else age;
    }

    /// Formats metrics as a human-readable string.
    ///
    /// Arguments:
    ///     allocator: Allocator for the result string.
    ///
    /// Returns:
    ///     A formatted string describing the metrics (caller must free).
    pub fn format(self: *Metrics, allocator: std.mem.Allocator) ![]u8 {
        const snapshot = self.getSnapshot();
        return try std.fmt.allocPrint(allocator,
            \\Logly Metrics
            \\  Total Records: {d}
            \\  Total Bytes: {d}
            \\  Dropped: {d}
            \\  Errors: {d}
            \\  Uptime: {d}ms
            \\  Rate: {d:.2} records/sec
            \\  Throughput: {d:.2} bytes/sec
        , .{
            snapshot.total_records,
            snapshot.total_bytes,
            snapshot.dropped_records,
            snapshot.error_count,
            snapshot.uptime_ms,
            snapshot.records_per_second,
            snapshot.bytes_per_second,
        });
    }

    /// Formats level breakdown as a human-readable string.
    ///
    /// Arguments:
    ///     allocator: Allocator for the result string.
    ///
    /// Returns:
    ///     A formatted string describing levels with counts > 0 (caller must free).
    pub fn formatLevelBreakdown(self: *Metrics, allocator: std.mem.Allocator) ![]u8 {
        const snapshot = self.getSnapshot();
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        var list_writer = Utils.ArrayListWriter.init(&buf, allocator);
        const writer = &list_writer.writer;

        try writer.writeAll("Level Breakdown:");
        var has_levels = false;
        for (0..Constants.LevelConstants.count) |i| {
            const count = snapshot.level_counts[i];
            if (count > 0) {
                if (has_levels) {
                    try writer.writeAll(",");
                }
                try writer.writeByte(' ');
                try writer.writeAll(indexToLevelName(i));
                try writer.writeByte(':');
                try Utils.writeInt(writer, count);
                has_levels = true;
            }
        }
        if (!has_levels) {
            try writer.writeAll(" (none)");
        }

        return buf.toOwnedSlice(allocator);
    }

    /// Records a log for a custom level.
    /// Custom levels use the same total_records and total_bytes counters.
    pub fn recordCustomLog(self: *Metrics, bytes: u64) void {
        _ = self.total_records.fetchAdd(1, .monotonic);
        _ = self.total_bytes.fetchAdd(@truncate(bytes), .monotonic);
        self.last_record_time.store(@truncate(Utils.currentMillis()), .monotonic);
    }

    /// Alias for recordLog
    pub const record = recordLog;
    pub const log = recordLog;

    /// Alias for recordDrop
    pub const drop = recordDrop;
    pub const dropped = recordDrop;

    /// Alias for recordError
    pub const recordErr = recordError;

    /// Alias for getSnapshot
    pub const metricsSnapshot = getSnapshot;

    /// Alias for formatLevelBreakdown
    pub const levels = formatLevelBreakdown;
    pub const breakdown = formatLevelBreakdown;

    /// Returns true if any records have been logged.
    pub fn hasRecords(self: *const Metrics) bool {
        return self.total_records.load(.monotonic) > 0;
    }

    /// Returns the total record count.
    pub fn totalRecordCount(self: *const Metrics) u64 {
        return @as(u64, self.total_records.load(.monotonic));
    }

    /// Returns the total bytes logged.
    pub fn totalBytesLogged(self: *const Metrics) u64 {
        return @as(u64, self.total_bytes.load(.monotonic));
    }

    /// Returns the uptime in milliseconds.
    pub fn uptime(self: *const Metrics) i64 {
        return Utils.currentMillis() - self.start_time;
    }

    /// Returns records per second rate.
    pub fn rate(self: *Metrics) f64 {
        const snapshot_data = self.getSnapshot();
        return snapshot_data.records_per_second;
    }

    /// Returns the error count.
    pub fn errorCount(self: *const Metrics) u64 {
        return @as(u64, self.error_count.load(.monotonic));
    }

    /// Returns the dropped records count.
    pub fn droppedCount(self: *const Metrics) u64 {
        return @as(u64, self.dropped_records.load(.monotonic));
    }

    /// Returns the error rate (0.0 - 1.0).
    pub fn errorRate(self: *const Metrics) f64 {
        const total = self.totalRecordCount();
        if (total == 0) return 0;
        const errors = self.errorCount();
        return @as(f64, @floatFromInt(errors)) / @as(f64, @floatFromInt(total));
    }

    /// Returns the drop rate (0.0 - 1.0).
    pub fn dropRate(self: *const Metrics) f64 {
        const total = self.totalRecordCount();
        if (total == 0) return 0;
        const drops = self.droppedCount();
        return @as(f64, @floatFromInt(drops)) / @as(f64, @floatFromInt(total));
    }

    /// Returns true if error rate exceeds threshold.
    pub fn hasHighErrorRate(self: *const Metrics, threshold: f64) bool {
        return self.errorRate() > threshold;
    }

    /// Returns true if drop rate exceeds threshold.
    pub fn hasHighDropRate(self: *const Metrics, threshold: f64) bool {
        return self.dropRate() > threshold;
    }

    /// Returns count for specific level.
    pub fn levelCount(self: *const Metrics, level: Level) u64 {
        const idx = levelToIndex(level);
        return @as(u64, self.level_counts[idx].load(.monotonic));
    }

    /// Resets the counter for a single log level without affecting other metrics.
    pub fn resetLevelMetrics(self: *Metrics, level: Level) void {
        const idx = levelToIndex(level);
        self.level_counts[idx].store(@as(Constants.AtomicUnsigned, 0), .monotonic);
    }

    /// Alias for resetLevelMetrics.
    pub const clearLevelMetrics = resetLevelMetrics;

    /// Returns the number of sinks being tracked.
    pub fn sinkCount(self: *const Metrics) usize {
        return self.sink_metrics.items.len;
    }

    /// Returns uptime in seconds.
    pub fn uptimeSeconds(self: *const Metrics) f64 {
        return @as(f64, @floatFromInt(self.uptime())) / @as(f64, Constants.TimeConstants.ms_per_second);
    }

    /// Records a flush operation on a sink.
    pub fn recordSinkFlush(self: *Metrics, sink_index: usize) void {
        if (sink_index < self.sink_metrics.items.len) {
            _ = self.sink_metrics.items[sink_index].flush_count.fetchAdd(1, .monotonic);
        }
    }

    /// Get sink metrics by index.
    pub fn getSinkMetrics(self: *const Metrics, sink_index: usize) ?SinkMetrics {
        if (sink_index < self.sink_metrics.items.len) {
            return self.sink_metrics.items[sink_index];
        }
        return null;
    }

    /// Get sink metrics by name.
    pub fn getSinkMetricsByName(self: *const Metrics, name: []const u8) ?SinkMetrics {
        for (self.sink_metrics.items) |metric| {
            if (std.mem.eql(u8, metric.name, name)) {
                return metric;
            }
        }
        return null;
    }

    /// Returns true if any errors have occurred.
    pub fn hasErrors(self: *const Metrics) bool {
        return self.errorCount() > 0;
    }

    /// Returns true if any records have been dropped.
    pub fn hasDropped(self: *const Metrics) bool {
        return self.droppedCount() > 0;
    }

    /// Get bytes per second throughput.
    pub fn bytesPerSecond(self: *Metrics) f64 {
        const snapshot_data = self.getSnapshot();
        return snapshot_data.bytes_per_second;
    }

    /// Alias for reset
    pub const clear = reset;

    /// Alias for uptimeSeconds
    pub const uptimeSec = uptimeSeconds;

    /// Alias for bytesPerSecond
    pub const throughput = bytesPerSecond;

    /// Alias for initWithConfig
    pub const createWithConfig = initWithConfig;
    pub const newWithConfig = initWithConfig;

    /// Alias for setRecordLoggedCallback
    pub const onRecordLogged = setRecordLoggedCallback;
    pub const setOnRecordLogged = setRecordLoggedCallback;

    /// Alias for setSnapshotCallback
    pub const onSnapshot = setSnapshotCallback;
    pub const setOnSnapshot = setSnapshotCallback;

    /// Alias for setThresholdCallback
    pub const onThreshold = setThresholdCallback;
    pub const setOnThreshold = setThresholdCallback;

    /// Alias for setErrorCallback
    pub const onError = setErrorCallback;
    pub const setOnError = setErrorCallback;

    /// Alias for getConfig
    pub const getConfiguration = getConfig;
    pub const configuration = getConfig;

    /// Alias for isEnabled
    pub const enabled = isEnabled;
    pub const isActive = isEnabled;

    /// Alias for recordLogWithLatency
    pub const recordWithLatency = recordLogWithLatency;
    pub const logWithLatency = recordLogWithLatency;

    /// Alias for recordSinkWrite
    pub const sinkWrite = recordSinkWrite;
    pub const recordSinkWriteOp = recordSinkWrite;

    /// Alias for recordSinkError
    pub const sinkError = recordSinkError;
    pub const recordSinkErrorOp = recordSinkError;

    /// Alias for takeSnapshot
    pub const captureSnapshot = takeSnapshot;
    pub const takeSnapshotNow = takeSnapshot;

    /// Alias for getHistory
    pub const getSnapshots = getHistory;
    pub const snapshots = getHistory;

    /// Alias for exportMetrics
    pub const exportData = exportMetrics;
    pub const toString = exportMetrics;

    /// Alias for exportJson
    pub const json = exportJson;
    pub const toJson = exportJson;

    /// Alias for exportPrometheus
    pub const prometheus = exportPrometheus;
    pub const toPrometheus = exportPrometheus;

    /// Alias for exportStatsd
    pub const statsd = exportStatsd;
    pub const toStatsd = exportStatsd;

    /// Alias for avgLatencyNs
    pub const avgLatency = avgLatencyNs;
    pub const averageLatency = avgLatencyNs;

    /// Alias for minLatencyNs
    pub const minLatency = minLatencyNs;

    /// Alias for maxLatencyNs
    pub const maxLatency = maxLatencyNs;

    /// Alias for getHistogram
    pub const latencyHistogram = getHistogram;
    pub const getLatencyHistogram = getHistogram;

    /// Alias for latencyPercentileNs
    pub const latencyPercentile = latencyPercentileNs;
    pub const percentileNs = latencyPercentileNs;

    /// Alias for latencyPercentileMs
    pub const percentileMs = latencyPercentileMs;

    /// Alias for getLatencySummary
    pub const latencySummary = getLatencySummary;
    pub const summaryLatency = getLatencySummary;

    /// Alias for totalSinkErrors
    pub const sinkErrorsTotal = totalSinkErrors;

    /// Alias for totalSinkFlushes
    pub const sinkFlushesTotal = totalSinkFlushes;

    /// Alias for lastRecordAgeMs
    pub const recordAgeMs = lastRecordAgeMs;
    pub const ageSinceLastRecordMs = lastRecordAgeMs;

    /// Alias for format
    pub const formatMetrics = format;
    pub const stringify = format;

    /// Alias for recordCustomLog
    pub const recordCustom = recordCustomLog;
    pub const customLog = recordCustomLog;

    /// Alias for hasRecords
    pub const hasData = hasRecords;
    pub const isEmpty = hasRecords;

    /// Alias for totalRecordCount
    pub const recordCount = totalRecordCount;
    pub const totalRecords = totalRecordCount;

    /// Alias for totalBytesLogged
    pub const bytesLogged = totalBytesLogged;
    pub const totalBytes = totalBytesLogged;

    /// Alias for rate
    pub const recordsPerSecond = rate;
    pub const recordsPerSec = rate;

    /// Alias for errorCount
    pub const errorTotal = errorCount;
    pub const totalErrors = errorCount;

    /// Alias for droppedCount
    pub const dropTotal = droppedCount;
    pub const totalDropped = droppedCount;

    /// Alias for errorRate
    pub const failureRate = errorRate;

    /// Alias for dropRate
    pub const dropPercentage = dropRate;

    /// Alias for hasHighErrorRate
    pub const highErrorRate = hasHighErrorRate;
    pub const errorRateHigh = hasHighErrorRate;

    /// Alias for hasHighDropRate
    pub const highDropRate = hasHighDropRate;
    pub const dropRateHigh = hasHighDropRate;

    /// Alias for levelCount
    pub const countForLevel = levelCount;
    pub const levelRecords = levelCount;

    /// Alias for sinkCount
    pub const sinks = sinkCount;
    pub const sinkTotal = sinkCount;

    /// Alias for recordSinkFlush
    pub const sinkFlush = recordSinkFlush;
    pub const recordSinkFlushOp = recordSinkFlush;

    /// Alias for getSinkMetrics
    pub const sinkMetrics = getSinkMetrics;
    pub const getSinkStats = getSinkMetrics;

    /// Alias for getSinkMetricsByName
    pub const sinkMetricsByName = getSinkMetricsByName;
    pub const getSinkStatsByName = getSinkMetricsByName;

    /// Alias for hasErrors
    pub const hasFailures = hasErrors;

    /// Alias for hasDropped
    pub const hasDrops = hasDropped;
};

/// Pre-built metrics configurations.
pub const MetricsPresets = struct {
    /// Creates a basic metrics instance.
    pub fn basic(allocator: std.mem.Allocator) Metrics {
        return Metrics.init(allocator);
    }

    /// Alias for basic
    pub const simple = basic;
    pub const minimal = basic;

    /// Creates a metrics sink configuration.
    pub fn createMetricsSink(file_path: []const u8) @import("sink.zig").SinkConfig {
        return .{
            .path = file_path,
            .json = true,
            .color = false,
        };
    }

    /// Alias for createMetricsSink
    pub const metricsSink = createMetricsSink;
    pub const sink = createMetricsSink;
};

test "metrics basic" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    metrics.recordLog(.info, 100);
    metrics.recordLog(.info, 150);
    metrics.recordError();

    const snapshot_data = metrics.getSnapshot();
    try std.testing.expectEqual(@as(u64, 2), snapshot_data.total_records);
    try std.testing.expectEqual(@as(u64, 250), snapshot_data.total_bytes);
    try std.testing.expectEqual(@as(u64, 1), snapshot_data.error_count);
}

test "metrics rates" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    metrics.recordLog(.info, 100);
    metrics.recordError();
    metrics.recordDrop();

    try std.testing.expect(metrics.errorRate() > 0);
    try std.testing.expect(metrics.dropRate() > 0);
}

test "metrics level count" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    metrics.recordLog(.info, 50);
    metrics.recordLog(.info, 50);
    metrics.recordLog(.err, 100);

    try std.testing.expectEqual(@as(u64, 2), metrics.levelCount(.info));
    try std.testing.expectEqual(@as(u64, 1), metrics.levelCount(.err));
}

test "metrics reset level count" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    metrics.recordLog(.info, 50);
    metrics.recordLog(.err, 100);

    try std.testing.expectEqual(@as(u64, 1), metrics.levelCount(.info));
    try std.testing.expectEqual(@as(u64, 1), metrics.levelCount(.err));

    metrics.resetLevelMetrics(.info);

    try std.testing.expectEqual(@as(u64, 0), metrics.levelCount(.info));
    try std.testing.expectEqual(@as(u64, 1), metrics.levelCount(.err));
}

test "metrics reset" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    metrics.recordLog(.info, 100);
    try std.testing.expect(metrics.hasRecords());

    metrics.reset();
    try std.testing.expect(!metrics.hasRecords());
}

test "metrics sink tracking" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    const idx = try metrics.addSink("test_sink");
    metrics.recordSinkWrite(idx, 100);
    metrics.recordSinkFlush(idx);

    const sink = metrics.getSinkMetrics(idx);
    try std.testing.expect(sink != null);
    try std.testing.expectEqual(@as(u64, 1), sink.?.records_written.load(.monotonic));
    try std.testing.expectEqual(@as(u64, 100), sink.?.bytes_written.load(.monotonic));
    try std.testing.expectEqual(@as(u64, 1), sink.?.flush_count.load(.monotonic));
}

test "metrics callback setters" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    // Test that setters don't crash
    const S = struct {
        fn logCallback(_: Level, _: u64) void {}
        fn snapshotCallback(_: *const Metrics.Snapshot) void {}
        fn thresholdCallback(_: Metrics.MetricType, _: u64, _: u64) void {}
        fn errorCallback(_: Metrics.ErrorEvent, _: u64) void {}
    };

    metrics.setRecordLoggedCallback(S.logCallback);
    metrics.setSnapshotCallback(S.snapshotCallback);
    metrics.setThresholdCallback(S.thresholdCallback);
    metrics.setErrorCallback(S.errorCallback);

    try std.testing.expect(metrics.on_record_logged != null);
    try std.testing.expect(metrics.on_metrics_snapshot != null);
}

test "metrics helper methods" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    metrics.recordLog(.info, 100);
    metrics.recordError();
    metrics.recordDrop();

    try std.testing.expect(metrics.hasErrors());
    try std.testing.expect(metrics.hasDropped());
    try std.testing.expect(metrics.isEnabled() == false); // default config has enabled = false
}

test "metrics latency summary and percentiles" {
    var metrics = Metrics.initWithConfig(std.testing.allocator, .{
        .track_latency = true,
        .enable_histogram = true,
    });
    defer metrics.deinit();

    metrics.recordLogWithLatency(.info, 100, 1_000_000);
    metrics.recordLogWithLatency(.info, 100, 5_000_000);
    metrics.recordLogWithLatency(.info, 100, 10_000_000);

    const p50 = metrics.latencyPercentileNs(50.0);
    const p95 = metrics.latencyPercentileNs(95.0);
    const summary = metrics.getLatencySummary();

    try std.testing.expect(summary.hasSamples());
    try std.testing.expect(p50 > 0);
    try std.testing.expect(p95 >= p50);
    try std.testing.expect(summary.p99_ns >= summary.p95_ns);
}

test "metrics sink totals and last record age" {
    var metrics = Metrics.init(std.testing.allocator);
    defer metrics.deinit();

    try std.testing.expectEqual(@as(?i64, null), metrics.lastRecordAgeMs());

    const sink_a = try metrics.addSink("sink_a");
    const sink_b = try metrics.addSink("sink_b");

    metrics.recordSinkError(sink_a);
    metrics.recordSinkError(sink_b);
    metrics.recordSinkFlush(sink_a);
    metrics.recordSinkFlush(sink_b);
    metrics.recordSinkFlush(sink_b);

    metrics.recordLog(.info, 42);

    const age_ms = metrics.lastRecordAgeMs();
    try std.testing.expect(age_ms != null);
    try std.testing.expect(age_ms.? >= 0);

    try std.testing.expectEqual(@as(u64, 2), metrics.totalSinkErrors());
    try std.testing.expectEqual(@as(u64, 3), metrics.totalSinkFlushes());
}

test "metrics prometheus export uses configured names and breakdowns" {
    var metrics = Metrics.initWithConfig(std.testing.allocator, Config.MetricsConfig.production().prometheus().withPrefix("svc.api"));
    defer metrics.deinit();

    metrics.recordLog(.info, 100);
    metrics.recordLog(.err, 50);
    const sink_idx = try metrics.addSink("file\"main");
    metrics.recordSinkWrite(sink_idx, 150);
    metrics.recordSinkError(sink_idx);

    const exported = try metrics.exportPrometheus(std.testing.allocator);
    defer std.testing.allocator.free(exported);

    try std.testing.expect(std.mem.indexOf(u8, exported, "svc_api_records_total 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, exported, "svc_api_level_records_total{level=\"INFO\"} 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, exported, "svc_api_sink_errors_total{sink=\"file\\\"main\"} 1") != null);
}

test "metrics statsd export supports configured prefix" {
    var metrics = Metrics.initWithConfig(std.testing.allocator, Config.MetricsConfig.production().statsd().withPrefix("svc.api"));
    defer metrics.deinit();

    metrics.recordLog(.warning, 25);

    const exported = try metrics.exportStatsd(std.testing.allocator);
    defer std.testing.allocator.free(exported);

    try std.testing.expect(std.mem.indexOf(u8, exported, "svc.api.records.total:1|c") != null);
}
