//! Log Sampling Module
//!
//! Controls log throughput by selectively allowing records through
//! based on configurable sampling strategies.
//!
//! Strategies:
//! - none: Allow all records (no sampling)
//! - probability: Random sampling with specified probability (0.0-1.0)
//! - rate_limit: Allow N records per time window (sliding window)
//! - every_n: Deterministic sampling (1 per N records)
//! - adaptive: Auto-adjust sampling rate based on target throughput
//!
//! Use Cases:
//! - High-volume production systems requiring reduced log volume
//! - Cost control for cloud logging services
//! - Debug sampling without overwhelming storage
//! - Load-based adaptive throttling
//!
//! Performance:
//! - O(1) per sampling decision
//! - Lock-free fast path for read-only checks
//! - Zero allocations after initialization

const std = @import("std");
const Config = @import("config.zig").Config;
const SinkConfig = @import("sink.zig").SinkConfig;
const Constants = @import("constants.zig");
const Utils = @import("utils.zig");

/// Sampler for controlling log throughput with comprehensive monitoring.
pub const Sampler = struct {
    /// Sampling statistics for monitoring and diagnostics.
    pub const SamplerStats = struct {
        total_records_sampled: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        records_accepted: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        records_rejected: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        rate_limit_exceeded: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        rate_adjustments: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),

        /// Calculate current accept rate (0.0 - 1.0)
        pub fn getAcceptRate(self: *const SamplerStats) f64 {
            return Utils.calculateRate(
                Utils.atomicLoadU64(&self.records_accepted),
                Utils.atomicLoadU64(&self.total_records_sampled),
            );
        }

        /// Calculate current reject rate (0.0 - 1.0)
        pub fn getRejectRate(self: *const SamplerStats) f64 {
            return Utils.calculateRate(
                Utils.atomicLoadU64(&self.records_rejected),
                Utils.atomicLoadU64(&self.total_records_sampled),
            );
        }

        /// Returns true if any records have been rejected.
        pub fn hasRejections(self: *const SamplerStats) bool {
            return Utils.atomicLoadU64(&self.records_rejected) > 0;
        }

        /// Returns true if rate limit has been exceeded at least once.
        pub fn hasRateLimitExceeded(self: *const SamplerStats) bool {
            return Utils.atomicLoadU64(&self.rate_limit_exceeded) > 0;
        }

        /// Returns the rate limit exceeded percentage (0.0 - 1.0).
        pub fn getRateLimitExceededRate(self: *const SamplerStats) f64 {
            return Utils.calculateRate(
                Utils.atomicLoadU64(&self.rate_limit_exceeded),
                Utils.atomicLoadU64(&self.records_rejected),
            );
        }

        /// Returns total records sampled as u64.
        pub fn getTotal(self: *const SamplerStats) u64 {
            return Utils.atomicLoadU64(&self.total_records_sampled);
        }

        /// Returns accepted records count as u64.
        pub fn getAccepted(self: *const SamplerStats) u64 {
            return Utils.atomicLoadU64(&self.records_accepted);
        }

        /// Returns rejected records count as u64.
        pub fn getRejected(self: *const SamplerStats) u64 {
            return Utils.atomicLoadU64(&self.records_rejected);
        }
    };

    /// Reason for rejecting a sample.
    pub const SampleRejectReason = enum {
        /// Rejected due to probability sampling threshold.
        probability_filter,
        /// Rejected because rate limit was exceeded in current window.
        rate_limit_exceeded,
        /// Rejected by every-N sampling (not Nth record).
        every_n_filter,
        /// Rejected by adaptive sampling rate.
        adaptive_rate_exceeded,
        /// Rejected because sampling strategy is disabled.
        strategy_disabled,
    };

    /// Detailed sampling decision payload.
    pub const SampleDecision = struct {
        /// Whether the record was accepted by sampler.
        accepted: bool,
        /// Effective sampling rate used for the decision.
        sample_rate: f64,
        /// Optional reject reason when `accepted` is false.
        reject_reason: ?SampleRejectReason = null,
        /// Whether this was accepted because of a bypass level.
        bypassed: bool = false,
    };

    const RateExceededInfo = struct { count: u32, max: u32 };
    const AdjustmentInfo = struct { old: f64, new: f64 };

    /// Sampling strategy configuration.
    pub const Strategy = Config.SamplingConfig.Strategy;

    /// Configuration for rate limiting strategy.
    pub const RateLimitConfig = Config.SamplingConfig.SamplingRateLimitConfig;

    /// Configuration for adaptive sampling strategy.
    pub const AdaptiveConfig = Config.SamplingConfig.AdaptiveConfig;

    /// Internal sampler state (counters, RNG, statistics).
    const SamplerState = struct {
        /// Record counter for every-N sampling.
        counter: u64 = 0,
        /// Start time of current rate-limiting window.
        window_start: i64 = 0,
        /// Number of records in current window.
        window_count: u32 = 0,
        /// Current adaptive sampling rate.
        current_rate: f64 = 1.0,
        /// Last time adaptive rate was adjusted.
        last_adjustment: i64 = 0,
        /// Random number generator for probability sampling.
        rng: std.Random.DefaultPrng,
        /// Tokens available for token bucket.
        tokens: f64 = 0.0,
        /// Last refill time for token bucket.
        last_refill: i64 = 0,

        /// Thread-safe statistics.
        stats: SamplerStats = .{},

        fn init() SamplerState {
            const seed = @as(u64, @intCast(Utils.currentMillis()));
            return .{
                .rng = std.Random.DefaultPrng.init(seed),
            };
        }
    };

    /// Memory allocator for any future allocations.
    allocator: std.mem.Allocator,
    /// Active sampling strategy.
    strategy: Strategy,
    /// Mask of levels that always bypass sampling.
    bypass_levels: ?@import("level.zig").LevelMask = null,
    /// Internal state (counters, RNG, window tracking).
    state: SamplerState,
    /// Mutex for thread-safe operations.
    mutex: std.Io.Mutex = std.Io.Mutex.init,

    /// Callback invoked when a record passes sampling.
    /// Parameters: (sample_rate: f64)
    on_sample_accept: ?*const fn (f64) void = null,

    /// Callback invoked when a record is rejected by sampling.
    /// Parameters: (sample_rate: f64, reason: SampleRejectReason)
    on_sample_reject: ?*const fn (f64, SampleRejectReason) void = null,

    /// Callback invoked when rate limit is exceeded.
    /// Parameters: (window_count: u32, max_allowed: u32)
    on_rate_exceeded: ?*const fn (u32, u32) void = null,

    /// Callback invoked when adaptive sampling rate is adjusted.
    /// Parameters: (old_rate: f64, new_rate: f64, reason: []const u8)
    on_rate_adjustment: ?*const fn (f64, f64, []const u8) void = null,

    /// Initializes a new Sampler with the specified strategy.
    ///
    /// Arguments:
    ///     allocator: Memory allocator for any future allocations.
    ///     strategy: The sampling strategy to use.
    ///
    /// Returns:
    ///     A new Sampler instance ready for use.
    ///
    /// Performance:
    ///     Time: O(1) - simple struct initialization
    ///     Space: O(1) - fixed-size internal state
    pub fn init(allocator: std.mem.Allocator, strategy: Strategy) Sampler {
        return initWithConfig(allocator, .{ .strategy = strategy });
    }

    /// Initializes a new Sampler with full configuration.
    pub fn initWithConfig(allocator: std.mem.Allocator, config: Config.SamplingConfig) Sampler {
        var sampler = Sampler{
            .allocator = allocator,
            .strategy = config.strategy,
            .bypass_levels = config.bypass_levels,
            .state = SamplerState.init(),
        };
        sampler.resetStateForStrategy();
        return sampler;
    }

    /// Alias for init().
    pub const create = init;

    /// Releases resources associated with the sampler.
    ///
    /// Safe to call multiple times (idempotent).
    pub fn deinit(self: *Sampler) void {
        _ = self;
        // No resources to free - sampler is zero-copy after init
    }

    /// Alias for deinit().
    pub const destroy = deinit;

    /// Sets the callback for when a record passes sampling.
    pub fn setAcceptCallback(self: *Sampler, callback: *const fn (f64) void) void {
        self.on_sample_accept = callback;
    }

    /// Alias for setAcceptCallback
    pub const onAccept = setAcceptCallback;

    /// Sets the callback for when a record is rejected.
    pub fn setRejectCallback(self: *Sampler, callback: *const fn (f64, SampleRejectReason) void) void {
        self.on_sample_reject = callback;
    }

    /// Alias for setRejectCallback
    pub const onReject = setRejectCallback;

    /// Sets the callback for rate limit exceeded events.
    pub fn setRateLimitCallback(self: *Sampler, callback: *const fn (u32, u32) void) void {
        self.on_rate_exceeded = callback;
    }

    /// Alias for setRateLimitCallback
    pub const onRateLimit = setRateLimitCallback;

    /// Sets the callback for rate adjustments (adaptive sampling).
    pub fn setAdjustmentCallback(self: *Sampler, callback: *const fn (f64, f64, []const u8) void) void {
        self.on_rate_adjustment = callback;
    }

    /// Alias for setAdjustmentCallback
    pub const onAdjustment = setAdjustmentCallback;

    /// Determines whether a record should be sampled (allowed through).
    ///
    /// This method is thread-safe and optimized for minimal contention.
    ///
    /// Returns:
    ///     true if the record should be logged, false if it should be dropped.
    ///
    /// Performance:
    ///     Typical: O(1) - fast path without mutex
    ///     Worst case: O(1) - short-lived lock for adaptive strategy
    pub fn shouldSample(self: *Sampler) bool {
        return self.shouldSampleWithReason().accepted;
    }

    /// Checks if a specific log level bypasses sampling entirely.
    pub fn shouldSampleLevel(self: *Sampler, level: @import("level.zig").Level) bool {
        return self.shouldSampleLevelWithReason(level).accepted;
    }

    fn clampRate(input_rate: f64) f64 {
        if (std.math.isNan(input_rate)) return 0.0;
        return Utils.clamp(f64, input_rate, 0.0, 1.0);
    }

    fn evaluateSampleDecisionLocked(
        self: *Sampler,
        now: i64,
        rate_exceeded_info: *?RateExceededInfo,
        adjustment_info: *?AdjustmentInfo,
    ) SampleDecision {
        return switch (self.strategy) {
            .none => .{ .accepted = true, .sample_rate = 1.0 },
            .probability => |prob| blk: {
                const effective = clampRate(prob);
                const random = self.state.rng.random().float(f64);
                if (random < effective) {
                    break :blk .{ .accepted = true, .sample_rate = effective };
                }
                break :blk .{
                    .accepted = false,
                    .sample_rate = effective,
                    .reject_reason = .probability_filter,
                };
            },
            .rate_limit => |config| blk: {
                const window_ms: i64 = @intCast(config.window_ms);

                if (now - self.state.window_start >= window_ms) {
                    self.state.window_start = now;
                    self.state.window_count = 0;
                }

                if (self.state.window_count < config.max_records) {
                    self.state.window_count += 1;
                    break :blk .{ .accepted = true, .sample_rate = 1.0 };
                }

                _ = self.state.stats.rate_limit_exceeded.fetchAdd(1, .monotonic);
                rate_exceeded_info.* = .{ .count = self.state.window_count, .max = config.max_records };
                break :blk .{
                    .accepted = false,
                    .sample_rate = 1.0,
                    .reject_reason = .rate_limit_exceeded,
                };
            },
            .every_n => |n| blk: {
                if (n == 0) {
                    break :blk .{ .accepted = true, .sample_rate = 1.0 };
                }

                const effective = 1.0 / @as(f64, @floatFromInt(n));
                self.state.counter += 1;
                if ((self.state.counter % n) == 0) {
                    break :blk .{ .accepted = true, .sample_rate = effective };
                }

                break :blk .{
                    .accepted = false,
                    .sample_rate = effective,
                    .reject_reason = .every_n_filter,
                };
            },
            .adaptive => |config| blk: {
                if (Utils.elapsedMs(self.state.last_adjustment) >= config.adjustment_interval_ms) {
                    const actual_rate = Utils.calculateThroughputMs(self.state.window_count, @intCast(config.adjustment_interval_ms));
                    const old_rate = self.state.current_rate;
                    const target: f64 = @floatFromInt(config.target_rate);

                    if (actual_rate > target) {
                        self.state.current_rate = @max(config.min_sample_rate, self.state.current_rate * 0.9);
                    } else {
                        self.state.current_rate = @min(config.max_sample_rate, self.state.current_rate * 1.1);
                    }

                    if (self.state.current_rate != old_rate) {
                        _ = self.state.stats.rate_adjustments.fetchAdd(1, .monotonic);
                        adjustment_info.* = .{ .old = old_rate, .new = self.state.current_rate };
                    }

                    self.state.window_count = 0;
                    self.state.last_adjustment = now;
                }

                self.state.window_count += 1;
                const effective = clampRate(self.state.current_rate);
                const random = self.state.rng.random().float(f64);
                if (random < effective) {
                    break :blk .{ .accepted = true, .sample_rate = effective };
                }

                break :blk .{
                    .accepted = false,
                    .sample_rate = effective,
                    .reject_reason = .adaptive_rate_exceeded,
                };
            },
            .token_bucket => |config| blk: {
                const elapsed_ms = now - self.state.last_refill;
                const tokens_to_add = @as(f64, @floatFromInt(elapsed_ms)) * (@as(f64, @floatFromInt(config.refill_rate_per_sec)) / 1000.0);

                self.state.tokens = @min(self.state.tokens + tokens_to_add, @as(f64, @floatFromInt(config.burst_capacity)));
                self.state.last_refill = now;

                if (self.state.tokens >= 1.0) {
                    self.state.tokens -= 1.0;
                    break :blk .{ .accepted = true, .sample_rate = 1.0 };
                }

                _ = self.state.stats.rate_limit_exceeded.fetchAdd(1, .monotonic);
                break :blk .{
                    .accepted = false,
                    .sample_rate = 1.0,
                    .reject_reason = .rate_limit_exceeded,
                };
            },
        };
    }

    /// Determines whether a record should be sampled and includes decision details.
    pub fn shouldSampleWithReason(self: *Sampler) SampleDecision {
        return self.shouldSampleLevelWithReason(null);
    }

    /// Determines whether a record of the specified level should be sampled.
    pub fn shouldSampleLevelWithReason(self: *Sampler, level: ?@import("level.zig").Level) SampleDecision {
        if (level) |lvl| {
            if (self.bypass_levels) |bypass| {
                if (bypass.isEnabled(lvl)) {
                    return self.applyDecision(.{ .accepted = true, .sample_rate = 1.0, .bypassed = true }, null, null);
                }
            }
        }

        _ = self.state.stats.total_records_sampled.fetchAdd(1, .monotonic);

        var rate_exceeded_info: ?RateExceededInfo = null;
        var adjustment_info: ?AdjustmentInfo = null;

        self.mutex.lockUncancelable(Utils.io());
        const sample_decision = self.evaluateSampleDecisionLocked(
            Utils.currentMillis(),
            &rate_exceeded_info,
            &adjustment_info,
        );
        self.mutex.unlock(Utils.io());

        return self.applyDecision(sample_decision, rate_exceeded_info, adjustment_info);
    }

    /// Determines whether a record should be sampled using a deterministic key.
    ///
    /// Useful when you want consistent sampling for the same ID (user/session/etc.).
    pub fn shouldSampleKey(self: *Sampler, key: []const u8) bool {
        return self.shouldSampleKeyWithReason(key).accepted;
    }

    /// Determines whether a record should be sampled using a deterministic key,
    /// returning the structured decision payload.
    pub fn shouldSampleKeyWithReason(self: *Sampler, key: []const u8) SampleDecision {
        return switch (self.strategy) {
            .none => blk: {
                _ = self.state.stats.total_records_sampled.fetchAdd(1, .monotonic);
                break :blk self.applyDecision(.{ .accepted = true, .sample_rate = 1.0 }, null, null);
            },
            .probability => |prob| blk: {
                _ = self.state.stats.total_records_sampled.fetchAdd(1, .monotonic);
                const effective = clampRate(prob);
                const roll = hashToUnitInterval(key);
                if (roll < effective) {
                    break :blk self.applyDecision(.{ .accepted = true, .sample_rate = effective }, null, null);
                }
                break :blk self.applyDecision(.{ .accepted = false, .sample_rate = effective, .reject_reason = .probability_filter }, null, null);
            },
            .every_n => |n| blk: {
                _ = self.state.stats.total_records_sampled.fetchAdd(1, .monotonic);
                if (n == 0) {
                    break :blk self.applyDecision(.{ .accepted = true, .sample_rate = 1.0 }, null, null);
                }
                const effective = 1.0 / @as(f64, @floatFromInt(n));
                const key_decision = if (@mod(hashToU64(key), @as(u64, n)) == 0)
                    SampleDecision{ .accepted = true, .sample_rate = effective }
                else
                    SampleDecision{ .accepted = false, .sample_rate = effective, .reject_reason = .every_n_filter };
                break :blk self.applyDecision(key_decision, null, null);
            },
            .rate_limit, .adaptive, .token_bucket => self.shouldSampleWithReason(),
        };
    }

    fn applyDecision(
        self: *Sampler,
        sample_decision: SampleDecision,
        rate_exceeded_info: ?RateExceededInfo,
        adjustment_info: ?AdjustmentInfo,
    ) SampleDecision {
        if (adjustment_info) |info| {
            if (self.on_rate_adjustment) |cb| cb(info.old, info.new, "throughput adjustment");
        }

        if (rate_exceeded_info) |info| {
            if (self.on_rate_exceeded) |cb| cb(info.count, info.max);
        }

        if (sample_decision.accepted) {
            _ = self.state.stats.records_accepted.fetchAdd(1, .monotonic);
            if (self.on_sample_accept) |cb| cb(sample_decision.sample_rate);
        } else {
            _ = self.state.stats.records_rejected.fetchAdd(1, .monotonic);
            if (self.on_sample_reject) |cb| cb(sample_decision.sample_rate, sample_decision.reject_reason orelse .strategy_disabled);
        }

        return sample_decision;
    }

    fn hashToU64(key: []const u8) u64 {
        return std.hash.Wyhash.hash(0, key);
    }

    fn hashToUnitInterval(key: []const u8) f64 {
        const hash = hashToU64(key);
        const denom: f64 = @floatFromInt(std.math.maxInt(u64));
        return @as(f64, @floatFromInt(hash)) / denom;
    }

    fn resetStateForStrategy(self: *Sampler) void {
        self.state.counter = 0;
        self.state.window_count = 0;
        self.state.window_start = Utils.currentMillis();
        self.state.last_adjustment = Utils.currentMillis();
        self.state.last_refill = Utils.currentMillis();
        self.state.current_rate = switch (self.strategy) {
            .adaptive => clampRate(self.state.current_rate),
            .probability => |prob| clampRate(prob),
            .none, .rate_limit, .token_bucket => 1.0,
            .every_n => |n| if (n == 0) 1.0 else 1.0 / @as(f64, @floatFromInt(n)),
        };
        self.state.tokens = switch (self.strategy) {
            .token_bucket => |config| @as(f64, @floatFromInt(config.burst_capacity)),
            else => 0.0,
        };
    }

    /// Updates strategy at runtime and resets strategy-specific counters.
    pub fn setStrategy(self: *Sampler, strategy: Strategy) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        self.strategy = strategy;
        self.resetStateForStrategy();
    }

    /// Sets probability strategy using clamped probability [0.0, 1.0].
    pub fn setProbability(self: *Sampler, probability_value: f64) void {
        self.setStrategy(.{ .probability = clampRate(probability_value) });
    }

    /// Sets rate-limit strategy.
    ///
    /// Zero values are normalized to safe defaults.
    pub fn setRateLimit(self: *Sampler, max_records: u32, window_ms: u64) void {
        self.setStrategy(.{ .rate_limit = .{
            .max_records = if (max_records == 0) 1 else max_records,
            .window_ms = if (window_ms == 0) Constants.SamplingDefaults.rate_limit_window_ms else window_ms,
        } });
    }

    /// Sets every-N strategy.
    pub fn setEveryN(self: *Sampler, n: u32) void {
        self.setStrategy(.{ .every_n = n });
    }

    /// Sets adaptive strategy and normalizes bounds.
    pub fn setAdaptive(self: *Sampler, config: AdaptiveConfig) void {
        const min_rate = clampRate(config.min_sample_rate);
        const max_rate = clampRate(config.max_sample_rate);
        const bounded_min = @min(min_rate, max_rate);
        const bounded_max = @max(min_rate, max_rate);

        self.setStrategy(.{ .adaptive = .{
            .target_rate = if (config.target_rate == 0) 1 else config.target_rate,
            .adjustment_interval_ms = if (config.adjustment_interval_ms == 0)
                Constants.SamplingDefaults.adaptive_adjustment_interval_ms
            else
                config.adjustment_interval_ms,
            .min_sample_rate = bounded_min,
            .max_sample_rate = bounded_max,
        } });

        self.mutex.lockUncancelable(Utils.io());
        self.state.current_rate = bounded_max;
        self.mutex.unlock(Utils.io());
    }

    /// Reseeds the internal RNG for probability-based sampling.
    pub fn setSeed(self: *Sampler, seed: u64) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.state.rng = std.Random.DefaultPrng.init(seed);
    }

    /// Disables filtering and allows all records through.
    pub fn disableSampling(self: *Sampler) void {
        self.setStrategy(.none);
    }

    /// Returns remaining quota in current rate-limit window, if applicable.
    pub fn remainingWindowQuota(self: *Sampler) ?u32 {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        return switch (self.strategy) {
            .rate_limit => |config| {
                if (self.state.window_count >= config.max_records) return 0;
                return config.max_records - self.state.window_count;
            },
            else => null,
        };
    }

    /// Returns milliseconds until rate-limit window reset, if applicable.
    pub fn windowResetInMs(self: *Sampler) ?u64 {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        return switch (self.strategy) {
            .rate_limit => |config| {
                const elapsed = Utils.currentMillis() - self.state.window_start;
                const remaining = @as(i64, @intCast(config.window_ms)) - elapsed;
                return if (remaining > 0) @as(u64, @intCast(remaining)) else 0;
            },
            else => null,
        };
    }

    /// Returns accept rate from stats.
    pub fn acceptRate(self: *const Sampler) f64 {
        return self.state.stats.getAcceptRate();
    }

    /// Returns reject rate from stats.
    pub fn rejectRate(self: *const Sampler) f64 {
        return self.state.stats.getRejectRate();
    }

    /// Resets the sampler state.
    pub fn reset(self: *Sampler) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        self.state = SamplerState.init();
    }

    /// Alias for reset
    pub const clear = reset;

    /// Returns the current sampling rate (for adaptive sampling).
    pub fn getCurrentRate(self: *Sampler) f64 {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        return switch (self.strategy) {
            .none => 1.0,
            .probability => |prob| prob,
            .rate_limit, .token_bucket => 1.0,
            .every_n => |n| 1.0 / @as(f64, @floatFromInt(n)),
            .adaptive => self.state.current_rate,
        };
    }

    /// Returns statistics about the sampler.
    pub fn getStats(self: *Sampler) SamplerStats {
        return .{
            .total_records_sampled = std.atomic.Value(Constants.AtomicUnsigned).init(@as(Constants.AtomicUnsigned, self.state.stats.total_records_sampled.load(.monotonic))),
            .records_accepted = std.atomic.Value(Constants.AtomicUnsigned).init(@as(Constants.AtomicUnsigned, self.state.stats.records_accepted.load(.monotonic))),
            .records_rejected = std.atomic.Value(Constants.AtomicUnsigned).init(@as(Constants.AtomicUnsigned, self.state.stats.records_rejected.load(.monotonic))),
            .rate_limit_exceeded = std.atomic.Value(Constants.AtomicUnsigned).init(@as(Constants.AtomicUnsigned, self.state.stats.rate_limit_exceeded.load(.monotonic))),
            .rate_adjustments = std.atomic.Value(Constants.AtomicUnsigned).init(@as(Constants.AtomicUnsigned, self.state.stats.rate_adjustments.load(.monotonic))),
        };
    }

    /// Resets statistics.
    pub fn resetStats(self: *Sampler) void {
        self.state.stats = .{};
    }

    /// Alias for resetStats
    pub const clearStats = resetStats;

    /// Returns true if sampling is enabled.
    pub fn isEnabled(self: *const Sampler) bool {
        return self.strategy != .none;
    }

    /// Alias for isEnabled
    pub const enabled = isEnabled;

    /// Returns the strategy name.
    pub fn strategyName(self: *const Sampler) []const u8 {
        return switch (self.strategy) {
            .none => "none",
            .probability => "probability",
            .rate_limit => "rate_limit",
            .every_n => "every_n",
            .adaptive => "adaptive",
            .token_bucket => "token_bucket",
        };
    }

    /// Alias for strategyName
    pub const name = strategyName;

    /// Returns total records processed.
    pub fn totalProcessed(self: *const Sampler) u64 {
        return @as(u64, self.state.stats.total_records_sampled.load(.monotonic));
    }

    /// Alias for totalProcessed
    pub const total_ = totalProcessed;

    /// Returns total records accepted.
    pub fn totalAccepted(self: *const Sampler) u64 {
        return @as(u64, self.state.stats.records_accepted.load(.monotonic));
    }

    /// Alias for totalAccepted
    pub const accepted_ = totalAccepted;

    /// Returns total records rejected.
    pub fn totalRejected(self: *const Sampler) u64 {
        return @as(u64, self.state.stats.records_rejected.load(.monotonic));
    }

    /// Alias for totalRejected
    pub const rejected_ = totalRejected;

    /// Alias for shouldSample
    pub const sample = shouldSample;
    pub const check = shouldSample;
    pub const allow = shouldSample;

    /// Alias for shouldSampleWithReason
    pub const sampleWithReason = shouldSampleWithReason;
    pub const decision = shouldSampleWithReason;

    /// Alias for shouldSampleKey
    pub const sampleKey = shouldSampleKey;
    pub const keyDecision = shouldSampleKeyWithReason;

    /// Alias for getCurrentRate
    pub const rate = getCurrentRate;

    /// Alias for setStrategy
    pub const configure = setStrategy;

    /// Alias for setProbability
    pub const probability = setProbability;
    pub const setProb = setProbability;

    /// Alias for setRateLimit
    pub const rateLimit = setRateLimit;
    pub const configureRateLimit = setRateLimit;

    /// Alias for setEveryN
    pub const everyN = setEveryN;

    /// Alias for setAdaptive
    pub const adaptive = setAdaptive;

    /// Alias for setSeed
    pub const reseed = setSeed;

    /// Alias for disableSampling
    pub const disable = disableSampling;
    pub const off = disableSampling;

    /// Alias for remainingWindowQuota
    pub const quotaLeft = remainingWindowQuota;

    /// Alias for windowResetInMs
    pub const resetInMs = windowResetInMs;

    /// Alias for acceptRate
    pub const acceptanceRate = acceptRate;

    /// Alias for rejectRate
    pub const rejectionRate = rejectRate;

    /// Alias for getStats
    pub const statistics = getStats;
    pub const stats_ = getStats;
};

