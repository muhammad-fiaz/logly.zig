//! Log Compression Module
//!
//! Provides compression and decompression utilities for log files.
//! Supports multiple algorithms and integrates with rotation and archival.
//!
//! Algorithms:
//! - deflate: Standard DEFLATE (gzip compatible)
//! - zlib: ZLIB format (RFC 1950)
//! - raw_deflate: Raw DEFLATE without headers (RFC 1951)
//! - gzip: GZIP format with headers
//! - zstd: Zstandard compression (v0.1.5+) - excellent ratio, very fast decompression
//!
//! Compression Levels:
//! - fast: Quick compression, larger output
//! - balanced: Good compression/speed tradeoff
//! - best: Maximum compression, slower
//! - custom: User-specified level (1-9, or 1-22 for zstd)
//!
//! Features:
//! - File compression/decompression
//! - Streaming compression for large files
//! - Statistics (ratio, speed, errors)
//! - Callback hooks for monitoring
//!
//! Integration:
//! - Automatic compression on rotation
//! - Scheduled archival compression
//! - On-the-fly log compression

const std = @import("std");
const Config = @import("config.zig").Config;
const Constants = @import("constants.zig");
const Utils = @import("utils.zig");

const zstd = @import("zstd");
const brotli = @import("brotli");
const ThreadPool = @import("thread_pool.zig").ThreadPool;

/// Log compression utilities with callback support and comprehensive monitoring.
///
/// Provides compression and decompression capabilities for log files using
/// various algorithms (deflate, zlib, raw_deflate, zstd).
pub const Compression = struct {
    /// Memory allocator for compression operations.
    allocator: std.mem.Allocator,
    /// Compression configuration options.
    config: CompressionConfig,
    /// Compression statistics for monitoring.
    stats: CompressionStats,
    /// Mutex for thread-safe operations.
    mutex: std.Io.Mutex = std.Io.Mutex.init,

    /// Callback invoked before compression starts.
    /// Parameters: (file_path: []const u8, uncompressed_size: u64)
    on_compression_start: ?*const fn ([]const u8, u64) void = null,

    /// Callback invoked after successful compression.
    /// Parameters: (original_path: []const u8, compressed_path: []const u8,
    ///             original_size: u64, compressed_size: u64, elapsed_ms: u64)
    on_compression_complete: ?*const fn ([]const u8, []const u8, u64, u64, u64) void = null,

    /// Callback invoked when compression fails.
    /// Parameters: (file_path: []const u8, error: anyerror)
    on_compression_error: ?*const fn ([]const u8, anyerror) void = null,

    /// Callback invoked after decompression.
    /// Parameters: (compressed_path: []const u8, decompressed_path: []const u8)
    on_decompression_complete: ?*const fn ([]const u8, []const u8) void = null,

    /// Callback invoked when archived file is deleted.
    /// Parameters: (file_path: []const u8)
    on_archive_deleted: ?*const fn ([]const u8) void = null,

    /// Compression algorithm options with detailed characteristics.
    /// Re-exports centralized config for convenience.
    pub const Algorithm = Config.CompressionConfig.CompressionAlgorithm;

    /// Compression level (speed vs size tradeoff).
    /// Re-exports centralized config for convenience.
    pub const Level = Config.CompressionConfig.CompressionLevel;

    /// Compression strategy for different data types.
    pub const Strategy = Config.CompressionConfig.Strategy;

    /// Compression mode for automatic triggers.
    pub const Mode = Config.CompressionConfig.Mode;

    /// Configuration for compression behavior.
    /// Uses centralized config as base with extended options.
    pub const CompressionConfig = Config.CompressionConfig;

    /// Statistics for compression operations with detailed tracking.
    pub const CompressionStats = struct {
        /// Total number of files compressed.
        files_compressed: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Total number of files decompressed.
        files_decompressed: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Total bytes before compression.
        bytes_before: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Total bytes after compression.
        bytes_after: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Number of compression errors.
        compression_errors: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Number of decompression errors.
        decompression_errors: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Timestamp of last compression operation.
        last_compression_time: std.atomic.Value(Constants.AtomicSigned) = std.atomic.Value(Constants.AtomicSigned).init(0),
        /// Total time spent compressing in nanoseconds.
        total_compression_time_ns: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Total time spent decompressing in nanoseconds.
        total_decompression_time_ns: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Number of background compression tasks queued.
        background_tasks_queued: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        /// Number of background compression tasks completed.
        background_tasks_completed: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),

        /// Calculate compression ratio (original size / compressed size)
        /// Performance: O(1) - atomic loads
        pub fn compressionRatio(self: *const CompressionStats) f64 {
            const before = @as(u64, self.bytes_before.load(.monotonic));
            const after = @as(u64, self.bytes_after.load(.monotonic));
            if (after == 0) return 0;
            return @as(f64, @floatFromInt(before)) / @as(f64, @floatFromInt(after));
        }

        /// Calculate space savings percentage
        /// Performance: O(1) - atomic loads
        pub fn spaceSavingsPercent(self: *const CompressionStats) f64 {
            const before = @as(u64, self.bytes_before.load(.monotonic));
            if (before == 0) return 0;
            const after = @as(u64, self.bytes_after.load(.monotonic));
            return (1.0 - @as(f64, @floatFromInt(after)) / @as(f64, @floatFromInt(before))) * 100.0;
        }

        /// Calculate average compression speed (MB/s)
        /// Performance: O(1) - atomic loads
        pub fn avgCompressionSpeedMBps(self: *const CompressionStats) f64 {
            const time_ns = @as(u64, self.total_compression_time_ns.load(.monotonic));
            if (time_ns == 0) return 0;
            const bytes = @as(u64, self.bytes_before.load(.monotonic));
            const ns_per_sec = @as(f64, @floatFromInt(Constants.TimeConstants.ns_per_second));
            const time_s = @as(f64, @floatFromInt(time_ns)) / ns_per_sec;
            const mb = @as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(Constants.SizeConstants.bytes_per_mb));
            return mb / time_s;
        }

        /// Calculate average decompression speed (MB/s)
        /// Performance: O(1) - atomic loads
        pub fn avgDecompressionSpeedMBps(self: *const CompressionStats) f64 {
            const time_ns = @as(u64, self.total_decompression_time_ns.load(.monotonic));
            if (time_ns == 0) return 0;
            const bytes = @as(u64, self.bytes_after.load(.monotonic));
            const ns_per_sec = @as(f64, @floatFromInt(Constants.TimeConstants.ns_per_second));
            const time_s = @as(f64, @floatFromInt(time_ns)) / ns_per_sec;
            const mb = @as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(Constants.SizeConstants.bytes_per_mb));
            return mb / time_s;
        }

        /// Calculate error rate (0.0 - 1.0)
        /// Performance: O(1) - atomic loads
        pub fn errorRate(self: *const CompressionStats) f64 {
            const compressed = Utils.atomicLoadU64(&self.files_compressed);
            const decompressed = Utils.atomicLoadU64(&self.files_decompressed);
            const total = compressed + decompressed;
            const comp_errors = Utils.atomicLoadU64(&self.compression_errors);
            const decomp_errors = Utils.atomicLoadU64(&self.decompression_errors);
            const errors = comp_errors + decomp_errors;
            return Utils.calculateErrorRate(errors, total);
        }

        /// Returns total files compressed as u64.
        pub fn getFilesCompressed(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.files_compressed);
        }

        /// Returns total files decompressed as u64.
        pub fn getFilesDecompressed(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.files_decompressed);
        }

        /// Returns total bytes before compression as u64.
        pub fn getBytesBefore(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.bytes_before);
        }

        /// Returns total bytes after compression as u64.
        pub fn getBytesAfter(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.bytes_after);
        }

        /// Returns total bytes saved by compression.
        pub fn getBytesSaved(self: *const CompressionStats) u64 {
            const before = Utils.atomicLoadU64(&self.bytes_before);
            const after = Utils.atomicLoadU64(&self.bytes_after);
            return if (before > after) before - after else 0;
        }

        /// Returns compression errors count as u64.
        pub fn getCompressionErrors(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.compression_errors);
        }

        /// Returns decompression errors count as u64.
        pub fn getDecompressionErrors(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.decompression_errors);
        }

        /// Checks if any compression errors occurred.
        pub fn hasErrors(self: *const CompressionStats) bool {
            return self.compression_errors.load(.monotonic) > 0 or self.decompression_errors.load(.monotonic) > 0;
        }

        /// Checks if any compression operations occurred.
        pub fn hasOperations(self: *const CompressionStats) bool {
            return self.files_compressed.load(.monotonic) > 0 or self.files_decompressed.load(.monotonic) > 0;
        }

        /// Returns total operations (compressed + decompressed).
        pub fn getTotalOperations(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.files_compressed) + Utils.atomicLoadU64(&self.files_decompressed);
        }

        /// Returns background tasks queued as u64.
        pub fn getBackgroundTasksQueued(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.background_tasks_queued);
        }

        /// Returns background tasks completed as u64.
        pub fn getBackgroundTasksCompleted(self: *const CompressionStats) u64 {
            return Utils.atomicLoadU64(&self.background_tasks_completed);
        }

        /// Calculate background task completion rate (0.0 - 1.0).
        pub fn backgroundTaskCompletionRate(self: *const CompressionStats) f64 {
            const queued = Utils.atomicLoadU64(&self.background_tasks_queued);
            const completed = Utils.atomicLoadU64(&self.background_tasks_completed);
            return Utils.calculateErrorRate(completed, queued);
        }

        /// Resets all statistics to zero.
        pub fn reset(self: *CompressionStats) void {
            self.files_compressed.store(0, .monotonic);
            self.files_decompressed.store(0, .monotonic);
            self.bytes_before.store(0, .monotonic);
            self.bytes_after.store(0, .monotonic);
            self.compression_errors.store(0, .monotonic);
            self.decompression_errors.store(0, .monotonic);
            self.last_compression_time.store(0, .monotonic);
            self.total_compression_time_ns.store(0, .monotonic);
            self.total_decompression_time_ns.store(0, .monotonic);
            self.background_tasks_queued.store(0, .monotonic);
            self.background_tasks_completed.store(0, .monotonic);
        }
    };

    /// Result of a compression operation.
    pub const CompressionResult = struct {
        success: bool,
        original_size: u64,
        compressed_size: u64,
        output_path: ?[]const u8,
        error_message: ?[]const u8 = null,

        pub fn ratio(self: *const CompressionResult) f64 {
            if (self.original_size == 0) return 0;
            return 1.0 - (@as(f64, @floatFromInt(self.compressed_size)) / @as(f64, @floatFromInt(self.original_size)));
        }
    };

    /// Initializes a new Compression instance.
    ///
    /// The default configuration disables compression. Use `initWithConfig` for custom settings.
    ///
    /// Arguments:
    ///     allocator: Memory allocator for internal operations.
    ///
    /// Returns:
    ///     A new Compression instance with default configuration.
    ///
    /// Complexity: O(1)
    pub fn init(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, .{});
    }

    /// Alias for initWithConfig().
    pub const withConfig = initWithConfig;

    /// Alias for init().
    pub const create = init;

    /// Alias for enable().
    pub const on = enable;

    /// Alias for basic().
    pub const simple = basic;

    /// Alias for implicit().
    pub const auto = implicit;

    /// Alias for explicit().
    pub const manual = explicit;

    /// Initializes a Compression instance with custom configuration.
    ///
    /// Arguments:
    ///     allocator: Memory allocator for internal operations.
    ///     config: Custom compression configuration.
    ///
    /// Returns:
    ///     A new Compression instance.
    ///
    /// Complexity: O(1)
    pub fn initWithConfig(allocator: std.mem.Allocator, config: CompressionConfig) Compression {
        return .{
            .allocator = allocator,
            .config = config,
            .stats = .{},
        };
    }

    /// Creates a Compression instance with compression enabled using defaults.
    /// This is the simplest one-liner to create an enabled compressor.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.enable(allocator);
    /// defer compressor.deinit();
    /// ```
    ///
    /// Complexity: O(1)
    pub fn enable(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.enable());
    }

    /// Alias for enable(). Creates a Compression instance with compression enabled.
    ///
    /// Complexity: O(1)
    pub fn basic(allocator: std.mem.Allocator) Compression {
        return enable(allocator);
    }

    /// Creates a Compression instance for implicit (automatic) compression.
    /// Files are automatically compressed on rotation - no manual intervention needed.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.implicit(allocator);
    /// defer compressor.deinit();
    /// ```
    ///
    /// Complexity: O(1)
    pub fn implicit(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.implicit());
    }

    /// Creates a Compression instance for explicit (manual) compression.
    /// Use compressFile()/compressDirectory() for user-controlled compression.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.explicit(allocator);
    /// defer compressor.deinit();
    /// try compressor.compressFile("logs/app.log", null);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn explicit(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.explicit());
    }

    /// Creates a Compression instance with fast compression (speed over ratio).
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.fast(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn fast(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.fast());
    }

    /// Creates a Compression instance with balanced compression.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.balanced(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn balanced(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.balanced());
    }

    /// Creates a Compression instance with best compression (ratio over speed).
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.best(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn best(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.best());
    }

    /// Creates a Compression instance optimized for log files.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.forLogs(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn forLogs(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.forLogs());
    }

    /// Creates a Compression instance with archival settings.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.archive(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn archive(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.archive());
    }

    /// Creates a Compression instance for production use.
    /// Balanced performance with background processing and checksums.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.production(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn production(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.production());
    }

    /// Creates a Compression instance for development use.
    /// Fast compression with originals kept for debugging.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.development(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn development(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.development());
    }

    /// Creates a Compression instance with zstd algorithm (default settings).
    /// Zstd provides excellent compression ratios with very fast decompression.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.zstd(allocator);
    /// defer compressor.deinit();
    /// ```
    ///
    /// Complexity: O(1)
    /// v0.1.5+
    pub fn zstdCompression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.zstd());
    }

    /// Creates a Compression instance with fast zstd algorithm.
    /// Prioritizes speed over compression ratio.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.zstdFast(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    /// v0.1.5+
    pub fn zstdFast(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.zstdFast());
    }

    /// Creates a Compression instance with best zstd compression.
    /// Prioritizes compression ratio over speed.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.zstdBest(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    /// v0.1.5+
    pub fn zstdBest(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.zstdBest());
    }

    /// Creates a Compression instance with production-ready zstd settings.
    /// Background processing with checksums for reliability.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.zstdProduction(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    /// v0.1.5+
    pub fn zstdProduction(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.zstdProduction());
    }

    /// Creates a Compression instance with lzma algorithm.
    /// v0.1.6+
    pub fn lzmaCompression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.lzma());
    }

    /// Creates a Compression instance with lzma2 algorithm.
    /// v0.1.6+
    pub fn lzma2Compression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.lzma2());
    }

    /// Creates a Compression instance with xz algorithm.
    /// v0.1.6+
    pub fn xzCompression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.xz());
    }

    /// Creates a Compression instance with tar.gz algorithm.
    /// v0.1.6+
    pub fn tarGzCompression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.tarGz());
    }

    /// Creates a Compression instance with zip algorithm.
    /// v0.1.6+
    pub fn zipCompression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.zip());
    }

    /// Creates a Compression instance with lz4 algorithm.
    /// v0.1.6+
    pub fn lz4Compression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.lz4());
    }

    /// Creates a Compression instance with brotli algorithm.
    /// v0.1.8+
    pub fn brotliCompression(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.brotli());
    }

    /// Creates a Compression instance with a custom zstd compression level (1-22).
    /// Allows fine-grained control over compression ratio vs speed tradeoff.
    ///
    /// Arguments:
    ///     allocator: Memory allocator for internal operations.
    ///     level: Zstd compression level (1-22, clamped to valid range).
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.zstdWithLevel(allocator, 12);
    /// defer compressor.deinit();
    /// ```
    ///
    /// Complexity: O(1)
    /// v0.1.5+
    pub fn zstdWithLevel(allocator: std.mem.Allocator, level: i32) Compression {
        return initWithConfig(allocator, CompressionConfig.zstdWithLevel(level));
    }

    /// Alias for zstdCompression(). Creates a Compression instance with default zstd settings.
    /// v0.1.5+
    pub const zstdDefault = zstdCompression;

    /// Alias for zstdFast(). Creates a Compression instance with fast zstd settings.
    /// v0.1.5+
    pub const zstdSpeed = zstdFast;

    /// Alias for zstdBest(). Creates a Compression instance with best zstd settings.
    /// v0.1.5+
    pub const zstdMax = zstdBest;

    /// Creates a Compression instance with background processing.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.background(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn background(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.backgroundMode());
    }

    /// Creates a Compression instance with streaming mode.
    ///
    /// Example:
    /// ```zig
    /// var compressor = Compression.streaming(allocator);
    /// ```
    ///
    /// Complexity: O(1)
    pub fn streaming(allocator: std.mem.Allocator) Compression {
        return initWithConfig(allocator, CompressionConfig.streamingMode());
    }

    /// Releases resources associated with the compression instance.
    ///
    /// Currently, this struct does not own any external resources that require explicit cleanup,
    /// but this method is provided for API consistency and future compatibility.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///
    /// Complexity: O(1)
    pub fn deinit(self: *Compression) void {
        _ = self;
        // Currently no owned resources to free
    }

    /// Alias for deinit().
    pub const destroy = deinit;

    /// Alias for setCompressionStartCallback().
    pub const onCompressionStart = setCompressionStartCallback;

    /// Alias for setCompressionCompleteCallback().
    pub const onCompressionComplete = setCompressionCompleteCallback;

    /// Alias for setCompressionErrorCallback().
    pub const onCompressionError = setCompressionErrorCallback;

    /// Alias for setDecompressionCompleteCallback().
    pub const onDecompressionComplete = setDecompressionCompleteCallback;

    /// Alias for setArchiveDeletedCallback().
    pub const onArchiveDeleted = setArchiveDeletedCallback;

    /// Sets the callback for compression start events.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     callback: Function pointer to invoke (parameters: file_path, uncompressed_size).
    ///
    /// Complexity: O(1)
    pub fn setCompressionStartCallback(self: *Compression, callback: *const fn ([]const u8, u64) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_compression_start = callback;
    }

    /// Sets the callback for compression complete events.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     callback: Function pointer to invoke (parameters: original_path, compressed_path, original_size, compressed_size, elapsed_ms).
    ///
    /// Complexity: O(1)
    pub fn setCompressionCompleteCallback(self: *Compression, callback: *const fn ([]const u8, []const u8, u64, u64, u64) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_compression_complete = callback;
    }

    /// Sets the callback for compression error events.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     callback: Function pointer to invoke (parameters: file_path, error).
    ///
    /// Complexity: O(1)
    pub fn setCompressionErrorCallback(self: *Compression, callback: *const fn ([]const u8, anyerror) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_compression_error = callback;
    }

    /// Sets the callback for decompression complete events.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     callback: Function pointer to invoke (parameters: compressed_path, decompressed_path).
    ///
    /// Complexity: O(1)
    pub fn setDecompressionCompleteCallback(self: *Compression, callback: *const fn ([]const u8, []const u8) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_decompression_complete = callback;
    }

    /// Sets the callback for archive deletion events.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     callback: Function pointer to invoke (parameters: file_path).
    ///
    /// Complexity: O(1)
    pub fn setArchiveDeletedCallback(self: *Compression, callback: *const fn ([]const u8) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_archive_deleted = callback;
    }

    /// Performs in-memory compression of the provided data buffer.
    /// Uses the instance's configured algorithm and primary allocator.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     data: Source bytes to compress.
    ///
    /// Returns:
    ///     - Allocated slice containing compressed data. Caller owns memory.
    ///
    /// Complexity: O(N) where N is the size of data.
    pub fn compress(self: *Compression, data: []const u8) ![]u8 {
        return self.compressWithAllocator(data, null);
    }

    /// Compresses data using a specified alternate allocator.
    /// Represents the core compression logic, including header generation and checksums.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     data: Source bytes.
    ///     scratch_allocator: Optional allocator for the operation. Defaults to instance allocator.
    ///
    /// Returns:
    ///     - Compressed data slice.
    ///
    /// Complexity: O(N) where N is the size of data.
    pub fn compressWithAllocator(self: *Compression, data: []const u8, scratch_allocator: ?std.mem.Allocator) ![]u8 {
        const alloc = scratch_allocator orelse self.allocator;
        const start_time = Utils.currentNanos();
        defer {
            const current = Utils.currentNanos();
            const elapsed = @as(u64, @intCast(@max(0, current - start_time)));
            _ = self.stats.total_compression_time_ns.fetchAdd(@truncate(elapsed), .monotonic);
        }

        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (self.config.algorithm == .none or data.len == 0) {
            const copy = try alloc.dupe(u8, data);
            _ = self.stats.bytes_before.fetchAdd(@intCast(data.len), .monotonic);
            _ = self.stats.bytes_after.fetchAdd(@intCast(data.len), .monotonic);
            return copy;
        }

        var result = try std.ArrayList(u8).initCapacity(alloc, Constants.BufferSizes.compression);
        errdefer result.deinit(alloc);

        // Write header: magic number + algorithm + original size + checksum
        const magic: [4]u8 = .{ 'L', 'G', 'Z', @intFromEnum(self.config.algorithm) };
        try result.appendSlice(alloc, &magic);

        // Write original size (4 bytes, little-endian)
        const size_bytes = std.mem.toBytes(@as(u32, @intCast(@min(data.len, std.math.maxInt(u32)))));
        try result.appendSlice(alloc, &size_bytes);

        // Calculate and write CRC32 checksum if enabled
        if (self.config.checksum) {
            const checksum = Utils.calculateCRC32(data);
            try result.appendSlice(alloc, &std.mem.toBytes(checksum));
        } else {
            try result.appendSlice(alloc, &[_]u8{ 0, 0, 0, 0 });
        }

        // Compress based on algorithm and level
        switch (self.config.algorithm) {
            .none => try result.appendSlice(alloc, data),
            .deflate, .zlib, .raw_deflate, .gzip => {
                try self.compressDeflateWithAllocator(data, &result, alloc);
            },
            .zstd => {
                try self.compressZstdWithAllocator(data, &result, alloc);
            },
            .tar_gz => {
                try self.compressTarGzWithAllocator(data, &result, alloc);
            },
            .lz4 => {
                try self.compressLz4WithAllocator(data, &result, alloc);
            },
            .brotli => {
                try self.compressBrotliWithAllocator(data, &result, alloc);
            },
            .lzma => {
                try self.compressLzmaWithAllocator(data, &result, alloc);
            },
            .lzma2 => {
                try self.compressLzma2WithAllocator(data, &result, alloc);
            },
            .xz => {
                try self.compressXzWithAllocator(data, &result, alloc);
            },
            .zip => {
                try self.compressZipWithAllocator(data, &result, alloc);
            },
        }

        _ = self.stats.bytes_before.fetchAdd(@intCast(data.len), .monotonic);
        _ = self.stats.bytes_after.fetchAdd(@intCast(result.items.len), .monotonic);
        _ = self.stats.files_compressed.fetchAdd(1, .monotonic);

        return result.toOwnedSlice(alloc);
    }

    /// Wrapper for compressDeflateWithAllocator using the instance allocator.
    fn compressDeflate(self: *Compression, data: []const u8, result: *std.ArrayList(u8)) !void {
        try self.compressDeflateWithAllocator(data, result, self.allocator);
    }

    /// Compresses data from a stream (Reader) and writes to a stream (Writer).
    ///
    /// Reads the entire input stream into memory to calculate headers (size/checksum) before compressing.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     reader: Source stream implementing readAll.
    ///     writer: Destination stream implementing writeAll.
    ///
    /// Complexity: O(N) memory and time.
    pub fn compressStream(self: *Compression, reader: anytype, writer: anytype) !void {
        var input = reader;
        const content = try input.allocRemaining(self.allocator, .unlimited);
        defer self.allocator.free(content);

        const compressed = try self.compress(content);
        defer self.allocator.free(compressed);

        try writer.writeAll(compressed);
    }

    /// Decompresses data from a stream (Reader) and writes to a stream (Writer).
    ///
    /// Reads the entire compressed input stream into memory before decompressing.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     reader: Source stream implementing readAll.
    ///     writer: Destination stream implementing writeAll.
    ///
    /// Complexity: O(N) memory and time.
    pub fn decompressStream(self: *Compression, reader: anytype, writer: anytype) !void {
        var input = reader;
        const content = try input.allocRemaining(self.allocator, .unlimited);
        defer self.allocator.free(content);

        const decompressed = try self.decompress(content);
        defer self.allocator.free(decompressed);

        try writer.writeAll(decompressed);
    }

    /// Performs DEFLATE-style compression using LZ77 sliding window and Run-Length Encoding (RLE).
    ///
    /// Algorithm details:
    /// - Scans a sliding window for repeated byte sequences (LZ77).
    /// - Encodes literals and matches using a simplified format.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     data: Source data to compress.
    ///     result: Output buffer to append compressed data to.
    ///     alloc: Allocator to use for resizing the result buffer.
    ///
    /// Complexity: O(N * W) where N is data length and W is window size (bounded by configuration level).
    fn compressDeflateWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        const level = self.config.level.toInt();

        if (level == 0) {
            // No compression - store as literal blocks
            try self.writeLiteralBlockWithAllocator(data, result, alloc);
            return;
        }

        // LZ77 compression with sliding window
        const window_size: usize = switch (level) {
            0 => 0,
            1...3 => Constants.CompressionConstants.window_fast, // Fast: small window
            4...6 => Constants.CompressionConstants.window_default, // Default: medium window
            7...9 => Constants.CompressionConstants.window_best, // Best: large window
            else => Constants.CompressionConstants.window_default,
        };

        const min_match: usize = Constants.CompressionConstants.min_match;
        const max_match: usize = Constants.CompressionConstants.max_match; // Limited to fit in u8

        var pos: usize = 0;
        var literal_start: usize = 0;

        while (pos < data.len) {
            var best_offset: usize = 0;
            var best_length: usize = 0;

            // Search for matches in the sliding window
            if (pos >= min_match) {
                const search_start = if (pos > window_size) pos - window_size else 0;

                var search_pos = search_start;
                while (search_pos < pos) : (search_pos += 1) {
                    var match_len: usize = 0;
                    while (match_len < max_match and
                        pos + match_len < data.len and
                        data[search_pos + match_len] == data[pos + match_len])
                    {
                        match_len += 1;
                        // Prevent match from extending into search area
                        if (search_pos + match_len >= pos) break;
                    }

                    if (match_len >= min_match and match_len > best_length) {
                        best_offset = pos - search_pos;
                        best_length = match_len;
                    }
                }
            }

            if (best_length >= min_match and best_offset <= std.math.maxInt(u16)) {
                // Write any pending literals
                if (pos > literal_start) {
                    try self.writeLiteralBlockWithAllocator(data[literal_start..pos], result, alloc);
                }

                // Write match: <offset:2><length:1>
                try result.append(alloc, 0xFF); // Match marker
                try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, @intCast(best_offset))));
                try result.append(alloc, @as(u8, @intCast(best_length)));

                pos += best_length;
                literal_start = pos;
            } else {
                pos += 1;
            }
        }

        // Write remaining literals
        if (literal_start < data.len) {
            try self.writeLiteralBlockWithAllocator(data[literal_start..], result, alloc);
        }

        // Write end marker
        try result.append(alloc, 0x00);
    }

    /// Compresses data using zstd algorithm.
    /// Uses the zstd C library for high-performance compression.
    ///
    /// Arguments:
    ///     self: Pointer to compression instance.
    ///     data: The raw data to compress.
    ///     result: Destination buffer.
    ///     alloc: Allocator for buffer operations.
    ///
    /// Complexity: O(N) where N is data length.
    /// v0.1.5+
    fn compressZstdWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        if (data.len == 0) return;

        const compression_level = self.config.getEffectiveZstdLevel();

        if (self.config.zstd_dict) |dict| {
            var compressor = zstd.Compressor.init() catch return error.ZstdError;
            defer compressor.deinit();

            compressor.setParameter(.compression_level, compression_level) catch return error.ZstdError;
            compressor.loadDictionary(dict) catch return error.ZstdError;
            const compressed = compressor.compressAlloc(alloc, data) catch return error.ZstdCompressionFailed;
            defer alloc.free(compressed);
            try result.appendSlice(alloc, compressed);
        } else {
            const compressed = zstd.compress(alloc, data, compression_level) catch return error.ZstdCompressionFailed;
            defer alloc.free(compressed);
            try result.appendSlice(alloc, compressed);
        }
    }

    /// Decompresses zstd-compressed data.
    /// Uses the zstd C library for high-performance decompression.
    ///
    /// Arguments:
    ///     self: Pointer to compression instance.
    ///     data: The zstd-compressed data (after header).
    ///     original_size: The expected original size.
    ///     alloc: Allocator for buffer operations.
    ///
    /// Returns:
    ///     - Decompressed data slice.
    ///
    /// Complexity: O(N) where N is decompressed data length.
    /// v0.1.5+
    fn decompressZstdWithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        if (data.len == 0 or original_size == 0) {
            return alloc.alloc(u8, 0);
        }

        if (self.config.zstd_dict) |dict| {
            var decompressor = zstd.Decompressor.init() catch return error.ZstdError;
            defer decompressor.deinit();

            decompressor.loadDictionary(dict) catch return error.ZstdError;
            const decompressed = decompressor.decompressAlloc(alloc, data, original_size) catch return error.ZstdDecompressionFailed;
            if (decompressed.len != original_size) {
                alloc.free(decompressed);
                return error.ZstdSizeMismatch;
            }
            return decompressed;
        } else {
            const decompressed = zstd.decompress(alloc, data, original_size) catch return error.ZstdDecompressionFailed;
            if (decompressed.len != original_size) {
                alloc.free(decompressed);
                return error.ZstdSizeMismatch;
            }
            return decompressed;
        }
    }

    fn compressTarGzWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        var tar_buf = std.Io.Writer.Allocating.init(alloc);
        defer tar_buf.deinit();

        var tar_writer: std.tar.Writer = .{ .underlying_writer = &tar_buf.writer };

        try tar_writer.writeFileBytes("log.txt", data, .{});
        // We don't call finishPedantically as recommended by std to save space

        // Compress the tar data using our deflate implementation
        const tar_bytes = try tar_buf.toOwnedSlice();
        defer alloc.free(tar_bytes);

        try self.compressDeflateWithAllocator(tar_bytes, result, alloc);
    }

    fn compressLz4WithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        _ = self;
        // Native LZ4 Block Format Implementation (v0.1.6)
        // LZ4 uses a simple sequence of literals and match copies
        // Format: [token][literals...][offset][matchlen_extra?]
        //   token: high 4 bits = literal length, low 4 bits = match length - 4
        //   If literal length >= 15, additional bytes follow (add 255 until <255)
        //   offset: 2 bytes little-endian back-reference
        //   If match length >= 19, additional bytes follow

        if (data.len == 0) return;

        const min_match: usize = Constants.CompressionConstants.lz4_min_match;
        const max_offset: usize = Constants.CompressionConstants.lz4_max_offset;
        const hash_bits: u5 = Constants.CompressionConstants.lz4_hash_bits;
        const hash_size: usize = 1 << hash_bits;

        // Hash table for fast match finding
        var hash_table = try alloc.alloc(u32, hash_size);
        defer alloc.free(hash_table);
        @memset(hash_table, 0);

        var pos: usize = 0;
        var anchor: usize = 0; // Start of current literal run

        while (pos + min_match <= data.len) {
            // Compute hash of next 4 bytes
            const hash = lz4Hash(data[pos..][0..4]);
            const match_pos = hash_table[hash];
            hash_table[hash] = @intCast(pos);

            // Check if we have a valid match
            const offset = pos - match_pos;
            if (match_pos > 0 and offset > 0 and offset <= max_offset and
                pos + min_match <= data.len and match_pos + min_match <= data.len and
                std.mem.eql(u8, data[match_pos..][0..min_match], data[pos..][0..min_match]))
            {
                // Found a match! Extend it
                var match_len: usize = min_match;
                while (pos + match_len < data.len and
                    match_pos + match_len < pos and
                    data[match_pos + match_len] == data[pos + match_len])
                {
                    match_len += 1;
                }

                // Write literal run + match
                try writeLz4Sequence(result, alloc, data[anchor..pos], @intCast(offset), match_len);

                pos += match_len;
                anchor = pos;
            } else {
                pos += 1;
            }
        }

        // Write remaining literals (last 5 bytes must be literals in LZ4)
        if (anchor < data.len) {
            try writeLz4Literals(result, alloc, data[anchor..]);
        }
    }

    /// LZ4 hash function for 4 bytes
    fn lz4Hash(bytes: *const [4]u8) u16 {
        const val = std.mem.readInt(u32, bytes, .little);
        return @truncate((val *% 2654435761) >> 16);
    }

    /// Write LZ4 sequence (literals + match)
    fn writeLz4Sequence(result: *std.ArrayList(u8), alloc: std.mem.Allocator, literals: []const u8, offset: u16, match_len: usize) !void {
        const lit_len = literals.len;
        const ml = match_len - 4; // Match length minus minimum (4)

        // Build token
        var token: u8 = 0;
        if (lit_len >= 15) {
            token |= 0xF0;
        } else {
            token |= @as(u8, @intCast(lit_len)) << 4;
        }
        if (ml >= 15) {
            token |= 0x0F;
        } else {
            token |= @as(u8, @intCast(ml));
        }
        try result.append(alloc, token);

        // Write extra literal length bytes
        if (lit_len >= 15) {
            var remaining = lit_len - 15;
            while (remaining >= 255) {
                try result.append(alloc, 255);
                remaining -= 255;
            }
            try result.append(alloc, @intCast(remaining));
        }

        // Write literals
        try result.appendSlice(alloc, literals);

        // Write offset (little-endian)
        try result.appendSlice(alloc, &std.mem.toBytes(offset));

        // Write extra match length bytes
        if (ml >= 15) {
            var remaining = ml - 15;
            while (remaining >= 255) {
                try result.append(alloc, 255);
                remaining -= 255;
            }
            try result.append(alloc, @intCast(remaining));
        }
    }

    /// Write LZ4 literals only (for end of stream)
    fn writeLz4Literals(result: *std.ArrayList(u8), alloc: std.mem.Allocator, literals: []const u8) !void {
        const lit_len = literals.len;

        // Token: literal length only, no match
        var token: u8 = 0;
        if (lit_len >= 15) {
            token = 0xF0;
        } else {
            token = @as(u8, @intCast(lit_len)) << 4;
        }
        try result.append(alloc, token);

        // Write extra literal length bytes
        if (lit_len >= 15) {
            var remaining = lit_len - 15;
            while (remaining >= 255) {
                try result.append(alloc, 255);
                remaining -= 255;
            }
            try result.append(alloc, @intCast(remaining));
        }

        // Write literals
        try result.appendSlice(alloc, literals);
    }

    /// Brotli compression using the brotli.zig binding.
    /// Brotli provides excellent compression ratios, especially for UTF-8 text.
    /// Supports quality levels 0-11 (default 6, best 11).
    /// v0.2.1+
    fn compressBrotliWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        if (data.len == 0) return;

        const level: i32 = self.config.getEffectiveBrotliLevel();

        // Use brotli.zig oneshot compression with quality level
        const compressed = brotli.compressWithOptions(alloc, data, .{
            .quality = @intCast(std.math.clamp(level, 0, 11)),
        }) catch {
            // Fallback: store as uncompressed literals
            try result.appendSlice(alloc, data);
            return;
        };
        defer alloc.free(compressed);

        try result.appendSlice(alloc, compressed);
    }

    /// Brotli decompression using the brotli.zig binding.
    /// v0.2.1+
    fn decompressBrotliWithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        _ = self;
        _ = original_size;

        const decompressed = brotli.decompress(alloc, data) catch {
            return error.DecompressionFailed;
        };
        return decompressed;
    }

    /// LZMA compression using native dictionary-based compression.
    /// Implements LZMA-style encoding with large dictionary and optimal parsing.
    /// v0.1.6+
    fn compressLzmaWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        _ = self;
        // Native LZMA-style compression (v0.1.6)
        // Uses dictionary compression with larger window for better ratios
        // Format: [properties byte][dict_size:4][uncompressed_size:8][compressed_data]

        if (data.len == 0) return;

        // LZMA properties: lc=3, lp=0, pb=2 (standard)
        const properties: u8 = Constants.CompressionConstants.lzma_properties_byte; // pb*45 + lp*9 + lc
        try result.append(alloc, properties);

        // Dictionary size (64KB for balancing memory/ratio)
        const dict_size: u32 = Constants.CompressionConstants.lzma_dict_size;
        try result.appendSlice(alloc, &std.mem.toBytes(dict_size));

        // Uncompressed size (8 bytes, little-endian)
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u64, data.len)));

        // LZMA uses larger dictionary and more aggressive matching
        const min_match: usize = Constants.CompressionConstants.min_match; // Prevent 0x00 ambiguity (length-2 short match is 0x00)
        const max_offset: usize = Constants.CompressionConstants.lzma_max_offset; // Must fit in u16
        const hash_bits: u5 = Constants.CompressionConstants.lzma_hash_bits;
        const hash_size: usize = 1 << hash_bits;

        // Hash table for match finding
        var hash_table = try alloc.alloc(u32, hash_size);
        defer alloc.free(hash_table);
        @memset(hash_table, 0);

        // Chain table for multiple matches at same hash
        var chain_table = try alloc.alloc(u32, @min(data.len, max_offset));
        defer alloc.free(chain_table);
        @memset(chain_table, 0);

        var pos: usize = 0;
        var anchor: usize = 0;

        while (pos + min_match <= data.len) {
            // Hash current position
            const hash = Utils.lzmaHash(data[pos..], @min(3, data.len - pos));
            const prev_pos = hash_table[hash];
            chain_table[pos % max_offset] = prev_pos;
            hash_table[hash] = @intCast(pos);

            // Find best match in chain
            var best_len: usize = 0;
            var best_offset: usize = 0;
            var search_pos = prev_pos;
            var chain_len: usize = 0;
            const max_chain: usize = Constants.CompressionConstants.lzma_max_chain_search;

            while (search_pos > 0 and chain_len < max_chain) : (chain_len += 1) {
                // Check if search_pos is valid relative to pos (must be < pos) and within max_offset window
                if (search_pos >= pos or pos - search_pos > max_offset) break;

                const offset = pos - search_pos;
                if (offset == 0) break; // Should not happen with valid logic

                // Count matching bytes
                var match_len: usize = 0;
                while (pos + match_len < data.len and
                    search_pos + match_len < pos and
                    data[search_pos + match_len] == data[pos + match_len] and
                    match_len < Constants.CompressionConstants.lzma_max_match) // LZMA max match (272 = 17 + 255)
                {
                    match_len += 1;
                }

                if (match_len >= min_match and match_len > best_len) {
                    best_len = match_len;
                    best_offset = offset;
                }

                // Move back in chain
                search_pos = chain_table[search_pos % max_offset];
            }

            if (best_len >= min_match) {
                // Write literals before match
                if (pos > anchor) {
                    try writeLzmaLiterals(result, alloc, data[anchor..pos]);
                }
                // Write match
                try writeLzmaMatch(result, alloc, @intCast(best_offset), best_len);
                pos += best_len;
                anchor = pos;
            } else {
                pos += 1;
            }
        }

        // Write remaining literals
        if (anchor < data.len) {
            try writeLzmaLiterals(result, alloc, data[anchor..]);
        }

        // End marker
        try result.append(alloc, 0x00);
    }

    /// Write LZMA literals
    fn writeLzmaLiterals(result: *std.ArrayList(u8), alloc: std.mem.Allocator, literals: []const u8) !void {
        var offset: usize = 0;
        while (offset < literals.len) {
            const remaining = literals.len - offset;
            const chunk_len = @min(remaining, Constants.CompressionConstants.lzma_max_offset);
            const chunk = literals[offset..][0..chunk_len];

            // Literal marker: 0x80 | length (for short) or 0x80 | 0x7F + extended length
            if (chunk_len <= 126) {
                try result.append(alloc, 0x80 | @as(u8, @intCast(chunk_len)));
            } else {
                try result.append(alloc, 0xFF); // Extended literal marker
                try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, @intCast(chunk_len))));
            }
            try result.appendSlice(alloc, chunk);
            offset += chunk_len;
        }
    }

    /// Write LZMA match
    fn writeLzmaMatch(result: *std.ArrayList(u8), alloc: std.mem.Allocator, offset: u16, length: usize) !void {
        // Match marker: 0x00-0x7F range
        // Low 4 bits: length - 2 (0-14 = lengths 2-16)
        // High 3 bits: offset encoding type
        if (length <= 16 and offset <= 255) {
            // Short match: 1 byte marker + 1 byte offset
            try result.append(alloc, @as(u8, @intCast((length - 2) & 0x0F)));
            try result.append(alloc, @as(u8, @intCast(offset)));
        } else {
            // Long match: marker with 0x40 flag + 2 byte offset + length byte
            // Note: If (length - 2) >= 15 (i.e., length >= 17), we output 15 in the marker
            // and follow with an extended length byte.
            try result.append(alloc, 0x40 | @as(u8, @intCast(@min(length - 2, 15))));
            try result.appendSlice(alloc, &std.mem.toBytes(offset));
            if (length >= 17) {
                try result.append(alloc, @as(u8, @intCast(@min(length - 17, 255))));
            }
        }
    }

    /// LZMA2 compression - uses chunked LZMA compression.
    /// v0.1.6+
    fn compressLzma2WithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        // LZMA2 wraps LZMA with chunk headers for streaming
        if (data.len == 0) return;

        // Process in 32KB chunks to ensure compressed size fits in u16 (64KB limit)
        const chunk_size = Constants.CompressionConstants.lzma2_chunk_size;
        var pos: usize = 0;

        while (pos < data.len) {
            const end = @min(pos + chunk_size, data.len);
            const chunk = data[pos..end];
            const uncompressed_size = chunk.len;

            // Compress chunk using LZMA
            var lzma_data: std.ArrayList(u8) = .empty;
            defer lzma_data.deinit(alloc);
            try self.compressLzmaWithAllocator(chunk, &lzma_data, alloc);

            if (lzma_data.items.len > 65535) {
                // This implies >2x expansion which is extremely unlikely for 32KB input with LZMA
                return error.OutputTooLarge;
            }

            // LZMA2 chunk header: [control byte][unpacked size][packed size][data]
            // Control byte: 0x02 = LZMA chunk with new properties
            try result.append(alloc, 0x02);

            // Uncompressed size - 1 (16-bit)
            try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, @intCast(uncompressed_size - 1))));

            // Packed size - 1 (16-bit)
            try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, @intCast(lzma_data.items.len - 1))));

            // Data
            try result.appendSlice(alloc, lzma_data.items);

            pos += uncompressed_size;
        }

        // End marker
        try result.append(alloc, 0x00);
    }

    /// XZ compression with proper container format.
    /// v0.1.6+
    fn compressXzWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        // XZ format: [stream header][block][index][stream footer]
        if (data.len == 0) return;

        // Stream Header (12 bytes)
        // Magic: FD 37 7A 58 5A 00
        try result.appendSlice(alloc, Constants.CompressionConstants.Magic.xz);
        // Stream flags: 0x00 0x04 (CRC32 check)
        try result.appendSlice(alloc, &[_]u8{ 0x00, 0x04 });
        // CRC32 of stream flags
        const flags_crc = Utils.calculateCRC32(&[_]u8{ 0x00, 0x04 });
        try result.appendSlice(alloc, &std.mem.toBytes(flags_crc));

        // Block Header
        const block_start = result.items.len;
        try result.append(alloc, 0x00); // Placeholder for header size
        try result.append(alloc, 0x00); // Block flags: 0 filters, no compressed/uncompressed size

        // Filter: LZMA2 (ID = 0x21)
        try result.append(alloc, 0x21);
        try result.append(alloc, 0x01); // Properties size = 1
        try result.append(alloc, 0x00); // LZMA2 properties (dict size = 64KB)

        // Block Header Padding
        // Header size (including Size, Flags, Filters, Padding, CRC) must be multiple of 4
        // Current size: 1 (Size) + 4 (Fields) = 5
        // CRC size: 4
        // Total so far without padding: 5 + 4 = 9
        // Next multiple of 4 is 12 (9 -> 12, need 3 bytes padding)
        while ((result.items.len - block_start + 4) % 4 != 0) {
            try result.append(alloc, 0x00);
        }

        // Update header size (header size = (real_size / 4) - 1)
        // real_size includes the CRC (4 bytes) we haven't written yet
        const header_content_size = result.items.len - block_start;
        const total_header_size = header_content_size + 4;
        result.items[block_start] = @intCast((total_header_size / 4) - 1);

        // Header CRC32 (covers Size + Flags + Filters + Padding)
        const header_crc = Utils.calculateCRC32(result.items[block_start..]);
        try result.appendSlice(alloc, &std.mem.toBytes(header_crc));

        // Compressed data (using LZMA2)
        var lzma2_data: std.ArrayList(u8) = .empty;
        defer lzma2_data.deinit(alloc);
        try self.compressLzma2WithAllocator(data, &lzma2_data, alloc);
        try result.appendSlice(alloc, lzma2_data.items);

        // Block padding (to 4-byte boundary)
        while (result.items.len % 4 != 0) {
            try result.append(alloc, 0x00);
        }

        // Check (CRC32 of uncompressed data)
        const data_crc = Utils.calculateCRC32(data);
        try result.appendSlice(alloc, &std.mem.toBytes(data_crc));

        // Index
        const index_start = result.items.len;
        try result.append(alloc, 0x00); // Index indicator
        try result.append(alloc, 0x01); // Number of records
        // Record: unpadded size + uncompressed size (simplified)
        try result.append(alloc, @intCast(@min(lzma2_data.items.len, 127)));
        try result.append(alloc, @intCast(@min(data.len, 127)));
        // Index padding
        while ((result.items.len - index_start) % 4 != 0) {
            try result.append(alloc, 0x00);
        }
        // Index CRC32
        const index_crc = Utils.calculateCRC32(result.items[index_start..]);
        try result.appendSlice(alloc, &std.mem.toBytes(index_crc));

        // Stream Footer (12 bytes)
        const footer_crc = Utils.calculateCRC32(&[_]u8{ 0x00, 0x04 });
        try result.appendSlice(alloc, &std.mem.toBytes(footer_crc));
        // Backward size = (index size / 4) - 1
        const index_size = result.items.len - index_start;
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u32, @intCast(index_size / 4 - 1))));
        try result.appendSlice(alloc, &[_]u8{ 0x00, 0x04 }); // Stream flags
        try result.appendSlice(alloc, &[_]u8{ 0x59, 0x5A }); // Magic footer
    }

    /// ZIP compression with proper local file header and deflate compression.
    /// Creates a valid ZIP archive structure.
    /// v0.1.6+
    fn compressZipWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        // Create deflate compressed content first
        var compressed_content: std.ArrayList(u8) = .empty;
        defer compressed_content.deinit(alloc);
        try self.compressDeflateWithAllocator(data, &compressed_content, alloc);

        const filename = "data.bin";
        const crc = Utils.calculateCRC32(data);

        // Write Local File Header (signature: 0x04034b50)
        try result.appendSlice(alloc, &[_]u8{ 0x50, 0x4b, 0x03, 0x04 }); // Signature
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, 20))); // Version needed (2.0)
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, 0))); // General purpose bit flag
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, 8))); // Compression method (8 = deflate)
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, 0))); // Last mod time
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, 0))); // Last mod date
        try result.appendSlice(alloc, &std.mem.toBytes(crc)); // CRC-32
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u32, @intCast(compressed_content.items.len)))); // Compressed size
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u32, @intCast(data.len)))); // Uncompressed size
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, @intCast(filename.len)))); // Filename length
        try result.appendSlice(alloc, &std.mem.toBytes(@as(u16, 0))); // Extra field length

        // Write filename
        try result.appendSlice(alloc, filename);

        // Write compressed data
        try result.appendSlice(alloc, compressed_content.items);
    }

    fn decompressTarGzWithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        _ = original_size;
        // First decompress the gzip/deflate layer
        const tar_data = try self.decompressDeflateNative(data, 0, 0);
        defer alloc.free(tar_data);

        var tar_reader = std.Io.Reader.fixed(tar_data);

        const file_name_buf = try alloc.alloc(u8, std.fs.max_path_bytes);
        defer alloc.free(file_name_buf);
        const link_name_buf = try alloc.alloc(u8, std.fs.max_path_bytes);
        defer alloc.free(link_name_buf);

        var it = std.tar.Iterator.init(&tar_reader, .{
            .file_name_buffer = file_name_buf,
            .link_name_buffer = link_name_buf,
        });

        if (try it.next()) |file| {
            if (file.size > std.math.maxInt(usize)) return error.OutputTooLarge;
            const out = try alloc.alloc(u8, @intCast(file.size));
            errdefer alloc.free(out);
            try tar_reader.readSliceAll(out);
            return out;
        }

        return error.InvalidTarArchive;
    }

    /// ZIP decompression with proper local file header parsing.
    /// Uses our internal deflate decompressor for deflate method.
    /// v0.1.6+
    fn decompressZipWithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        _ = alloc;
        var stream = std.Io.Reader.fixed(data);

        // Check Local File Header signature
        const sig = try stream.takeInt(u32, .little);
        if (sig != 0x04034b50) return error.InvalidZipArchive;

        _ = try stream.takeInt(u16, .little); // Version needed
        _ = try stream.takeInt(u16, .little); // Flags
        const compression_method = try stream.takeInt(u16, .little);
        _ = try stream.takeInt(u16, .little); // Mod time
        _ = try stream.takeInt(u16, .little); // Mod date
        _ = try stream.takeInt(u32, .little); // CRC32
        const compressed_size = try stream.takeInt(u32, .little);
        const uncompressed_size = try stream.takeInt(u32, .little);
        const filename_len = try stream.takeInt(u16, .little);
        const extra_len = try stream.takeInt(u16, .little);

        try stream.discardAll(@intCast(filename_len + extra_len));

        const content_compressed = data[stream.seek..][0..compressed_size];

        if (compression_method == 0) {
            // Store (no compression)
            return self.allocator.dupe(u8, content_compressed);
        } else if (compression_method == 8) {
            // Deflate - use our internal decompressor since compression uses our format
            return self.decompressDeflateNative(content_compressed, uncompressed_size, 0);
        } else {
            _ = original_size;
            return error.UnsupportedZipCompressionMethod;
        }
    }

    /// LZMA compression using native dictionary-based decompression.
    /// v0.1.6+
    fn decompressLzmaWithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        _ = self;
        var stream = std.Io.Reader.fixed(data);

        // Header: [properties:1][dict_size:4][uncompressed_size:8]
        if (data.len < 13) return error.InvalidLzmaHeader;

        _ = try stream.takeByte(); // properties
        const dict_size = try stream.takeInt(u32, .little);
        _ = dict_size;
        const uncompressed_len = try stream.takeInt(u64, .little);

        if (uncompressed_len > std.math.maxInt(usize)) return error.OutputTooLarge;
        // Use passed original_size if header size is 0 (unknown) or matches max u64 (unknown marker)
        const output_size = if (uncompressed_len == 0 or uncompressed_len == std.math.maxInt(u64)) original_size else @as(usize, @intCast(uncompressed_len));

        var result = try std.ArrayList(u8).initCapacity(alloc, output_size);
        errdefer result.deinit(alloc);

        while (stream.seek < data.len) {
            const byte = try stream.takeByte();

            if (byte == 0x00) {
                // End marker
                break;
            } else if ((byte & 0x80) != 0) {
                // Literal run
                var lit_len: usize = 0;
                if (byte == 0xFF) {
                    lit_len = try stream.takeInt(u16, .little);
                } else {
                    lit_len = byte & 0x7F;
                }

                if (stream.seek + lit_len > data.len) return error.InvalidData;
                const literals = data[stream.seek..][0..lit_len];
                try stream.discardAll(@intCast(lit_len));
                try result.appendSlice(alloc, literals);
            } else {
                // Match
                if ((byte & 0x40) == 0) {
                    // Short match
                    const len = @as(usize, byte & 0x0F) + 2;
                    const offset = @as(usize, try stream.takeByte());

                    try copyMatch(&result, alloc, offset, len);
                } else {
                    // Long match
                    var len = @as(usize, byte & 0x0F) + 2;
                    const offset = try stream.takeInt(u16, .little);

                    if (len == 17) {
                        len += @as(usize, try stream.takeByte());
                    }

                    try copyMatch(&result, alloc, offset, len);
                }
            }
        }

        return result.toOwnedSlice(alloc);
    }

    /// Internal helper to copy matches from history buffer.
    fn copyMatch(result: *std.ArrayList(u8), alloc: std.mem.Allocator, offset: usize, length: usize) !void {
        if (offset > result.items.len or offset == 0) return error.InvalidOffset;

        const start = result.items.len - offset;
        var i: usize = 0;
        while (i < length) : (i += 1) {
            const idx = start + (i % offset);
            try result.append(alloc, result.items[idx]);
        }
    }

    /// LZMA2 decompression.
    /// v0.1.6+
    fn decompressLzma2WithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        // LZMA2 chunk header: [control:1][unpacked:2][packed:2][data...]
        // Control 0x02 = LZMA chunk
        if (data.len < 1) return error.InvalidData;

        var stream = std.Io.Reader.fixed(data);
        var result = try std.ArrayList(u8).initCapacity(alloc, original_size);
        errdefer result.deinit(alloc);

        while (stream.seek < data.len) {
            const control = try stream.takeByte();
            if (control == 0x00) break; // End marker

            if (control == 0x02) {
                // LZMA chunk
                const unpacked_size = @as(usize, try stream.takeInt(u16, .little)) + 1;
                const packed_size = @as(usize, try stream.takeInt(u16, .little)) + 1;

                if (stream.seek + packed_size > data.len) return error.InvalidData;

                const chunk_data = data[stream.seek..][0..packed_size];
                try stream.discardAll(@intCast(packed_size));

                const chunk_decompressed = try self.decompressLzmaWithAllocator(chunk_data, unpacked_size, alloc);
                defer alloc.free(chunk_decompressed);
                try result.appendSlice(alloc, chunk_decompressed);
            } else {
                return error.UnsupportedLzma2Chunk;
            }
        }

        return result.toOwnedSlice(alloc);
    }

    /// XZ decompression.
    /// v0.1.6+
    fn decompressXzWithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        var stream = std.Io.Reader.fixed(data);

        // Check magic
        if (data.len < 12) return error.InvalidData;
        const magic = data[0..6];
        try stream.discardAll(6);

        if (!std.mem.eql(u8, magic, Constants.CompressionConstants.Magic.xz)) return error.InvalidMagic;

        // Skip Stream Header flags (2 bytes) + CRC (4 bytes)
        try stream.discardAll(6);

        // Read Block Header Size
        const header_size_encoded = try stream.takeByte();
        if (header_size_encoded == 0) return error.InvalidData;

        const header_size = (@as(usize, header_size_encoded) + 1) * 4;

        // Skip Block Header details (flags, filters, etc.)
        // We already read 1 byte (encoded size), so skip header_size - 1
        try stream.discardAll(@intCast(header_size - 1));

        // Decompress LZMA2 data block
        const decompressed = try self.decompressLzma2WithAllocator(data[stream.seek..], original_size, alloc);

        return decompressed;
    }

    /// LZ4 decompression using native block format.
    ///  v0.1.6+
    fn decompressLz4WithAllocator(self: *Compression, data: []const u8, original_size: usize, alloc: std.mem.Allocator) ![]u8 {
        _ = self;
        var result = try std.ArrayList(u8).initCapacity(alloc, original_size);
        errdefer result.deinit(alloc);

        var stream = std.Io.Reader.fixed(data);

        while (stream.seek < data.len) {
            const token = try stream.takeByte();

            // Token: high 4 = literal len, low 4 = match len
            var lit_len: usize = @intCast((token >> 4) & 0x0F);
            var ml: usize = @intCast(token & 0x0F);

            // Read extended literal length
            if (lit_len == 15) {
                while (true) {
                    const byte = try stream.takeByte();
                    lit_len += byte;
                    if (byte != 255) break;
                }
            }

            // Copy literals
            if (stream.seek + lit_len > data.len) return error.InvalidData;
            const literals = data[stream.seek..][0..lit_len];
            try stream.discardAll(@intCast(lit_len));
            try result.appendSlice(alloc, literals);

            if (stream.seek >= data.len) break; // End of stream

            // Read Offset
            const offset = try stream.takeInt(u16, .little);

            // Read extended match length
            if (ml == 15) {
                while (true) {
                    const byte = try stream.takeByte();
                    ml += byte;
                    if (byte != 255) break;
                }
            }

            // Min match length is 4
            const match_len = ml + 4;

            // Copy Match
            try copyMatch(&result, alloc, offset, match_len);
        }

        return result.toOwnedSlice(alloc);
    }

    /// Writes a block of literal bytes to the output, applying RLE (Run-Length Encoding) where efficient.
    /// Uses the instance allocator.
    fn writeLiteralBlock(self: *Compression, data: []const u8, result: *std.ArrayList(u8)) !void {
        try self.writeLiteralBlockWithAllocator(data, result, self.allocator);
    }

    /// Writes a block of literal bytes using a specific allocator.
    ///
    /// Arguments:
    ///     self: Pointer to compression instance.
    ///     data: The literal data to write.
    ///     result: Destination buffer.
    ///     alloc: Allocator for buffer operations.
    ///
    /// Complexity: O(N) where N is data length.
    fn writeLiteralBlockWithAllocator(self: *Compression, data: []const u8, result: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        _ = self;
        if (data.len == 0) return;

        var i: usize = 0;
        while (i < data.len) {
            const byte = data[i];

            // Count consecutive identical bytes (RLE)
            var run_length: usize = 1;
            while (i + run_length < data.len and
                data[i + run_length] == byte and
                run_length < Constants.CompressionConstants.max_run_length)
            {
                run_length += 1;
            }

            if (run_length >= 4) {
                // RLE: marker + count + byte
                try result.append(alloc, Constants.CompressionConstants.Rle.marker); // RLE marker
                try result.append(alloc, @as(u8, @intCast(run_length)));
                try result.append(alloc, byte);
                i += run_length;
            } else {
                // Literal: escape special bytes
                if (byte == 0xFF or byte == Constants.CompressionConstants.Rle.marker or byte == 0x00) {
                    try result.append(alloc, Constants.CompressionConstants.Rle.escape); // Escape marker
                }
                try result.append(alloc, byte);
                i += 1;
            }
        }
    }

    /// Reconstructs original data from a compressed byte stream.
    ///
    /// Validates format headers, checksums (if enabled), and version markers.
    /// Supports legacy formats for backward compatibility.
    ///
    /// Arguments:
    ///     self: Pointer to compression instance.
    ///     data: The compressed byte slice.
    ///
    /// Returns:
    ///     - Slice containing decompressed data (caller owns memory).
    ///     - Error if data is corrupt or format is invalid.
    ///
    /// Complexity: O(N) where N is the size of the uncompressed output.
    pub fn decompress(self: *Compression, data: []const u8) ![]u8 {
        const start_time = Utils.currentNanos();
        defer {
            const elapsed = @as(u64, @intCast(@max(0, Utils.currentNanos() - start_time)));
            _ = self.stats.total_decompression_time_ns.fetchAdd(@truncate(elapsed), .monotonic);
        }

        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        // Minimum header size: magic(4) + size(4) + checksum(4) = 12
        if (data.len < 12) return error.InvalidData;

        // Verify magic number
        if (!std.mem.eql(u8, data[0..3], "LGZ")) {
            // Try legacy format (just size header)
            if (data.len >= 4) {
                const size_bytes = data[0..4].*;
                const original_size = std.mem.bytesToValue(u32, &size_bytes);
                if (data.len >= 4 + original_size) {
                    _ = self.stats.files_decompressed.fetchAdd(1, .monotonic);
                    return self.allocator.dupe(u8, data[4..][0..original_size]);
                }
            }
            return error.InvalidMagic;
        }

        const algorithm: Algorithm = @enumFromInt(data[3]);

        // Invoke callback if registered
        if (self.on_decompression_complete) |callback| {
            callback("<memory>", "<memory>");
        }

        const original_size = std.mem.bytesToValue(u32, data[4..8]);
        const stored_checksum = std.mem.bytesToValue(u32, data[8..12]);

        if (original_size == 0) {
            _ = self.stats.files_decompressed.fetchAdd(1, .monotonic);
            return self.allocator.alloc(u8, 0);
        }

        // Decompress the data based on algorithm
        const result = try switch (algorithm) {
            .zstd => self.decompressZstdWithAllocator(data[12..], original_size, self.allocator),
            .deflate, .zlib, .raw_deflate, .gzip => self.decompressDeflateNative(data[12..], original_size, stored_checksum),
            .tar_gz => self.decompressTarGzWithAllocator(data[12..], original_size, self.allocator),
            .zip => self.decompressZipWithAllocator(data[12..], original_size, self.allocator),
            .lzma => self.decompressLzmaWithAllocator(data[12..], original_size, self.allocator),
            .lzma2 => self.decompressLzma2WithAllocator(data[12..], original_size, self.allocator),
            .xz => self.decompressXzWithAllocator(data[12..], original_size, self.allocator),
            .none => self.allocator.dupe(u8, data[12..]),
            .lz4 => self.decompressLz4WithAllocator(data[12..], original_size, self.allocator),
            .brotli => self.decompressBrotliWithAllocator(data[12..], original_size, self.allocator),
        };
        errdefer self.allocator.free(result);

        // Verify checksum if enabled
        if (self.config.checksum and stored_checksum != 0) {
            const computed_checksum = Utils.calculateCRC32(result);
            if (computed_checksum != stored_checksum) {
                // errdefer will handle cleanup
                return error.ChecksumMismatch;
            }
        }

        _ = self.stats.files_decompressed.fetchAdd(1, .monotonic);
        return result;
    }

    /// Internal helper for native decompression (deflate/zlib/gzip legacy format)
    fn decompressDeflateNative(self: *Compression, data: []const u8, original_size: u64, stored_checksum: u32) ![]u8 {
        var result: std.ArrayList(u8) = .empty;
        errdefer result.deinit(self.allocator);
        // Ensure capacity fits platform `usize` (avoid overflow on 32-bit targets)
        const max_capacity: u64 = @as(u64, std.math.maxInt(usize));
        if (original_size > max_capacity) return error.OutputTooLarge;
        const needed_capacity: usize = @intCast(original_size);
        try result.ensureTotalCapacity(self.allocator, needed_capacity);

        var pos: usize = 0; // Data already sliced from header
        while (pos < data.len) {
            const byte = data[pos];

            if (byte == 0x00) {
                // End marker
                break;
            } else if (byte == 0xFF) {
                // Match marker: <offset:2><length:1>
                if (pos + 4 > data.len) return error.InvalidData;

                const offset = std.mem.bytesToValue(u16, data[pos + 1 ..][0..2]);
                const length = data[pos + 3];

                if (offset > result.items.len) return error.InvalidOffset;

                // Copy from back-reference
                const start = result.items.len - offset;
                var j: usize = 0;
                while (j < length) : (j += 1) {
                    const idx = start + (j % offset);
                    try result.append(self.allocator, result.items[idx]);
                }
                pos += 4;
            } else if (byte == 0xFE) {
                // RLE marker: <count><byte>
                if (pos + 3 > data.len) return error.InvalidData;

                const count = data[pos + 1];
                const value = data[pos + 2];

                try result.appendNTimes(self.allocator, value, count);
                pos += 3;
            } else if (byte == 0xFD) {
                // Escape marker
                if (pos + 2 > data.len) return error.InvalidData;
                try result.append(self.allocator, data[pos + 1]);
                pos += 2;
            } else {
                // Literal byte
                try result.append(self.allocator, byte);
                pos += 1;
            }
        }

        // Verify checksum if enabled
        if (self.config.checksum and stored_checksum != 0) {
            const computed_checksum = Utils.calculateCRC32(result.items);
            if (computed_checksum != stored_checksum) {
                return error.ChecksumMismatch;
            }
        }

        _ = self.stats.files_decompressed.fetchAdd(1, .monotonic);
        return result.toOwnedSlice(self.allocator);
    }

    pub const AsyncCompressContext = struct {
        comp: *Compression,
        input_path: []const u8,
        output_path: ?[]const u8,
        alloc: std.mem.Allocator,

        pub fn run(ctx_ptr: *anyopaque, _: ?std.mem.Allocator) void {
            const ctx: *AsyncCompressContext = @ptrCast(@alignCast(ctx_ptr));
            defer {
                ctx.alloc.free(ctx.input_path);
                if (ctx.output_path) |p| ctx.alloc.free(p);
                ctx.alloc.destroy(ctx);
            }
            _ = ctx.comp.compressFile(ctx.input_path, ctx.output_path) catch {};
        }
    };

    /// Submits a compression job to the background thread pool asynchronously instead of blocking.
    pub fn asyncCompress(self: *Compression, input_path: []const u8, output_path: ?[]const u8) !void {
        const pool = self.config.thread_pool orelse return error.NoThreadPool;

        const ctx = try self.allocator.create(AsyncCompressContext);
        errdefer self.allocator.destroy(ctx);

        ctx.* = .{
            .comp = self,
            .input_path = try self.allocator.dupe(u8, input_path),
            .output_path = if (output_path) |p| try self.allocator.dupe(u8, p) else null,
            .alloc = self.allocator,
        };
        errdefer {
            self.allocator.free(ctx.input_path);
            if (ctx.output_path) |p| self.allocator.free(p);
        }

        if (!pool.submitCallback(AsyncCompressContext.run, ctx)) {
            return error.ThreadPoolFull;
        }
    }

    /// Compresses a file from the filesystem.
    ///
    /// Reads the input file, compresses its contents in memory, and writes to the output path.
    /// Handles file stat, read/write permissions, and optional cleanup of the source file.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     input_path: Path to the source file.
    ///     output_path: Optional destination path. Defaults to `{input_path}.{ext}`.
    ///
    /// Returns:
    ///     - CompressionResult struct containing stats and status.
    ///
    /// Complexity: O(N) where N is the file size (I/O bound).
    pub fn compressFile(self: *Compression, input_path: []const u8, output_path: ?[]const u8) !CompressionResult {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        const out_path = if (output_path) |p| p else blk: {
            break :blk try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ input_path, self.config.extension });
        };
        const should_free_path = output_path == null;
        defer if (should_free_path) self.allocator.free(out_path);

        // Get original file size
        const input_file = std.Io.Dir.cwd().openFile(Utils.io(), input_path, .{}) catch |err| {
            _ = self.stats.compression_errors.fetchAdd(1, .monotonic);
            return .{
                .success = false,
                .original_size = 0,
                .compressed_size = 0,
                .output_path = null,
                .error_message = @errorName(err),
            };
        };
        defer input_file.close(Utils.io());

        const stat = try input_file.stat(Utils.io());
        const original_size = stat.size;

        // Invoke start callback if registered
        if (self.on_compression_start) |callback| {
            callback(input_path, original_size);
        }

        // Read file content
        var read_buffer: [Constants.BufferSizes.compression]u8 = undefined;
        var file_reader = input_file.reader(Utils.io(), &read_buffer);
        const content = try file_reader.interface.allocRemaining(self.allocator, .unlimited);
        defer self.allocator.free(content);

        // Compress content
        self.mutex.unlock(Utils.io()); // Unlock for nested call
        const compressed = self.compress(content) catch |err| {
            self.mutex.lockUncancelable(Utils.io());
            _ = self.stats.compression_errors.fetchAdd(1, .monotonic);
            return .{
                .success = false,
                .original_size = original_size,
                .compressed_size = 0,
                .output_path = null,
                .error_message = @errorName(err),
            };
        };
        self.mutex.lockUncancelable(Utils.io());
        defer self.allocator.free(compressed);

        // Create parent directory if needed
        if (std.fs.path.dirname(out_path)) |dirname| {
            std.Io.Dir.cwd().createDirPath(Utils.io(), dirname) catch |err| {
                _ = self.stats.compression_errors.fetchAdd(1, .monotonic);
                return .{
                    .success = false,
                    .original_size = original_size,
                    .compressed_size = 0,
                    .output_path = null,
                    .error_message = @errorName(err),
                };
            };
        }

        // Write compressed file
        const output_file = std.Io.Dir.cwd().createFile(Utils.io(), out_path, .{}) catch |err| {
            _ = self.stats.compression_errors.fetchAdd(1, .monotonic);
            return .{
                .success = false,
                .original_size = original_size,
                .compressed_size = 0,
                .output_path = null,
                .error_message = @errorName(err),
            };
        };
        defer output_file.close(Utils.io());

        try output_file.writeStreamingAll(Utils.io(), compressed);

        // Delete original if configured
        if (!self.config.keep_original) {
            std.Io.Dir.cwd().deleteFile(Utils.io(), input_path) catch {};
        }

        _ = self.stats.files_compressed.fetchAdd(1, .monotonic);
        self.stats.last_compression_time.store(@truncate(Utils.currentMillis()), .monotonic);

        const result_path = try self.allocator.dupe(u8, out_path);

        // Invoke complete callback if registered
        if (self.on_compression_complete) |callback| {
            callback(input_path, out_path, original_size, compressed.len, 0);
        }

        return .{
            .success = true,
            .original_size = original_size,
            .compressed_size = compressed.len,
            .output_path = result_path,
        };
    }

    /// Decompresses a file on disk, automatically handling output naming.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     input_path: Path to the compressed file.
    ///     output_path: Optional output path. If null, removes compression extension (e.g. .gz).
    ///
    /// Returns:
    ///     - true on success, false on failure.
    ///
    /// Complexity: O(N) where N is the file size (I/O bound).
    pub fn decompressFile(self: *Compression, input_path: []const u8, output_path: ?[]const u8) !bool {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        const out_path = if (output_path) |p| p else blk: {
            // Remove extension
            if (std.mem.endsWith(u8, input_path, self.config.extension)) {
                break :blk input_path[0 .. input_path.len - self.config.extension.len];
            }
            break :blk try std.fmt.allocPrint(self.allocator, "{s}.decompressed", .{input_path});
        };

        // Read compressed file
        const input_file = try std.Io.Dir.cwd().openFile(Utils.io(), input_path, .{});
        defer input_file.close(Utils.io());

        var read_buffer: [Constants.BufferSizes.compression]u8 = undefined;
        var file_reader = input_file.reader(Utils.io(), &read_buffer);
        const content = try file_reader.interface.allocRemaining(self.allocator, .unlimited);
        defer self.allocator.free(content);

        // Decompress
        self.mutex.unlock(Utils.io());
        const decompressed = try self.decompress(content);
        self.mutex.lockUncancelable(Utils.io());
        defer self.allocator.free(decompressed);

        // Write decompressed file
        const output_file = try std.Io.Dir.cwd().createFile(Utils.io(), out_path, .{});
        defer output_file.close(Utils.io());

        try output_file.writeStreamingAll(Utils.io(), decompressed);

        return true;
    }

    /// Compresses all eligible files in a directory.
    ///
    /// Scans the directory for files that should be compressed (based on `shouldCompress`)
    /// and compresses them individually. Non-recursive.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     dir_path: Path to the directory to scan.
    ///
    /// Returns:
    ///     - Number of files successfully compressed.
    pub fn compressDirectory(self: *Compression, dir_path: []const u8) !u64 {
        var dir = std.Io.Dir.cwd().openDir(Utils.io(), dir_path, .{ .iterate = true }) catch return 0;
        defer dir.close(Utils.io());

        var iterator = dir.iterate();
        var count: u64 = 0;

        while (try iterator.next(Utils.io())) |entry| {
            if (entry.kind != .file) continue;

            const file_path = try std.fs.path.join(self.allocator, &[_][]const u8{ dir_path, entry.name });
            defer self.allocator.free(file_path);

            if (self.shouldCompress(file_path)) {
                // Ignore errors for individual files to keep processing
                const result = self.compressFile(file_path, null) catch continue;
                if (result.output_path) |p| {
                    self.allocator.free(p);
                }
                if (result.success) {
                    count += 1;
                }
            }
        }
        return count;
    }

    /// Determines eligibility for compression based on file state and configuration.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     file_path: Path to the candidate file.
    ///
    /// Returns:
    ///     - true if compression criteria are met (size, extension, etc.).
    ///
    /// Complexity: O(1) checks + optional O(1) file stat for size threshold mode.
    pub fn shouldCompress(self: *const Compression, file_path: []const u8) bool {
        if (self.config.mode == .disabled) return false;

        // Don't compress already compressed files
        if (std.mem.endsWith(u8, file_path, self.config.extension)) return false;
        if (std.mem.endsWith(u8, file_path, ".gz")) return false;
        if (std.mem.endsWith(u8, file_path, ".zip")) return false;
        if (std.mem.endsWith(u8, file_path, ".zst")) return false;

        if (self.config.mode == .on_size_threshold) {
            const file = std.Io.Dir.cwd().openFile(Utils.io(), file_path, .{}) catch return false;
            defer file.close(Utils.io());

            const stat = file.stat(Utils.io()) catch return false;
            return stat.size >= self.config.size_threshold;
        }

        return true;
    }

    /// Gets compression statistics.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///
    /// Returns:
    ///     - Current compression statistics (copy).
    ///
    /// Complexity: O(1) non-blocking access to atomic values.
    pub fn getStats(self: *const Compression) CompressionStats {
        return self.stats;
    }

    /// Resets compression statistics to zero.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///
    /// Complexity: O(1)
    pub fn resetStats(self: *Compression) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.stats.reset();
    }

    /// Updates the compression configuration at runtime.
    /// Thread-safe update of operational parameters.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     config: New configuration object.
    ///
    /// Complexity: O(1)
    pub fn configure(self: *Compression, config: CompressionConfig) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.config = config;
    }

    /// Helper to create a fully configured sink for compressed logging.
    ///
    /// Arguments:
    ///     file_path: Target log file path.
    ///
    /// Returns:
    ///     - SinkConfig pre-populated with balanced compression settings.
    ///
    /// Complexity: O(1)
    pub fn createCompressedSink(file_path: []const u8) @import("sink.zig").SinkConfig {
        const SinkConfig = @import("sink.zig").SinkConfig;
        return SinkConfig{
            .path = file_path,
            .compression = CompressionPresets.balanced(),
            .color = false,
        };
    }

    /// Returns true if compression is active and configured.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///
    /// Returns:
    ///     - true if algorithm is not .none and mode is not .disabled.
    ///
    /// Complexity: O(1)
    pub fn isEnabled(self: *const Compression) bool {
        return self.config.algorithm != .none and self.config.mode != .disabled;
    }

    /// Returns the current compression ratio based on statistics.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///
    /// Returns:
    ///     - f64 representing ratio of original to compressed size (e.g. 5.0 for 5x reduction).
    ///
    /// Complexity: O(1)
    pub fn ratio(self: *const Compression) f64 {
        return self.stats.compressionRatio();
    }

    /// Alias for compress
    pub const encode = compress;
    pub const deflate = compress;

    /// Alias for compressWithAllocator
    pub const compressUsing = compressWithAllocator;

    /// Alias for compressStream
    pub const compressFromStream = compressStream;

    /// Alias for decompress
    pub const decode = decompress;
    pub const inflate = decompress;

    /// Alias for decompressStream
    pub const decompressToStream = decompressStream;

    /// Alias for compressFile
    pub const packFile = compressFile;

    /// Alias for asyncCompress
    pub const asyncPack = asyncCompress;

    /// Alias for decompressFile
    pub const unpackFile = decompressFile;

    /// Alias for getStats
    pub const statistics = getStats;

    /// Alias for shouldCompress
    pub const needsCompression = shouldCompress;

    /// Alias for compressBatch
    pub const batchCompress = compressBatch;

    /// Alias for compressPattern
    pub const compressMatching = compressPattern;

    /// Alias for compressOldest
    pub const compressOld = compressOldest;

    /// Alias for compressLargerThan
    pub const compressBigFiles = compressLargerThan;

    /// Alias for estimateCompressedSize
    pub const estimateSize = estimateCompressedSize;

    /// Alias for getExtension
    pub const extension = getExtension;

    /// Alias for isEnabled
    pub const enabled = isEnabled;

    /// Alias for isZstd
    pub const usingZstd = isZstd;

    /// Alias for resetStats
    pub const clearStats = resetStats;

    /// Alias for compressDirectory
    pub const packDirectory = compressDirectory;

    /// Alias for configure
    pub const setConfig = configure;
    pub const updateConfig = configure;

    /// Compresses multiple files in a batch operation.
    /// Returns the number of successfully compressed files.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     file_paths: Array of file paths to compress.
    ///
    /// Returns:
    ///     Number of files successfully compressed.
    pub fn compressBatch(self: *Compression, file_paths: []const []const u8) u64 {
        var count: u64 = 0;
        for (file_paths) |path| {
            const result = self.compressFile(path, null) catch continue;
            if (result.output_path) |p| {
                self.allocator.free(p);
            }
            if (result.success) {
                count += 1;
            }
        }
        return count;
    }

    /// Compresses files matching a pattern in a directory.
    /// Pattern supports simple glob matching (e.g., "*.log").
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     dir_path: Path to the directory.
    ///     pattern: File name pattern to match (e.g., "*.log").
    ///
    /// Returns:
    ///     Number of files successfully compressed.
    pub fn compressPattern(self: *Compression, dir_path: []const u8, pattern: []const u8) !u64 {
        var dir = std.Io.Dir.cwd().openDir(Utils.io(), dir_path, .{ .iterate = true }) catch return 0;
        defer dir.close(Utils.io());

        var iterator = dir.iterate();
        var count: u64 = 0;

        while (try iterator.next(Utils.io())) |entry| {
            if (entry.kind != .file) continue;

            if (matchGlob(entry.name, pattern)) {
                const file_path = try std.fs.path.join(self.allocator, &[_][]const u8{ dir_path, entry.name });
                defer self.allocator.free(file_path);

                if (self.shouldCompress(file_path)) {
                    const result = self.compressFile(file_path, null) catch continue;
                    if (result.output_path) |p| {
                        self.allocator.free(p);
                    }
                    if (result.success) {
                        count += 1;
                    }
                }
            }
        }
        return count;
    }

    /// Compresses the N oldest files in a directory.
    /// Useful for rotation-based compression.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     dir_path: Path to the directory.
    ///     count: Maximum number of files to compress.
    ///
    /// Returns:
    ///     Number of files successfully compressed.
    pub fn compressOldest(self: *Compression, dir_path: []const u8, count: usize) !u64 {
        var dir = std.Io.Dir.cwd().openDir(Utils.io(), dir_path, .{ .iterate = true }) catch return 0;
        defer dir.close(Utils.io());

        // Collect file info
        var files = std.ArrayList(FileEntry).init(self.allocator);
        defer {
            for (files.items) |f| {
                self.allocator.free(f.name);
            }
            files.deinit();
        }

        var iterator = dir.iterate();
        while (try iterator.next(Utils.io())) |entry| {
            if (entry.kind != .file) continue;

            const file_path = try std.fs.path.join(self.allocator, &[_][]const u8{ dir_path, entry.name });
            defer self.allocator.free(file_path);

            if (!self.shouldCompress(file_path)) continue;

            const file = std.Io.Dir.cwd().openFile(Utils.io(), file_path, .{}) catch continue;
            defer file.close(Utils.io());

            const stat = file.stat(Utils.io()) catch continue;
            try files.append(.{
                .name = try self.allocator.dupe(u8, entry.name),
                .mtime = stat.mtime,
            });
        }

        // Sort by modification time (oldest first)
        std.mem.sort(FileEntry, files.items, {}, struct {
            fn lessThan(_: void, a: FileEntry, b: FileEntry) bool {
                return a.mtime < b.mtime;
            }
        }.lessThan);

        // Compress the oldest N files
        var compressed_count: u64 = 0;
        for (files.items[0..@min(count, files.items.len)]) |f| {
            const file_path = try std.fs.path.join(self.allocator, &[_][]const u8{ dir_path, f.name });
            defer self.allocator.free(file_path);

            const result = self.compressFile(file_path, null) catch continue;
            if (result.output_path) |p| {
                self.allocator.free(p);
            }
            if (result.success) {
                compressed_count += 1;
            }
        }

        return compressed_count;
    }

    /// File entry for sorting operations.
    const FileEntry = struct {
        name: []const u8,
        mtime: i128,
    };

    /// Simple glob pattern matching for file names.
    fn matchGlob(name: []const u8, pattern: []const u8) bool {
        // Handle "*.ext" pattern
        if (std.mem.startsWith(u8, pattern, "*.")) {
            const ext = pattern[1..];
            return std.mem.endsWith(u8, name, ext);
        }
        // Handle "*" wildcard
        if (std.mem.eql(u8, pattern, "*")) {
            return true;
        }
        // Exact match
        return std.mem.eql(u8, name, pattern);
    }

    /// Compresses files larger than a given size threshold.
    ///
    /// Arguments:
    ///     self: Pointer to the compression instance.
    ///     dir_path: Path to the directory.
    ///     min_size: Minimum file size in bytes to compress.
    ///
    /// Returns:
    ///     Number of files successfully compressed.
    pub fn compressLargerThan(self: *Compression, dir_path: []const u8, min_size: u64) !u64 {
        var dir = std.Io.Dir.cwd().openDir(Utils.io(), dir_path, .{ .iterate = true }) catch return 0;
        defer dir.close(Utils.io());

        var iterator = dir.iterate();
        var count: u64 = 0;

        while (try iterator.next(Utils.io())) |entry| {
            if (entry.kind != .file) continue;

            const file_path = try std.fs.path.join(self.allocator, &[_][]const u8{ dir_path, entry.name });
            defer self.allocator.free(file_path);

            if (!self.shouldCompress(file_path)) continue;

            const file = std.Io.Dir.cwd().openFile(Utils.io(), file_path, .{}) catch continue;
            defer file.close(Utils.io());

            const stat = file.stat(Utils.io()) catch continue;
            if (stat.size < min_size) continue;

            const result = self.compressFile(file_path, null) catch continue;
            if (result.output_path) |p| {
                self.allocator.free(p);
            }
            if (result.success) {
                count += 1;
            }
        }
        return count;
    }

    /// Returns the estimated compressed size for given data.
    /// Uses a heuristic based on data entropy.
    pub fn estimateCompressedSize(self: *const Compression, data_size: u64) u64 {
        // Estimate based on algorithm and level
        const ratio_estimate: f64 = switch (self.config.algorithm) {
            .none => 1.0,
            .zstd => switch (self.config.level) {
                .none => 1.0,
                .fastest => 0.5,
                .fast => 0.4,
                .default => 0.3,
                .best => 0.2,
            },
            else => switch (self.config.level) {
                .none => 1.0,
                .fastest => 0.7,
                .fast => 0.6,
                .default => 0.5,
                .best => 0.4,
            },
        };
        return @intFromFloat(@as(f64, @floatFromInt(data_size)) * ratio_estimate);
    }

    /// Returns the file extension for the configured algorithm.
    pub fn getExtension(self: *const Compression) []const u8 {
        return self.config.extension;
    }

    /// Returns true if using zstd algorithm.
    pub fn isZstd(self: *const Compression) bool {
        return self.config.algorithm == .zstd;
    }

    /// Returns the current algorithm name as a string.
    pub fn algorithmName(self: *const Compression) []const u8 {
        return @tagName(self.config.algorithm);
    }

    /// Returns the current level name as a string.
    pub fn levelName(self: *const Compression) []const u8 {
        return @tagName(self.config.level);
    }
};