/// Pre-built sampler configurations for common use cases.
pub const SamplerPresets = struct {
    /// No sampling - all records pass through.
    pub fn none(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .none);
    }

    /// Sample approximately 10% of records.
    pub fn sample10Percent(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .probability = 0.1 });
    }

    /// Sample approximately 50% of records.
    pub fn sample50Percent(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .probability = 0.5 });
    }

    /// Sample approximately 1% of records (high-volume production).
    pub fn sample1Percent(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .probability = 0.01 });
    }

    /// Limit to 100 records per second.
    pub fn limit100PerSecond(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .rate_limit = .{
            .max_records = 100,
            .window_ms = Constants.SamplingDefaults.rate_limit_window_ms,
        } });
    }

    /// Limit to 1000 records per second.
    pub fn limit1000PerSecond(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .rate_limit = .{
            .max_records = Constants.RateLimitDefaults.max_per_second,
            .window_ms = Constants.SamplingDefaults.rate_limit_window_ms,
        } });
    }

    /// Limit to 10 records per second (debug/low-volume).
    pub fn limit10PerSecond(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .rate_limit = .{
            .max_records = 10,
            .window_ms = Constants.SamplingDefaults.rate_limit_window_ms,
        } });
    }

    /// Sample every 10th record.
    pub fn every10th(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .every_n = 10 });
    }

    /// Sample every 100th record (high-volume production).
    pub fn every100th(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .every_n = 100 });
    }

    /// Sample every 5th record.
    pub fn every5th(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .every_n = 5 });
    }

    /// Adaptive sampling targeting 1000 records per second.
    pub fn adaptive1000PerSecond(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .adaptive = .{
            .target_rate = Constants.ConfigPresetDefaults.high_throughput_sampling_target_rate,
        } });
    }

    /// Adaptive sampling targeting 100 records per second.
    pub fn adaptive100PerSecond(allocator: std.mem.Allocator) Sampler {
        return Sampler.init(allocator, .{ .adaptive = .{
            .target_rate = 100,
        } });
    }

    /// Creates a sampled sink configuration.
    pub fn createSampledSink(file_path: []const u8) SinkConfig {
        return SinkConfig{
            .path = file_path,
            .color = false,
        };
    }
};

test "sampler probability" {
    var sampler = Sampler.init(std.testing.allocator, .{ .probability = 0.5 });
    defer sampler.deinit();

    var sampled: u32 = 0;
    const iterations: u32 = Constants.ConfigPresetDefaults.high_throughput_sampling_target_rate;
    for (0..iterations) |_| {
        if (sampler.shouldSample()) {
            sampled += 1;
        }
    }

    const rate = @as(f64, @floatFromInt(sampled)) / @as(f64, @floatFromInt(iterations));
    try std.testing.expect(rate > 0.3 and rate < 0.7);
}

test "sampler rate limit" {
    var sampler = Sampler.init(std.testing.allocator, .{ .rate_limit = .{
        .max_records = 10,
        .window_ms = Constants.SamplingDefaults.rate_limit_window_ms,
    } });
    defer sampler.deinit();

    var sampled: u32 = 0;
    for (0..20) |_| {
        if (sampler.shouldSample()) {
            sampled += 1;
        }
    }

    try std.testing.expectEqual(@as(u32, 10), sampled);
}

test "sampler stats and callbacks" {
    var sampler = Sampler.init(std.testing.allocator, .{ .rate_limit = .{
        .max_records = 5,
        .window_ms = Constants.SamplingDefaults.rate_limit_window_ms,
    } });
    defer sampler.deinit();

    for (0..10) |_| {
        _ = sampler.shouldSample();
    }

    const stats = sampler.getStats();
    try std.testing.expectEqual(@as(u64, 10), stats.total_records_sampled.load(.monotonic));
    try std.testing.expectEqual(@as(u64, 5), stats.records_accepted.load(.monotonic));
    try std.testing.expectEqual(@as(u64, 5), stats.records_rejected.load(.monotonic));
    try std.testing.expectEqual(@as(u64, 5), stats.rate_limit_exceeded.load(.monotonic));
}