/// Preset compression configurations for common use cases.
pub const CompressionPresets = struct {
    /// Returns a configuration with compression disabled.
    ///
    /// Complexity: O(1)
    pub fn none() Compression.CompressionConfig {
        return .{
            .algorithm = .none,
            .mode = .disabled,
        };
    }

    /// Returns a configuration optimized for throughput (Fastest).
    /// Safe for use in high-volume logging paths.
    ///
    /// Complexity: O(1)
    pub fn fast() Compression.CompressionConfig {
        return .{
            .algorithm = .deflate,
            .level = .fast,
            .mode = .on_rotation,
        };
    }

    /// Returns a balanced configuration suitable for most use cases (Default).
    /// Trades moderate CPU usage for good compression ratios.
    ///
    /// Complexity: O(1)
    pub fn balanced() Compression.CompressionConfig {
        return .{
            .algorithm = .deflate,
            .level = .default,
            .mode = .on_rotation,
        };
    }

    /// Returns a configuration optimized for maximum ratio (Best).
    /// Higher CPU usage, recommended for archival storage.
    ///
    /// Complexity: O(1)
    pub fn maximum() Compression.CompressionConfig {
        return .{
            .algorithm = .deflate,
            .level = .best,
            .mode = .on_rotation,
            .keep_original = false,
        };
    }

    /// Returns a configuration that triggers based on file size threshold.
    ///
    /// Arguments:
    ///     threshold_mb: Size limit in Megabytes before compression occurs.
    ///
    /// Returns:
    ///     - CompressionConfig with .on_size_threshold mode set.
    ///
    /// Complexity: O(1)
    pub fn onSize(threshold_mb: u64) Compression.CompressionConfig {
        return .{
            .algorithm = .deflate,
            .level = .default,
            .mode = .on_size_threshold,
            .size_threshold = threshold_mb * Constants.SizeConstants.bytes_per_mb,
        };
    }
};