test "sampler every_n" {
    var sampler = Sampler.init(std.testing.allocator, .{ .every_n = 3 });
    defer sampler.deinit();

    try std.testing.expectEqual(false, sampler.shouldSample()); // 1
    try std.testing.expectEqual(false, sampler.shouldSample()); // 2
    try std.testing.expectEqual(true, sampler.shouldSample()); // 3
    try std.testing.expectEqual(false, sampler.shouldSample()); // 4
    try std.testing.expectEqual(false, sampler.shouldSample()); // 5
    try std.testing.expectEqual(true, sampler.shouldSample()); // 6
}

test "sampler adaptive" {
    var sampler = Sampler.init(std.testing.allocator, .{ .adaptive = .{
        .target_rate = 100,
        .adjustment_interval_ms = 50,
        .min_sample_rate = 0.01,
        .max_sample_rate = 1.0,
    } });
    defer sampler.deinit();

    // Initial rate should be 1.0
    try std.testing.expectEqual(1.0, sampler.getCurrentRate());

    // Stimulate with many records to force rate decrease
    for (0..200) |_| {
        _ = sampler.shouldSample();
    }

    // Wait for adjustment interval
    Utils.sleepMs(60);

    // One more sample to trigger adjustment
    _ = sampler.shouldSample();

    const rate = sampler.getCurrentRate();
    try std.testing.expect(rate < 1.0);
}

test "sampler key-based deterministic sampling" {
    var sampler = Sampler.init(std.testing.allocator, .{ .probability = 0.5 });
    defer sampler.deinit();

    const first = sampler.shouldSampleKey("user-123");
    const second = sampler.shouldSampleKey("user-123");
    try std.testing.expectEqual(first, second);
}

test "sampler decision details include reason" {
    var sampler = Sampler.init(std.testing.allocator, .{ .every_n = 2 });
    defer sampler.deinit();

    const first = sampler.shouldSampleWithReason();
    try std.testing.expect(!first.accepted);
    try std.testing.expect(first.reject_reason != null);

    const second = sampler.shouldSampleWithReason();
    try std.testing.expect(second.accepted);
    try std.testing.expectEqual(@as(?Sampler.SampleRejectReason, null), second.reject_reason);
}

test "sampler rate limit quota helpers" {
    var sampler = Sampler.init(std.testing.allocator, .{ .rate_limit = .{
        .max_records = 3,
        .window_ms = 500,
    } });
    defer sampler.deinit();

    try std.testing.expectEqual(@as(?u32, 3), sampler.remainingWindowQuota());
    try std.testing.expect(sampler.windowResetInMs().? <= 500);

    _ = sampler.shouldSample();
    _ = sampler.shouldSample();

    try std.testing.expectEqual(@as(?u32, 1), sampler.remainingWindowQuota());
}