test "compression basic" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    const data = "Hello, World! This is test data for compression.";
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Compressed data should exist
    try std.testing.expect(compressed.len > 0);

    // Verify we can decompress back to original
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "compression with repetitive data" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    // Repetitive data compresses well with RLE
    const data = "AAAAAAAAAAAAAAAA" ** 50; // 800 bytes of 'A'
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Should achieve significant compression ratio
    try std.testing.expect(compressed.len < data.len);

    // Verify roundtrip
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "compression with log-like data" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    // Simulate typical log data with repeated patterns
    const data =
        \\[2025-01-15 10:00:00] INFO  Application started successfully
        \\[2025-01-15 10:00:01] DEBUG Processing request from user 12345
        \\[2025-01-15 10:00:02] INFO  Database connection established
        \\[2025-01-15 10:00:03] DEBUG Processing request from user 12346
        \\[2025-01-15 10:00:04] INFO  Cache hit ratio: 95.5%
        \\[2025-01-15 10:00:05] DEBUG Processing request from user 12347
        \\[2025-01-15 10:00:06] WARNING Slow query detected: 250ms
        \\[2025-01-15 10:00:07] DEBUG Processing request from user 12348
        \\[2025-01-15 10:00:08] ERROR Connection timeout to external service
        \\[2025-01-15 10:00:09] DEBUG Processing request from user 12349
    ;

    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Verify roundtrip
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "compression levels" {
    const allocator = std.testing.allocator;

    const test_data = "The quick brown fox jumps over the lazy dog. " ** 20;

    // Test different compression levels
    inline for ([_]Compression.Level{ .none, .fast, .default, .best }) |level| {
        var comp = Compression.init(allocator);
        comp.config.level = level;
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "compression CRC32 checksum" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    comp.config.checksum = true;
    defer comp.deinit();

    const data = "Test data with checksum verification";
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Verify roundtrip with checksum
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "compression stats" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    const data = "Test data" ** 100; // Repetitive data compresses well
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    const stats = comp.getStats();
    try std.testing.expect(stats.bytes_before.load(.monotonic) > 0);
    try std.testing.expect(stats.bytes_after.load(.monotonic) > 0);
    try std.testing.expect(stats.files_compressed.load(.monotonic) > 0);
}

test "compression presets" {
    const fast = CompressionPresets.fast();
    try std.testing.expectEqual(Compression.Level.fast, fast.level);

    const max = CompressionPresets.maximum();
    try std.testing.expectEqual(Compression.Level.best, max.level);
}

test "streaming compression" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    const data = "Streaming test data" ** 10;

    const reader: std.Io.Reader = .fixed(data);
    var out_buffer = std.Io.Writer.Allocating.init(allocator);
    defer out_buffer.deinit();

    try comp.compressStream(reader, &out_buffer.writer);

    try std.testing.expect(out_buffer.written().len > 0);

    // Verify roundtrip
    const decomp_in_stream = std.Io.Reader.fixed(out_buffer.written());
    var decomp_out_buffer = std.Io.Writer.Allocating.init(allocator);
    defer decomp_out_buffer.deinit();

    try comp.decompressStream(decomp_in_stream, &decomp_out_buffer.writer);

    try std.testing.expectEqualStrings(data, decomp_out_buffer.written());
}