test "sampler set strategy runtime" {
    var sampler = Sampler.init(std.testing.allocator, .{ .probability = 1.0 });
    defer sampler.deinit();

    sampler.setStrategy(.{ .every_n = 3 });
    try std.testing.expect(std.mem.eql(u8, sampler.strategyName(), "every_n"));

    // First two are rejected, third accepted for every_n=3.
    try std.testing.expect(!sampler.shouldSample());
    try std.testing.expect(!sampler.shouldSample());
    try std.testing.expect(sampler.shouldSample());
}

test "sampler explicit strategy control helpers" {
    var sampler = Sampler.init(std.testing.allocator, .none);
    defer sampler.deinit();

    sampler.setProbability(1.5);
    try std.testing.expect(std.mem.eql(u8, sampler.strategyName(), "probability"));
    try std.testing.expectEqual(@as(f64, 1.0), sampler.getCurrentRate());

    sampler.setRateLimit(2, 0);
    try std.testing.expect(std.mem.eql(u8, sampler.strategyName(), "rate_limit"));
    try std.testing.expectEqual(@as(?u32, 2), sampler.remainingWindowQuota());
    _ = sampler.shouldSample();
    _ = sampler.shouldSample();
    try std.testing.expectEqual(@as(?u32, 0), sampler.remainingWindowQuota());

    sampler.setEveryN(2);
    try std.testing.expect(!sampler.shouldSample());
    try std.testing.expect(sampler.shouldSample());

    sampler.setAdaptive(.{
        .target_rate = 0,
        .adjustment_interval_ms = 0,
        .min_sample_rate = 0.8,
        .max_sample_rate = 0.2,
    });
    try std.testing.expect(std.mem.eql(u8, sampler.strategyName(), "adaptive"));
    const adaptive_rate = sampler.getCurrentRate();
    try std.testing.expect(adaptive_rate >= 0.2 and adaptive_rate <= 0.8);

    sampler.disableSampling();
    try std.testing.expect(!sampler.isEnabled());
    try std.testing.expect(sampler.shouldSample());
}

test "sampler token bucket phase 3" {
    const alloc = std.testing.allocator;
    var sampler = Sampler.initWithConfig(alloc, .{ .enabled = true, .strategy = .{ .token_bucket = .{ .burst_capacity = 3, .refill_rate_per_sec = 1 } } });
    defer sampler.deinit();

    try std.testing.expect(std.mem.eql(u8, sampler.strategyName(), "token_bucket"));

    // Can sample up to burst capacity (3)
    try std.testing.expect(sampler.shouldSample());
    try std.testing.expect(sampler.shouldSample());
    try std.testing.expect(sampler.shouldSample());
    // 4th should fail since capacity is exhausted
    try std.testing.expect(!sampler.shouldSample());
}

test "sampler bypass levels phase 3" {
    const alloc = std.testing.allocator;
    var bypass_mask = @import("level.zig").LevelMask.init();
    bypass_mask.enable(.err);

    var sampler = Sampler.initWithConfig(alloc, .{
        .enabled = true,
        .strategy = .{ .probability = 0.0 }, // Would normally reject everything
        .bypass_levels = bypass_mask,
    });
    defer sampler.deinit();

    const Record = @import("record.zig").Record;
    var err_record = Record.init(alloc, .err, "error");
    defer err_record.deinit();
    var info_record = Record.init(alloc, .info, "info");
    defer info_record.deinit();

    // Verify bypass logic
    if (sampler.bypass_levels) |mask| {
        try std.testing.expect(mask.isEnabled(err_record.level));
        try std.testing.expect(!mask.isEnabled(info_record.level));
    } else {
        try std.testing.expect(false);
    }
}