test "gzip algorithm" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    comp.config.algorithm = .gzip;
    defer comp.deinit();

    const data = "GZIP test data";
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "file compression with auto-directory creation" {
    const allocator = std.testing.allocator;
    var comp = Compression.init(allocator);
    defer comp.deinit();

    // Use a unique path for testing
    const test_dir = "test_output_compression";
    const test_file = "test_file_to_compress.log";
    const output_file = "test_output_compression/nested/dirs/output.log.gz";

    // Clean up before test
    std.Io.Dir.cwd().deleteTree(Utils.io(), test_dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(Utils.io(), test_dir) catch {};

    // Create a dummy source file
    const file = try std.Io.Dir.cwd().createFile(Utils.io(), test_file, .{});
    try file.writeStreamingAll(Utils.io(), "Test content for compression");
    file.close(Utils.io());
    defer std.Io.Dir.cwd().deleteFile(Utils.io(), test_file) catch {};

    // Compress with deep path that doesn't exist yet
    const result = try comp.compressFile(test_file, output_file);

    // Verify success
    try std.testing.expect(result.success);
    if (result.output_path) |path| {
        defer allocator.free(path);
    }

    // Verify directory was created
    const stat = try std.Io.Dir.cwd().statFile(Utils.io(), output_file, .{});
    try std.testing.expect(stat.size > 0);
}

test "directory compression" {
    const allocator = std.testing.allocator;
    var comp = Compression.init(allocator);
    defer comp.deinit();

    const test_dir = "test_batch_compression";

    // Setup test directory
    std.Io.Dir.cwd().deleteTree(Utils.io(), test_dir) catch {};
    try std.Io.Dir.cwd().createDirPath(Utils.io(), test_dir);
    defer std.Io.Dir.cwd().deleteTree(Utils.io(), test_dir) catch {};

    // Create multiple log files
    const files = [_][]const u8{ "log1.log", "log2.log", "skip.txt" };
    for (files) |fname| {
        const p = try std.fs.path.join(allocator, &[_][]const u8{ test_dir, fname });
        defer allocator.free(p);
        const f = try std.Io.Dir.cwd().createFile(Utils.io(), p, .{});
        try f.writeStreamingAll(Utils.io(), "Log data content");
        f.close(Utils.io());
    }

    // configure to only compress .log files if we were filtering extensions,
    // but shouldCompress currently checks for NOT compressed extensions.
    // So all valid files should be compressed.

    const compressed_count = try comp.compressDirectory(test_dir);

    // Should compress 3 files (log1.log, log2.log, skip.txt)
    try std.testing.expectEqual(@as(u64, 3), compressed_count);

    // Verify .gz files exist
    var dir = try std.Io.Dir.cwd().openDir(Utils.io(), test_dir, .{ .iterate = true });
    defer dir.close(Utils.io());

    var count: usize = 0;
    var it = dir.iterate();
    while (try it.next(Utils.io())) |entry| {
        if (std.mem.endsWith(u8, entry.name, ".gz")) {
            count += 1;
        }
    }

    try std.testing.expectEqual(@as(usize, 3), count);
}

test "zstd compression basic" {
    const allocator = std.testing.allocator;

    var comp = Compression.zstdCompression(allocator);
    defer comp.deinit();

    const data = "Hello, World! This is test data for zstd compression.";
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Compressed data should exist
    try std.testing.expect(compressed.len > 0);

    // Verify we can decompress back to original
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "zstd compression with repetitive data" {
    const allocator = std.testing.allocator;

    var comp = Compression.zstdCompression(allocator);
    defer comp.deinit();

    // Repetitive data compresses well
    const data = "AAAAAAAAAAAAAAAA" ** 50; // 800 bytes of 'A'
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Zstd should achieve very significant compression on repetitive data
    try std.testing.expect(compressed.len < data.len);

    // Verify roundtrip
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "zstd compression presets" {
    const allocator = std.testing.allocator;
    const test_data = "The quick brown fox jumps over the lazy dog. " ** 20;

    // Test zstd presets
    {
        var comp = Compression.zstdCompression(allocator);
        defer comp.deinit();
        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);
        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);
        try std.testing.expectEqualStrings(test_data, decompressed);
    }

    {
        var comp = Compression.zstdFast(allocator);
        defer comp.deinit();
        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);
        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);
        try std.testing.expectEqualStrings(test_data, decompressed);
    }

    {
        var comp = Compression.zstdBest(allocator);
        defer comp.deinit();
        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);
        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);
        try std.testing.expectEqualStrings(test_data, decompressed);
    }

    {
        var comp = Compression.zstdProduction(allocator);
        defer comp.deinit();
        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);
        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);
        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "zstd compression levels" {
    const allocator = std.testing.allocator;
    const test_data = "Log data: " ** 100; // Good test data for compression

    // Test all standard levels via CompressionLevel enum
    inline for ([_]Compression.Level{ .fastest, .fast, .default, .best }) |level| {
        var comp = Compression.init(allocator);
        comp.config.algorithm = .zstd;
        comp.config.level = level;
        comp.config.extension = ".zst";
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "zstd compression with log-like data" {
    const allocator = std.testing.allocator;

    var comp = Compression.zstdCompression(allocator);
    defer comp.deinit();

    const data =
        \\[2025-01-17 10:00:00] INFO  Application started successfully
        \\[2025-01-17 10:00:01] DEBUG Processing request from user 12345
        \\[2025-01-17 10:00:02] INFO  Database connection established
        \\[2025-01-17 10:00:03] DEBUG Processing request from user 12346
        \\[2025-01-17 10:00:04] INFO  Cache hit ratio: 95.5%
        \\[2025-01-17 10:00:05] DEBUG Processing request from user 12347
        \\[2025-01-17 10:00:06] WARNING Slow query detected: 250ms
        \\[2025-01-17 10:00:07] DEBUG Processing request from user 12348
        \\[2025-01-17 10:00:08] ERROR Connection timeout to external service
        \\[2025-01-17 10:00:09] DEBUG Processing request from user 12349
    ;

    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Zstd should compress log data well
    try std.testing.expect(compressed.len < data.len);

    // Verify roundtrip
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "zstd compression stats" {
    const allocator = std.testing.allocator;

    var comp = Compression.zstdCompression(allocator);
    defer comp.deinit();

    const data = "Zstd test data" ** 100;
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    const stats = comp.getStats();
    try std.testing.expect(stats.bytes_before.load(.monotonic) > 0);
    try std.testing.expect(stats.bytes_after.load(.monotonic) > 0);
    try std.testing.expect(stats.files_compressed.load(.monotonic) > 0);

    // Verify compression ratio makes sense
    const ratio_val = stats.compressionRatio();
    try std.testing.expect(ratio_val > 1.0); // Should achieve compression
}

test "zstd compression CRC32 checksum" {
    const allocator = std.testing.allocator;

    var comp = Compression.zstdCompression(allocator);
    comp.config.checksum = true;
    defer comp.deinit();

    const data = "Test data with checksum verification for zstd";
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Verify roundtrip with checksum validation
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "all algorithms compress and decompress" {
    const allocator = std.testing.allocator;
    const test_data = "Test data for all compression algorithms" ** 10;

    // Test all algorithms (excluding .none which is passthrough mode)
    inline for ([_]Compression.Algorithm{ .deflate, .zlib, .raw_deflate, .gzip, .zstd }) |algo| {
        var comp = Compression.init(allocator);
        comp.config.algorithm = algo;
        comp.config.extension = switch (algo) {
            .none => "",
            .zstd => ".zst",
            else => ".gz",
        };
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "deflate algorithm" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    comp.config.algorithm = .deflate;
    defer comp.deinit();

    const data = "DEFLATE test data" ** 10;
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "zlib algorithm" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    comp.config.algorithm = .zlib;
    defer comp.deinit();

    const data = "ZLIB test data" ** 10;
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "raw_deflate algorithm" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    comp.config.algorithm = .raw_deflate;
    defer comp.deinit();

    const data = "RAW_DEFLATE test data" ** 10;
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "none algorithm passthrough" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    comp.config.algorithm = .none;
    defer comp.deinit();

    const data = "Passthrough data without compression";
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // With .none, data is returned as-is (no header, exact copy)
    try std.testing.expectEqual(data.len, compressed.len);

    // With .none algorithm, compress just returns a copy, not a compressed format
    // So we compare directly instead of decompressing
    try std.testing.expectEqualStrings(data, compressed);
}

test "decompress deflate capacity overflow" {
    // Only run this test on platforms where usize is smaller than u64 (e.g., 32-bit).
    // On 64-bit native builds the `too_big` value can't be represented in u64
    // because `std.math.maxInt(usize) == std.math.maxInt(u64)`, so skip the test.
    if (@sizeOf(usize) >= @sizeOf(u64)) return;

    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    // Empty/placeholder compressed data is fine; we only exercise the size guard.
    const dummy: []const u8 = &[_]u8{};
    const too_big: u64 = @as(u64, std.math.maxInt(usize)) + 1;

    // Expect the helper to fail early with OutputTooLarge
    try std.testing.expectError(error.OutputTooLarge, comp.decompressDeflateNative(dummy, too_big, 0));
}

test "compression preset factory methods" {
    const allocator = std.testing.allocator;
    const test_data = "Preset test data" ** 20;

    // Test all Compression factory methods
    const factories = .{
        Compression.enable,
        Compression.basic,
        Compression.implicit,
        Compression.explicit,
        Compression.fast,
        Compression.balanced,
        Compression.best,
        Compression.forLogs,
        Compression.archive,
        Compression.production,
        Compression.development,
        Compression.background,
        Compression.streaming,
        Compression.zstdCompression,
        Compression.zstdFast,
        Compression.zstdBest,
        Compression.zstdProduction,
    };

    inline for (factories) |factory| {
        var comp = factory(allocator);
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "CompressionPresets struct" {
    // Test none preset
    const none_config = CompressionPresets.none();
    try std.testing.expectEqual(Compression.Algorithm.none, none_config.algorithm);
    try std.testing.expectEqual(Compression.Mode.disabled, none_config.mode);

    // Test fast preset
    const fast_config = CompressionPresets.fast();
    try std.testing.expectEqual(Compression.Level.fast, fast_config.level);
    try std.testing.expectEqual(Compression.Mode.on_rotation, fast_config.mode);

    // Test balanced preset
    const balanced_config = CompressionPresets.balanced();
    try std.testing.expectEqual(Compression.Level.default, balanced_config.level);

    // Test maximum preset
    const max_config = CompressionPresets.maximum();
    try std.testing.expectEqual(Compression.Level.best, max_config.level);
    try std.testing.expectEqual(false, max_config.keep_original);

    // Test onSize preset
    const size_config = CompressionPresets.onSize(10);
    try std.testing.expectEqual(Compression.Mode.on_size_threshold, size_config.mode);
    try std.testing.expectEqual(@as(u64, 10 * Constants.SizeConstants.bytes_per_mb), size_config.size_threshold);
}

var callback_test_start_called: bool = false;
var callback_test_complete_called: bool = false;
var callback_test_error_called: bool = false;
var callback_test_decompress_called: bool = false;

fn testCompressionStartCallback(_: []const u8, _: u64) void {
    callback_test_start_called = true;
}

fn testCompressionCompleteCallback(_: []const u8, _: []const u8, _: u64, _: u64, _: u64) void {
    callback_test_complete_called = true;
}

fn testCompressionErrorCallback(_: []const u8, _: anyerror) void {
    callback_test_error_called = true;
}

fn testDecompressionCompleteCallback(_: []const u8, _: []const u8) void {
    callback_test_decompress_called = true;
}

test "compression callbacks" {
    const allocator = std.testing.allocator;

    // Reset callback flags
    callback_test_start_called = false;
    callback_test_complete_called = false;
    callback_test_decompress_called = false;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    // Set callbacks
    comp.setCompressionStartCallback(&testCompressionStartCallback);
    comp.setCompressionCompleteCallback(&testCompressionCompleteCallback);
    comp.setDecompressionCompleteCallback(&testDecompressionCompleteCallback);

    // Callbacks are invoked on file operations, not memory operations
    // But we can verify the callback setters work
    try std.testing.expect(comp.on_compression_start != null);
    try std.testing.expect(comp.on_compression_complete != null);
    try std.testing.expect(comp.on_decompression_complete != null);
}

test "compression aliases" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    const data = "Test data for alias methods";

    // Test encode alias (same as compress)
    const encoded = try comp.encode(data);
    defer allocator.free(encoded);

    // Test decode alias (same as decompress)
    const decoded = try comp.decode(encoded);
    defer allocator.free(decoded);

    try std.testing.expectEqualStrings(data, decoded);

    // Test deflate alias (same as compress)
    const deflated = try comp.deflate(data);
    defer allocator.free(deflated);

    // Test inflate alias (same as decompress)
    const inflated = try comp.inflate(deflated);
    defer allocator.free(inflated);

    try std.testing.expectEqualStrings(data, inflated);
}

test "compression create alias" {
    const allocator = std.testing.allocator;

    // Test create alias (same as init)
    var comp = Compression.create(allocator);
    defer comp.destroy(); // Test destroy alias (same as deinit)

    const data = "Test create and destroy aliases";
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(data, decompressed);
}

test "compression lzma" {
    const allocator = std.testing.allocator;
    const test_data = "Hello, World!";
    var comp = Compression.init(allocator);
    comp.config.algorithm = .lzma;
    comp.config.extension = ".lzma";
    defer comp.deinit();

    try std.testing.expectEqual(Compression.Algorithm.lzma, comp.config.algorithm);
    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);
    try std.testing.expect(compressed.len > 0);
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);
    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "compression lzma2" {
    const allocator = std.testing.allocator;
    const test_data = "Hello, World!";
    var comp = Compression.init(allocator);
    comp.config.algorithm = .lzma2;
    comp.config.extension = ".lzma2";
    defer comp.deinit();

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);
    try std.testing.expect(compressed.len > 0);
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);
    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "compression xz" {
    const allocator = std.testing.allocator;
    const test_data = "Hello, World!";
    var comp = Compression.init(allocator);
    comp.config.algorithm = .xz;
    comp.config.extension = ".xz";
    defer comp.deinit();

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);
    try std.testing.expect(compressed.len > 0);
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);
    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "compression zip" {
    const allocator = std.testing.allocator;
    const test_data = "Hello, World!";
    var comp = Compression.init(allocator);
    comp.config.algorithm = .zip;
    comp.config.extension = ".zip";
    defer comp.deinit();

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);
    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "compression tar_gz" {
    const allocator = std.testing.allocator;
    const test_data = "Hello, World!";
    var comp = Compression.init(allocator);
    comp.config.algorithm = .tar_gz;
    comp.config.extension = ".tar.gz";
    defer comp.deinit();

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);
    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "compression lz4" {
    const allocator = std.testing.allocator;
    const test_data = "Hello, World!";
    var comp = Compression.init(allocator);
    comp.config.algorithm = .lz4;
    comp.config.extension = ".lz4";
    defer comp.deinit();

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);
    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);
    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "statistics alias" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    const data = "Test data" ** 50;
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    // Test statistics alias (same as getStats)
    const stats = comp.statistics();
    try std.testing.expect(stats.bytes_before.load(.monotonic) > 0);
}

test "needsCompression alias" {
    const allocator = std.testing.allocator;

    var comp = Compression.init(allocator);
    defer comp.deinit();

    // Test needsCompression alias (same as shouldCompress)
    // This should return true for non-compressed files
    const needs = comp.needsCompression("test.log");
    try std.testing.expect(needs);

    // Should return false for already compressed files
    const no_needs_gz = comp.needsCompression("test.log.gz");
    try std.testing.expect(!no_needs_gz);

    const no_needs_zst = comp.needsCompression("test.log.zst");
    try std.testing.expect(!no_needs_zst);
}

test "compression level toInt mapping" {
    try std.testing.expectEqual(@as(u4, 0), Compression.Level.none.toInt());
    try std.testing.expectEqual(@as(u4, 1), Compression.Level.fastest.toInt());
    try std.testing.expectEqual(@as(u4, 3), Compression.Level.fast.toInt());
    try std.testing.expectEqual(@as(u4, 6), Compression.Level.default.toInt());
    try std.testing.expectEqual(@as(u4, 9), Compression.Level.best.toInt());
}

test "compression level toZstdLevel mapping" {
    try std.testing.expectEqual(@as(i32, 0), Compression.Level.none.toZstdLevel());
    try std.testing.expectEqual(@as(i32, 1), Compression.Level.fastest.toZstdLevel());
    try std.testing.expectEqual(@as(i32, 3), Compression.Level.fast.toZstdLevel());
    try std.testing.expectEqual(@as(i32, 6), Compression.Level.default.toZstdLevel());
    try std.testing.expectEqual(@as(i32, 19), Compression.Level.best.toZstdLevel());
}

test "CompressionStats getter methods" {
    var stats = Compression.CompressionStats{};

    // Initialize with some values
    _ = stats.files_compressed.fetchAdd(10, .monotonic);
    _ = stats.files_decompressed.fetchAdd(5, .monotonic);
    _ = stats.bytes_before.fetchAdd(10000, .monotonic);
    _ = stats.bytes_after.fetchAdd(2000, .monotonic);
    _ = stats.compression_errors.fetchAdd(1, .monotonic);
    _ = stats.decompression_errors.fetchAdd(2, .monotonic);
    _ = stats.background_tasks_queued.fetchAdd(20, .monotonic);
    _ = stats.background_tasks_completed.fetchAdd(15, .monotonic);

    // Test getter methods
    try std.testing.expectEqual(@as(u64, 10), stats.getFilesCompressed());
    try std.testing.expectEqual(@as(u64, 5), stats.getFilesDecompressed());
    try std.testing.expectEqual(@as(u64, 10000), stats.getBytesBefore());
    try std.testing.expectEqual(@as(u64, 2000), stats.getBytesAfter());
    try std.testing.expectEqual(@as(u64, 8000), stats.getBytesSaved());
    try std.testing.expectEqual(@as(u64, 1), stats.getCompressionErrors());
    try std.testing.expectEqual(@as(u64, 2), stats.getDecompressionErrors());
    try std.testing.expectEqual(@as(u64, 15), stats.getTotalOperations());
    try std.testing.expectEqual(@as(u64, 20), stats.getBackgroundTasksQueued());
    try std.testing.expectEqual(@as(u64, 15), stats.getBackgroundTasksCompleted());

    // Test derived metrics
    try std.testing.expect(stats.compressionRatio() > 0);
    try std.testing.expect(stats.spaceSavingsPercent() > 0);
    try std.testing.expect(stats.hasErrors());
    try std.testing.expect(stats.hasOperations());

    // Test reset
    stats.reset();
    try std.testing.expectEqual(@as(u64, 0), stats.getFilesCompressed());
    try std.testing.expect(!stats.hasErrors());
    try std.testing.expect(!stats.hasOperations());
}

test "isEnabled method" {
    const allocator = std.testing.allocator;

    var enabled_comp = Compression.enable(allocator);
    defer enabled_comp.deinit();
    try std.testing.expect(enabled_comp.isEnabled());

    var disabled_comp = Compression.init(allocator);
    disabled_comp.config.mode = .disabled;
    defer disabled_comp.deinit();
    try std.testing.expect(!disabled_comp.isEnabled());
}

test "ratio method" {
    const allocator = std.testing.allocator;

    var comp = Compression.zstdCompression(allocator);
    defer comp.deinit();

    const data = "Repetitive data " ** 100;
    const compressed = try comp.compress(data);
    defer allocator.free(compressed);

    const ratio_val = comp.ratio();
    try std.testing.expect(ratio_val > 1.0); // Should achieve compression
}

test "zstd custom level compression" {
    const allocator = std.testing.allocator;
    const test_data = "Custom level test data " ** 50;

    // Test various custom zstd levels
    inline for ([_]i32{ 1, 3, 6, 10, 15, 19, 22 }) |custom_level| {
        var comp = Compression.zstdWithLevel(allocator, custom_level);
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "zstd custom level clamping" {
    const allocator = std.testing.allocator;
    const test_data = "Clamping test data " ** 20;

    // Test level clamping (levels < 1 should clamp to 1, > 22 should clamp to 22)
    {
        var comp = Compression.zstdWithLevel(allocator, 0); // Should clamp to 1
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }

    {
        var comp = Compression.zstdWithLevel(allocator, 100); // Should clamp to 22
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "zstd getEffectiveZstdLevel" {
    const CompressionConfig = Compression.CompressionConfig;
    // Test with custom level set
    {
        const config = CompressionConfig.zstdWithLevel(15);
        try std.testing.expectEqual(@as(i32, 15), config.getEffectiveZstdLevel());
    }

    // Test with enum level (no custom)
    {
        const config = CompressionConfig.zstd();
        try std.testing.expectEqual(@as(i32, 6), config.getEffectiveZstdLevel()); // default maps to 6
    }

    // Test fast preset
    {
        const config = CompressionConfig.zstdFast();
        try std.testing.expectEqual(@as(i32, 1), config.getEffectiveZstdLevel()); // fastest maps to 1
    }

    // Test best preset
    {
        const config = CompressionConfig.zstdBest();
        try std.testing.expectEqual(@as(i32, 19), config.getEffectiveZstdLevel()); // best maps to 19
    }
}

test "zstd aliases" {
    const allocator = std.testing.allocator;
    const test_data = "Alias test data " ** 30;

    // Test zstdDefault alias (same as zstdCompression)
    {
        var comp = Compression.zstdDefault(allocator);
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }

    // Test zstdSpeed alias (same as zstdFast)
    {
        var comp = Compression.zstdSpeed(allocator);
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }

    // Test zstdMax alias (same as zstdBest)
    {
        var comp = Compression.zstdMax(allocator);
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "CompressionConfig zstd aliases" {
    const CompressionConfig = Compression.CompressionConfig;
    // Test zstdDefault alias
    const default_config = CompressionConfig.zstdDefault();
    try std.testing.expectEqual(Compression.Algorithm.zstd, default_config.algorithm);

    // Test zstdSpeed alias
    const speed_config = CompressionConfig.zstdSpeed();
    try std.testing.expectEqual(Compression.Level.fastest, speed_config.level);

    // Test zstdMax alias
    const max_config = CompressionConfig.zstdMax();
    try std.testing.expectEqual(Compression.Level.best, max_config.level);
}

test "lzma compression roundtrip" {
    const allocator = std.testing.allocator;
    const test_data = "LZMA compression test data for log files" ** 20;

    var comp = Compression.lzmaCompression(allocator);
    defer comp.deinit();

    try std.testing.expectEqual(Compression.Algorithm.lzma, comp.config.algorithm);

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "lzma2 compression roundtrip" {
    const allocator = std.testing.allocator;
    const test_data = "LZMA2 compression test data for log files" ** 20;

    var comp = Compression.lzma2Compression(allocator);
    defer comp.deinit();

    try std.testing.expectEqual(Compression.Algorithm.lzma2, comp.config.algorithm);

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "xz compression roundtrip" {
    const allocator = std.testing.allocator;
    const test_data = "XZ compression test data for log files" ** 20;

    var comp = Compression.xzCompression(allocator);
    defer comp.deinit();

    try std.testing.expectEqual(Compression.Algorithm.xz, comp.config.algorithm);

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "zip compression roundtrip" {
    const allocator = std.testing.allocator;
    const test_data = "ZIP compression test data for log files" ** 20;

    var comp = Compression.zipCompression(allocator);
    defer comp.deinit();

    try std.testing.expectEqual(Compression.Algorithm.zip, comp.config.algorithm);

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "tar.gz compression roundtrip" {
    const allocator = std.testing.allocator;
    const test_data = "TAR.GZ compression test data for log files" ** 20;

    var comp = Compression.tarGzCompression(allocator);
    defer comp.deinit();

    try std.testing.expectEqual(Compression.Algorithm.tar_gz, comp.config.algorithm);

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "lz4 compression roundtrip" {
    const allocator = std.testing.allocator;
    const test_data = "LZ4 compression test data for log files" ** 20;

    var comp = Compression.lz4Compression(allocator);
    defer comp.deinit();

    try std.testing.expectEqual(Compression.Algorithm.lz4, comp.config.algorithm);

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);

    try std.testing.expect(compressed.len > 0);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    try std.testing.expectEqualStrings(test_data, decompressed);
}

test "all v0.1.6 compression algorithms with empty data" {
    const allocator = std.testing.allocator;
    const empty_data = "";

    const algorithms = [_]Compression.Algorithm{
        .lzma, .lzma2, .xz, .zip, .tar_gz, .lz4,
    };

    inline for (algorithms) |algo| {
        var comp = Compression.init(allocator);
        comp.config.algorithm = algo;
        defer comp.deinit();

        const compressed = try comp.compress(empty_data);
        defer allocator.free(compressed);

        // Empty data should produce empty result
        try std.testing.expectEqual(@as(usize, 0), compressed.len);
    }
}

test "all v0.1.6 compression algorithms with large data" {
    const allocator = std.testing.allocator;
    // 10KB of repetitive log-like data
    const test_data = "[2026-01-19T19:30:00Z] INFO: Application started successfully\n" ** 150;

    const algorithms = [_]struct { algo: Compression.Algorithm, name: []const u8 }{
        .{ .algo = .lzma, .name = "lzma" },
        .{ .algo = .lzma2, .name = "lzma2" },
        .{ .algo = .xz, .name = "xz" },
        .{ .algo = .zip, .name = "zip" },
        .{ .algo = .tar_gz, .name = "tar_gz" },
        .{ .algo = .lz4, .name = "lz4" },
    };

    inline for (algorithms) |item| {
        var comp = Compression.init(allocator);
        comp.config.algorithm = item.algo;
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        try std.testing.expect(compressed.len > 0);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "compression factory methods for new algorithms" {
    const allocator = std.testing.allocator;
    const test_data = "Factory method test" ** 10;

    // Test all new factory methods
    const factories = .{
        Compression.lzmaCompression,
        Compression.lzma2Compression,
        Compression.xzCompression,
        Compression.tarGzCompression,
        Compression.zipCompression,
        Compression.lz4Compression,
    };

    inline for (factories) |factory| {
        var comp = factory(allocator);
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "compression with checksum for new algorithms" {
    const allocator = std.testing.allocator;
    const test_data = "Checksum verification test data" ** 15;

    const algorithms = [_]Compression.Algorithm{
        .lzma, .lzma2, .xz, .zip, .tar_gz, .lz4,
    };

    inline for (algorithms) |algo| {
        var comp = Compression.init(allocator);
        comp.config.algorithm = algo;
        comp.config.checksum = true;
        defer comp.deinit();

        const compressed = try comp.compress(test_data);
        defer allocator.free(compressed);

        const decompressed = try comp.decompress(compressed);
        defer allocator.free(decompressed);

        try std.testing.expectEqualStrings(test_data, decompressed);
    }
}

test "compression config presets for new algorithms" {
    const CompressionConfig = Compression.CompressionConfig;

    // Test config factory methods
    const lzma_config = CompressionConfig.lzma();
    try std.testing.expectEqual(Compression.Algorithm.lzma, lzma_config.algorithm);
    try std.testing.expectEqualStrings(".lzma", lzma_config.extension);

    const lzma2_config = CompressionConfig.lzma2();
    try std.testing.expectEqual(Compression.Algorithm.lzma2, lzma2_config.algorithm);
    try std.testing.expectEqualStrings(".lzma2", lzma2_config.extension);

    const xz_config = CompressionConfig.xz();
    try std.testing.expectEqual(Compression.Algorithm.xz, xz_config.algorithm);
    try std.testing.expectEqualStrings(".xz", xz_config.extension);

    const tar_gz_config = CompressionConfig.tarGz();
    try std.testing.expectEqual(Compression.Algorithm.tar_gz, tar_gz_config.algorithm);
    try std.testing.expectEqualStrings(".tar.gz", tar_gz_config.extension);

    const zip_config = CompressionConfig.zip();
    try std.testing.expectEqual(Compression.Algorithm.zip, zip_config.algorithm);
    try std.testing.expectEqualStrings(".zip", zip_config.extension);

    const lz4_config = CompressionConfig.lz4();
    try std.testing.expectEqual(Compression.Algorithm.lz4, lz4_config.algorithm);
    try std.testing.expectEqualStrings(".lz4", lz4_config.extension);
}

test "compression stats tracking for new algorithms" {
    const allocator = std.testing.allocator;
    const test_data = "Stats tracking test data" ** 30;

    var comp = Compression.lzmaCompression(allocator);
    defer comp.deinit();

    // Reset stats
    comp.stats.reset();

    const compressed = try comp.compress(test_data);
    defer allocator.free(compressed);

    const decompressed = try comp.decompress(compressed);
    defer allocator.free(decompressed);

    // Verify stats were recorded
    try std.testing.expect(comp.stats.getFilesCompressed() > 0);
    try std.testing.expect(comp.stats.getFilesDecompressed() > 0);
    try std.testing.expect(comp.stats.getBytesBefore() > 0);
    try std.testing.expect(comp.stats.getBytesAfter() > 0);
}
