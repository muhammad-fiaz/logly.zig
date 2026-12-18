//! Diagnostic Rules Engine Module
//!
//! Provides compiler-style guided diagnostics for log entries, attaching
//! contextual messages based on configurable conditions.
//!
//! Features:
//! - Error analysis and root cause identification
//! - Solution suggestions and best practices
//! - Documentation links and bug report URLs
//! - Performance tips and security notices
//! - IDE-style formatted output with colors
//!
//! Message Categories:
//! - error_analysis: Root cause identification
//! - solution_suggestion: Fix recommendations
//! - best_practice: Code quality hints
//! - action_required: Required actions
//! - documentation_link: Reference URLs
//! - performance_tip: Optimization hints
//! - security_notice: Security alerts
//!
//! Rule Matching:
//! - Level-based (exact, range, min/max)
//! - Module and function filtering
//! - Message content patterns
//! - Custom predicates

const std = @import("std");
const Level = @import("level.zig").Level;
const Record = @import("record.zig").Record;
const Config = @import("config.zig").Config;
const Constants = @import("constants.zig");
const Utils = @import("utils.zig");

/// Unified Rules System for compiler-style guided diagnostics.
pub const Rules = struct {
    allocator: std.mem.Allocator,
    rules: std.ArrayList(Rule),
    enabled: bool = false,
    mutex: std.Io.Mutex = std.Io.Mutex.init,
    stats: RulesStats = .{},
    config: RulesConfig = .{},

    // Callbacks
    on_rule_matched: ?*const fn (*const Rule, *const Record) void = null,
    on_rule_evaluated: ?*const fn (*const Rule, *const Record, bool) void = null,
    on_messages_attached: ?*const fn (*const Record, usize) void = null,
    on_evaluation_error: ?*const fn ([]const u8) void = null,
    on_before_evaluate: ?*const fn (*const Record) void = null,
    on_after_evaluate: ?*const fn (*const Record, usize) void = null,

    /// Rules engine statistics for monitoring and diagnostics.
    pub const RulesStats = struct {
        rules_evaluated: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        rules_matched: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        messages_emitted: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),
        evaluations_skipped: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),

        /// Get total rules evaluated.
        pub fn getRulesEvaluated(self: *const RulesStats) u64 {
            return Utils.atomicLoadU64(&self.rules_evaluated);
        }

        /// Get total rules matched.
        pub fn getRulesMatched(self: *const RulesStats) u64 {
            return Utils.atomicLoadU64(&self.rules_matched);
        }

        /// Get total messages emitted.
        pub fn getMessagesEmitted(self: *const RulesStats) u64 {
            return Utils.atomicLoadU64(&self.messages_emitted);
        }

        /// Get total evaluations skipped.
        pub fn getEvaluationsSkipped(self: *const RulesStats) u64 {
            return Utils.atomicLoadU64(&self.evaluations_skipped);
        }

        /// Check if any rules have been evaluated.
        pub fn hasEvaluated(self: *const RulesStats) bool {
            return self.getRulesEvaluated() > 0;
        }

        /// Check if any rules have matched.
        pub fn hasMatched(self: *const RulesStats) bool {
            return self.getRulesMatched() > 0;
        }

        /// Check if any messages have been emitted.
        pub fn hasEmitted(self: *const RulesStats) bool {
            return self.getMessagesEmitted() > 0;
        }

        /// Check if any evaluations have been skipped.
        pub fn hasSkipped(self: *const RulesStats) bool {
            return self.getEvaluationsSkipped() > 0;
        }

        /// Calculate match rate (0.0 - 1.0).
        pub fn matchRate(self: *const RulesStats) f64 {
            return Utils.calculateRate(
                self.getRulesMatched(),
                self.getRulesEvaluated(),
            );
        }

        /// Calculate skip rate (0.0 - 1.0).
        pub fn skipRate(self: *const RulesStats) f64 {
            const evaluated = self.getRulesEvaluated();
            const skipped = self.getEvaluationsSkipped();
            return Utils.calculateRate(skipped, evaluated + skipped);
        }

        /// Calculate average messages per match.
        pub fn avgMessagesPerMatch(self: *const RulesStats) f64 {
            return Utils.calculateAverage(
                self.getMessagesEmitted(),
                self.getRulesMatched(),
            );
        }

        /// Calculate efficiency rate (successful / total).
        pub fn efficiencyRate(self: *const RulesStats) f64 {
            return 1.0 - self.skipRate();
        }

        /// Reset all statistics to initial state.
        pub fn reset(self: *RulesStats) void {
            self.rules_evaluated.store(0, .monotonic);
            self.rules_matched.store(0, .monotonic);
            self.messages_emitted.store(0, .monotonic);
            self.evaluations_skipped.store(0, .monotonic);
        }

        /// Alias for getRulesEvaluated
        pub const rulesEvaluated = getRulesEvaluated;
        pub const evaluatedCount = getRulesEvaluated;

        /// Alias for getRulesMatched
        pub const rulesMatched = getRulesMatched;
        pub const matchedCount = getRulesMatched;

        /// Alias for getMessagesEmitted
        pub const messagesEmitted = getMessagesEmitted;
        pub const emittedCount = getMessagesEmitted;

        /// Alias for getEvaluationsSkipped
        pub const evaluationsSkipped = getEvaluationsSkipped;
        pub const skippedCount = getEvaluationsSkipped;

        /// Alias for hasEvaluated
        pub const hasEvaluatedRules = hasEvaluated;

        /// Alias for hasMatched
        pub const matched = hasMatched;

        /// Alias for hasEmitted
        pub const emitted = hasEmitted;

        /// Alias for hasSkipped
        pub const hasSkippedEvaluations = hasSkipped;

        /// Alias for matchRate
        pub const matchPercentage = matchRate;

        /// Alias for skipRate
        pub const skipPercentage = skipRate;

        /// Alias for avgMessagesPerMatch
        pub const avgMessages = avgMessagesPerMatch;

        /// Alias for efficiencyRate
        pub const efficiencyPercentage = efficiencyRate;

        /// Alias for reset
        pub const clear = reset;
        pub const zero = reset;
    };

    /// Message category with professional styling for different diagnostic types.
    pub const MessageCategory = enum {
        error_analysis,
        solution_suggestion,
        best_practice,
        action_required,
        documentation_link,
        bug_report,
        general_information,
        warning_explanation,
        performance_tip,
        security_notice,
        custom,

        pub fn displayName(self: MessageCategory) []const u8 {
            const DN = Constants.MessageCategoryConstants.DisplayNames;
            return switch (self) {
                .error_analysis => DN.error_analysis,
                .solution_suggestion => DN.solution_suggestion,
                .best_practice => DN.best_practice,
                .action_required => DN.action_required,
                .documentation_link => DN.documentation_link,
                .bug_report => DN.bug_report,
                .general_information => DN.general_information,
                .warning_explanation => DN.warning_explanation,
                .performance_tip => DN.performance_tip,
                .security_notice => DN.security_notice,
                .custom => DN.custom,
            };
        }

        /// Returns the default prefix with symbol for this category (Unicode).
        pub fn prefix(self: MessageCategory) []const u8 {
            const P = Constants.MessageCategoryConstants.Prefixes;
            return switch (self) {
                .error_analysis => P.error_analysis,
                .solution_suggestion => P.solution_suggestion,
                .best_practice => P.best_practice,
                .action_required => P.action_required,
                .documentation_link => P.documentation_link,
                .bug_report => P.bug_report,
                .general_information => P.general_information,
                .warning_explanation => P.warning_explanation,
                .performance_tip => P.performance_tip,
                .security_notice => P.security_notice,
                .custom => P.custom,
            };
        }

        /// Returns the ASCII-only prefix (for non-UTF8 terminals).
        pub fn prefixAscii(self: MessageCategory) []const u8 {
            const PA = Constants.MessageCategoryConstants.PrefixesAscii;
            return switch (self) {
                .error_analysis => PA.error_analysis,
                .solution_suggestion => PA.solution_suggestion,
                .best_practice => PA.best_practice,
                .action_required => PA.action_required,
                .documentation_link => PA.documentation_link,
                .bug_report => PA.bug_report,
                .general_information => PA.general_information,
                .warning_explanation => PA.warning_explanation,
                .performance_tip => PA.performance_tip,
                .security_notice => PA.security_notice,
                .custom => PA.custom,
            };
        }

        /// Returns the default ANSI color code for this category.
        pub fn defaultColor(self: MessageCategory) []const u8 {
            return switch (self) {
                .error_analysis => Constants.Colors.BrightFg.red,
                .solution_suggestion => Constants.Colors.BrightFg.cyan,
                .best_practice => Constants.Colors.BrightFg.yellow,
                .action_required => Constants.Colors.BrightFg.red ++ ";1",
                .documentation_link => Constants.Colors.Fg.magenta,
                .bug_report => Constants.Colors.Fg.yellow,
                .general_information => Constants.Colors.Fg.white,
                .warning_explanation => Constants.Colors.Fg.yellow,
                .performance_tip => Constants.Colors.Fg.cyan,
                .security_notice => Constants.Colors.BrightFg.magenta,
                .custom => Constants.Colors.Fg.white,
            };
        }

        // Aliases for convenience
        pub const cause = MessageCategory.error_analysis;
        pub const diagnostic = MessageCategory.error_analysis;
        pub const analysis = MessageCategory.error_analysis;
        pub const fix = MessageCategory.solution_suggestion;
        pub const solution = MessageCategory.solution_suggestion;
        pub const help = MessageCategory.solution_suggestion;
        pub const suggest = MessageCategory.best_practice;
        pub const hint = MessageCategory.best_practice;
        pub const tip = MessageCategory.best_practice;
        pub const action = MessageCategory.action_required;
        pub const todo = MessageCategory.action_required;
        pub const docs = MessageCategory.documentation_link;
        pub const reference = MessageCategory.documentation_link;
        pub const link = MessageCategory.documentation_link;
        pub const report = MessageCategory.bug_report;
        pub const issue = MessageCategory.bug_report;
        pub const note = MessageCategory.general_information;
        pub const info = MessageCategory.general_information;
        pub const caution = MessageCategory.warning_explanation;
        pub const warning = MessageCategory.warning_explanation;
        pub const warn = MessageCategory.warning_explanation;
        pub const perf = MessageCategory.performance_tip;
        pub const performance = MessageCategory.performance_tip;
        pub const security = MessageCategory.security_notice;

        /// Alias for displayName
        pub const name = displayName;

        /// Alias for prefix
        pub const unicodePrefix = prefix;

        /// Alias for prefixAscii
        pub const asciiPrefix = prefixAscii;

        /// Alias for defaultColor
        pub const color = defaultColor;
    };

    /// A single diagnostic message attached to a rule.
    ///
    /// Diagnostic messages provide context for log entries, including
    /// error analysis, solutions, documentation links, and more.
    pub const RuleMessage = struct {
        /// The category/type of this message (error, fix, docs, etc.).
        category: MessageCategory,
        /// Optional title for the message.
        title: ?[]const u8 = null,
        /// The main message content.
        message: []const u8,
        /// Optional URL for documentation or bug reports.
        url: ?[]const u8 = null,
        /// Custom ANSI color code (overrides category default).
        custom_color: ?[]const u8 = null,
        /// Custom prefix string (overrides category default).
        custom_prefix: ?[]const u8 = null,
        /// Whether to use background coloring.
        use_background: bool = false,
        /// ANSI background color code.
        background_color: ?[]const u8 = null,

        /// Returns the ANSI color code for this message.
        pub fn getColor(self: *const RuleMessage) []const u8 {
            return self.custom_color orelse self.category.defaultColor();
        }

        /// Returns the prefix string for this message.
        pub fn getPrefix(self: *const RuleMessage, symbols: Config.RuleSymbols) []const u8 {
            if (self.custom_prefix) |cp| return cp;
            return switch (self.category) {
                .error_analysis => symbols.error_analysis,
                .solution_suggestion => symbols.solution_suggestion,
                .best_practice => symbols.best_practice,
                .action_required => symbols.action_required,
                .documentation_link => symbols.documentation,
                .bug_report => symbols.bug_report,
                .general_information => symbols.general_information,
                .warning_explanation => symbols.warning_explanation,
                .performance_tip => symbols.performance_hint,
                .security_notice => symbols.security_alert,
                .custom => symbols.default,
            };
        }

        // Convenience constructors

        /// Creates an error analysis message (root cause identification).
        pub fn cause(msg: []const u8) RuleMessage {
            return .{ .category = .error_analysis, .message = msg };
        }

        /// Creates a solution suggestion message (fix recommendation).
        pub fn fix(msg: []const u8) RuleMessage {
            return .{ .category = .solution_suggestion, .message = msg };
        }

        /// Creates a best practice suggestion message.
        pub fn suggest(msg: []const u8) RuleMessage {
            return .{ .category = .best_practice, .message = msg };
        }

        /// Creates an action required message.
        pub fn action(msg: []const u8) RuleMessage {
            return .{ .category = .action_required, .message = msg };
        }

        /// Creates a documentation link message.
        pub fn docs(title: []const u8, url: []const u8) RuleMessage {
            return .{ .category = .documentation_link, .title = title, .message = "See documentation", .url = url };
        }

        /// Creates a bug report link message.
        pub fn report(title: []const u8, url: []const u8) RuleMessage {
            return .{ .category = .bug_report, .title = title, .message = "Report issue", .url = url };
        }

        /// Creates a general information note.
        pub fn note(msg: []const u8) RuleMessage {
            return .{ .category = .general_information, .message = msg };
        }

        /// Creates a warning/caution message.
        pub fn caution(msg: []const u8) RuleMessage {
            return .{ .category = .warning_explanation, .message = msg };
        }

        /// Creates a performance tip message.
        pub fn perf(msg: []const u8) RuleMessage {
            return .{ .category = .performance_tip, .message = msg };
        }

        /// Creates a security notice message.
        pub fn security(msg: []const u8) RuleMessage {
            return .{ .category = .security_notice, .message = msg };
        }

        /// Creates a custom category message with custom prefix.
        pub fn custom(custom_prefix: []const u8, msg: []const u8) RuleMessage {
            return .{ .category = .custom, .custom_prefix = custom_prefix, .message = msg };
        }

        pub fn withColor(msg: RuleMessage, color: []const u8) RuleMessage {
            var m = msg;
            m.custom_color = color;
            return m;
        }

        pub fn withUrl(msg: RuleMessage, url: []const u8) RuleMessage {
            var m = msg;
            m.url = url;
            return m;
        }

        pub fn withTitle(msg: RuleMessage, title: []const u8) RuleMessage {
            var m = msg;
            m.title = title;
            return m;
        }

        /// Alias for getColor
        pub const getMessageColor = getColor;

        /// Alias for getPrefix
        pub const prefix = getPrefix;

        /// Alias for withColor
        pub const setColor = withColor;

        /// Alias for withUrl
        pub const setUrl = withUrl;

        /// Alias for withTitle
        pub const setTitle = withTitle;
    };

    /// Level matching specification for rules.
    pub const LevelMatch = union(enum) {
        exact: Level,
        min_priority: u8,
        max_priority: u8,
        priority_range: struct { min: u8, max: u8 },
        custom_name: []const u8,
        any: void,

        pub fn level(lvl: Level) LevelMatch {
            return .{ .exact = lvl };
        }

        pub fn errors() LevelMatch {
            return .{ .min_priority = 40 };
        }

        pub fn warnings() LevelMatch {
            return .{ .min_priority = 30 };
        }

        pub fn all() LevelMatch {
            return .{ .any = {} };
        }

        /// Alias for level
        pub const exactLevel = level;

        /// Alias for errors
        pub const errorLevel = errors;

        /// Alias for warnings
        pub const warningLevel = warnings;

        /// Alias for all
        pub const anyLevel = all;
    };

    /// A complete rule definition.
    pub const Rule = struct {
        id: u32,
        name: ?[]const u8 = null,
        enabled: bool = true,
        once: bool = false,
        fired: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        level_match: ?LevelMatch = null,
        module: ?[]const u8 = null,
        function: ?[]const u8 = null,
        /// Precise substring matching filter. The rule triggers only if the record's message strictly contains this string.
        message_contains: ?[]const u8 = null,
        /// Wildcard pattern matching filter for complex matching semantics (supports simple asterisks, e.g. "auth*failed").
        message_contains_pattern: ?[]const u8 = null,
        /// Regex pattern matching filter for advanced diagnostic checks.
        message_regex: ?[]const u8 = null,
        /// Minimum duration in nanoseconds for timed operation logs.
        min_duration_ns: ?u64 = null,
        /// The sequence of conditional messages or payloads that will be evaluated or executed upon a successful rule match.
        messages: []const RuleMessage,
        /// Execution priority index. Rules with lower numerical values (closer to 0) are evaluated first.
        priority: u8 = 100,
        /// Minimum quiescent interval (in milliseconds) required between successive invocations of this rule, preventing event storms.
        cooldown_ms: u64 = 0,
        /// Atomic timestamp representing the chronological epoch of the most recent rule invocation.
        last_fired_ms: std.atomic.Value(Constants.AtomicUnsigned) = std.atomic.Value(Constants.AtomicUnsigned).init(0),

        pub fn matches(self: *const Rule, record: *const Record) bool {
            if (!self.enabled) return false;
            if (self.once and self.fired.load(.monotonic)) return false;

            if (self.min_duration_ns) |threshold| {
                if (record.duration_ns) |dur| {
                    if (dur < threshold) return false;
                } else {
                    return false;
                }
            }

            if (self.level_match) |lm| {
                const matched = switch (lm) {
                    .exact => |lev| record.level == lev,
                    .min_priority => |min| record.level.priority() >= min,
                    .max_priority => |max| record.level.priority() <= max,
                    .priority_range => |range| record.level.priority() >= range.min and record.level.priority() <= range.max,
                    .custom_name => |name| blk: {
                        if (record.custom_level_name) |cname| {
                            break :blk std.mem.eql(u8, cname, name);
                        }
                        break :blk false;
                    },
                    .any => true,
                };
                if (!matched) return false;
            }

            if (self.module) |mod| {
                if (record.module) |rec_mod| {
                    if (!std.mem.eql(u8, rec_mod, mod)) return false;
                } else {
                    return false;
                }
            }

            if (self.function) |func| {
                if (record.function) |rec_func| {
                    if (!std.mem.eql(u8, rec_func, func)) return false;
                } else {
                    return false;
                }
            }

            if (self.message_contains) |pattern| {
                if (std.mem.indexOf(u8, record.message, pattern) == null) {
                    return false;
                }
            }

            if (self.message_regex) |regex| {
                if (Utils.findRegexPattern(record.message, regex) == null) {
                    return false;
                }
            }

            if (self.cooldown_ms > 0) {
                const now: Constants.AtomicUnsigned = @truncate(@as(u64, @intCast(Utils.currentMillis())));
                const last = self.last_fired_ms.load(.monotonic);
                if (last > 0 and @as(u64, now - last) < self.cooldown_ms) {
                    return false;
                }
            }

            if (self.message_contains_pattern) |pattern| {
                var current_pos: usize = 0;
                var search_start: usize = 0;
                var match_failed = false;

                while (search_start < pattern.len) {
                    var next_star: usize = pattern.len;
                    if (std.mem.indexOf(u8, pattern[search_start..], "*")) |idx| {
                        next_star = search_start + idx;
                    }

                    const part = pattern[search_start..next_star];
                    if (part.len > 0) {
                        if (std.mem.indexOfPos(u8, record.message, current_pos, part)) |idx| {
                            current_pos = idx + part.len;
                        } else {
                            match_failed = true;
                            break;
                        }
                    }
                    search_start = next_star + 1;
                }
                if (match_failed) return false;
            }

            return true;
        }

        pub fn markFired(self: *Rule) void {
            if (self.once) {
                self.fired.store(true, .monotonic);
            }
            if (self.cooldown_ms > 0) {
                self.last_fired_ms.store(@truncate(@as(u64, @intCast(Utils.currentMillis()))), .monotonic);
            }
        }

        pub fn resetFired(self: *Rule) void {
            self.fired.store(false, .monotonic);
        }

        /// Alias for matches
        pub const check = matches;

        /// Alias for markFired
        pub const fire = markFired;

        /// Alias for resetFired
        pub const resetFire = resetFired;
    };

    /// Rules configuration - re-exported from global config for consistency.
    pub const RulesConfig = Config.RulesConfig;

    /// Initialize from global Config's RulesConfig.
    pub fn initFromGlobalConfig(allocator: std.mem.Allocator, global_config: Config) Rules {
        const rules_cfg = global_config.rules;
        return .{
            .allocator = allocator,
            .rules = .empty,
            .enabled = rules_cfg.enabled,
            .config = .{
                .use_unicode = rules_cfg.use_unicode,
                .enable_colors = rules_cfg.enable_colors,
                .show_rule_id = rules_cfg.show_rule_id,
                .indent = rules_cfg.indent,
                .message_prefix = rules_cfg.message_prefix,
                .include_in_json = rules_cfg.include_in_json,
                .max_rules = rules_cfg.max_rules,
                .symbols = rules_cfg.symbols,
            },
        };
    }

    /// Sync configuration from global Config.
    pub fn syncWithGlobalConfig(self: *Rules, global_config: Config) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        const rules_cfg = global_config.rules;
        self.enabled = rules_cfg.enabled;
        self.config.use_unicode = rules_cfg.use_unicode;
        self.config.enable_colors = rules_cfg.enable_colors;
        self.config.show_rule_id = rules_cfg.show_rule_id;
        self.config.indent = rules_cfg.indent;
        self.config.message_prefix = rules_cfg.message_prefix;
        self.config.include_in_json = rules_cfg.include_in_json;
        self.config.max_rules = rules_cfg.max_rules;
        self.config.symbols = rules_cfg.symbols;

        if (self.config.sort_by_severity) {
            self.sortRulesByPriorityLocked();
        }
    }

    fn sortRulesByPriorityLocked(self: *Rules) void {
        std.mem.sort(Rule, self.rules.items, {}, struct {
            fn lessThan(_: void, a: Rule, b: Rule) bool {
                if (a.priority == b.priority) return a.id < b.id;
                return a.priority > b.priority;
            }
        }.lessThan);
    }

    // Initialization
    pub fn init(allocator: std.mem.Allocator) Rules {
        return .{
            .allocator = allocator,
            .rules = .empty,
        };
    }

    /// Alias for init().
    pub const create = init;

    pub fn initWithConfig(allocator: std.mem.Allocator, config: RulesConfig) Rules {
        return .{
            .allocator = allocator,
            .rules = .empty,
            .config = config,
        };
    }

    pub fn deinit(self: *Rules) void {
        self.rules.deinit(self.allocator);
    }

    /// Alias for deinit().
    pub const destroy = deinit;

    // Configuration methods
    pub fn enable(self: *Rules) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.enabled = true;
    }

    pub fn disable(self: *Rules) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.enabled = false;
    }

    pub fn isEnabled(self: *const Rules) bool {
        return self.enabled;
    }

    pub fn configure(self: *Rules, config: RulesConfig) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.config = config;

        if (self.config.sort_by_severity) {
            self.sortRulesByPriorityLocked();
        }
    }

    pub fn setUnicode(self: *Rules, use_unicode: bool) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.config.use_unicode = use_unicode;
    }

    pub fn setColors(self: *Rules, enable_colors: bool) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.config.enable_colors = enable_colors;
    }

    /// Update configuration at runtime.
    pub fn setConfig(self: *Rules, new_config: RulesConfig) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.config = new_config;

        if (self.config.sort_by_severity) {
            self.sortRulesByPriorityLocked();
        }
    }

    /// Get current configuration.
    pub fn getConfig(self: *const Rules) RulesConfig {
        return self.config;
    }

    // Callback setters
    pub fn setRuleMatchedCallback(self: *Rules, callback: *const fn (*const Rule, *const Record) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_rule_matched = callback;
    }

    pub fn setRuleEvaluatedCallback(self: *Rules, callback: *const fn (*const Rule, *const Record, bool) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_rule_evaluated = callback;
    }

    pub fn setMessagesAttachedCallback(self: *Rules, callback: *const fn (*const Record, usize) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_messages_attached = callback;
    }

    pub fn setEvaluationErrorCallback(self: *Rules, callback: *const fn ([]const u8) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_evaluation_error = callback;
    }

    pub fn setBeforeEvaluateCallback(self: *Rules, callback: *const fn (*const Record) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_before_evaluate = callback;
    }

    pub fn setAfterEvaluateCallback(self: *Rules, callback: *const fn (*const Record, usize) void) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.on_after_evaluate = callback;
    }

    // Rule management

    /// Adds a new rule to the engine. Returns error if rule ID already exists.
    ///
    /// Arguments:
    ///     rule: The rule to add.
    ///
    /// Returns:
    ///     error.RuleIdAlreadyExists if a rule with the same ID exists.
    ///     error.TooManyRules if the max rules limit is reached.
    pub fn add(self: *Rules, rule: Rule) !void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (self.rules.items.len >= self.config.max_rules) {
            return error.TooManyRules;
        }

        // Check for duplicate ID
        for (self.rules.items) |existing| {
            if (existing.id == rule.id) {
                return error.RuleIdAlreadyExists;
            }
        }

        try self.rules.append(self.allocator, rule);

        if (self.config.sort_by_severity) {
            self.sortRulesByPriorityLocked();
        }
    }

    /// Adds a rule, updating it if a rule with the same ID already exists.
    /// Use this when you want to allow updates.
    pub fn addOrUpdate(self: *Rules, rule: Rule) !void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (self.rules.items.len >= self.config.max_rules) {
            return error.TooManyRules;
        }

        // Check for existing rule with same ID and update
        for (self.rules.items, 0..) |existing, i| {
            if (existing.id == rule.id) {
                self.rules.items[i] = rule;
                if (self.config.sort_by_severity) {
                    self.sortRulesByPriorityLocked();
                }
                return;
            }
        }

        try self.rules.append(self.allocator, rule);

        if (self.config.sort_by_severity) {
            self.sortRulesByPriorityLocked();
        }
    }

    /// Enables or disables all registered rules.
    /// Returns number of rules updated.
    pub fn setAllEnabled(self: *Rules, enabled: bool) usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        var updated: usize = 0;
        for (self.rules.items) |*rule| {
            if (rule.enabled != enabled) {
                rule.enabled = enabled;
                updated += 1;
            }
        }
        return updated;
    }

    /// Removes all rules matching a given name.
    /// Returns number of removed rules.
    pub fn removeByName(self: *Rules, name: []const u8) usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        var removed: usize = 0;
        var i = self.rules.items.len;
        while (i > 0) {
            i -= 1;
            if (self.rules.items[i].name) |rule_name| {
                if (std.mem.eql(u8, rule_name, name)) {
                    _ = self.rules.orderedRemove(i);
                    removed += 1;
                }
            }
        }

        return removed;
    }

    /// Returns count of enabled rules.
    pub fn enabledRuleCount(self: *Rules) usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        var enabled_total: usize = 0;
        for (self.rules.items) |rule| {
            if (rule.enabled) enabled_total += 1;
        }
        return enabled_total;
    }

    /// Returns count of disabled rules.
    pub fn disabledRuleCount(self: *Rules) usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        var disabled_total: usize = 0;
        for (self.rules.items) |rule| {
            if (!rule.enabled) disabled_total += 1;
        }
        return disabled_total;
    }

    /// Returns the total number of configured rules.
    pub fn totalRuleCount(self: *Rules) usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        return self.rules.items.len;
    }

    /// Returns true when at least one rule is configured.
    pub fn hasRules(self: *Rules) bool {
        return self.totalRuleCount() > 0;
    }

    /// Returns true if at least one rule would match this record.
    /// This does not mutate once-only rule state.
    pub fn wouldMatchAny(self: *Rules, record: *const Record) bool {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (!self.enabled or self.rules.items.len == 0) return false;

        for (self.rules.items) |*rule| {
            if (rule.matches(record)) return true;
        }
        return false;
    }

    /// Returns matching rule IDs for the provided record without firing once-only rules.
    /// Caller owns returned memory.
    pub fn matchingRuleIdsWithAllocator(self: *Rules, record: *const Record, scratch_allocator: ?std.mem.Allocator) ?[]u32 {
        const alloc = scratch_allocator orelse self.allocator;

        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (!self.enabled or self.rules.items.len == 0) return null;

        var ids: std.ArrayList(u32) = .empty;
        errdefer ids.deinit(alloc);
        ids.ensureTotalCapacity(alloc, self.rules.items.len) catch {};

        for (self.rules.items) |*rule| {
            if (rule.matches(record)) {
                ids.append(alloc, rule.id) catch continue;
            }
        }

        if (ids.items.len == 0) return null;
        return ids.toOwnedSlice(alloc) catch null;
    }

    /// Returns matching rule IDs using engine allocator.
    pub fn matchingRuleIds(self: *Rules, record: *const Record) ?[]u32 {
        return self.matchingRuleIdsWithAllocator(record, null);
    }

    /// Returns how many rules would match this record.
    /// This does not mutate once-only rule state.
    pub fn matchingRuleCount(self: *Rules, record: *const Record) usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (!self.enabled or self.rules.items.len == 0) return 0;

        var total_matches: usize = 0;
        for (self.rules.items) |*rule| {
            if (rule.matches(record)) {
                total_matches += 1;
            }
        }
        return total_matches;
    }

    /// Returns the first rule ID that would match this record.
    /// This does not mutate once-only rule state.
    pub fn firstMatchingRuleId(self: *Rules, record: *const Record) ?u32 {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (!self.enabled or self.rules.items.len == 0) return null;

        for (self.rules.items) |*rule| {
            if (rule.matches(record)) return rule.id;
        }
        return null;
    }

    /// Updates a rule priority by ID.
    ///
    /// Returns true when the rule exists and was updated.
    pub fn setRulePriority(self: *Rules, id: u32, priority: u8) bool {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        for (self.rules.items) |*rule| {
            if (rule.id == id) {
                rule.priority = priority;
                if (self.config.sort_by_severity) {
                    self.sortRulesByPriorityLocked();
                }
                return true;
            }
        }

        return false;
    }

    /// Removes all currently disabled rules.
    ///
    /// Returns number of removed rules.
    pub fn removeDisabledRules(self: *Rules) usize {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        var removed: usize = 0;
        var i = self.rules.items.len;
        while (i > 0) {
            i -= 1;
            if (!self.rules.items[i].enabled) {
                _ = self.rules.orderedRemove(i);
                removed += 1;
            }
        }

        return removed;
    }

    /// Sorts rules by descending priority, then ascending rule ID.
    pub fn sortByPriority(self: *Rules) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.sortRulesByPriorityLocked();
    }

    /// Checks if a rule with the given ID exists.
    pub fn hasRule(self: *Rules, id: u32) bool {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        for (self.rules.items) |rule| {
            if (rule.id == id) {
                return true;
            }
        }
        return false;
    }

    pub fn remove(self: *Rules, id: u32) bool {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        for (self.rules.items, 0..) |rule, i| {
            if (rule.id == id) {
                _ = self.rules.orderedRemove(i);
                return true;
            }
        }
        return false;
    }

    pub fn getById(self: *Rules, id: u32) ?*Rule {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        for (self.rules.items) |*rule| {
            if (rule.id == id) {
                return rule;
            }
        }
        return null;
    }

    pub fn enableRule(self: *Rules, id: u32) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        for (self.rules.items) |*rule| {
            if (rule.id == id) {
                rule.enabled = true;
                return;
            }
        }
    }

    pub fn disableRule(self: *Rules, id: u32) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        for (self.rules.items) |*rule| {
            if (rule.id == id) {
                rule.enabled = false;
                return;
            }
        }
    }

    pub fn clear(self: *Rules) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());
        self.rules.clearRetainingCapacity();
    }

    pub fn count(self: *const Rules) usize {
        return self.rules.items.len;
    }

    pub fn list(self: *const Rules) !void {
        const stdout = std.debug;

        if (self.rules.items.len == 0) {
            stdout.print("   No rules defined\n", .{});
            return;
        }

        for (self.rules.items) |rule| {
            stdout.print("   Rule ID: {}", .{rule.id});

            if (rule.name) |name| {
                stdout.print(" ({s})", .{name});
            }

            stdout.print(", enabled: {}", .{rule.enabled});

            if (rule.level_match) |lm| {
                stdout.print(", level: ", .{});
                switch (lm) {
                    .exact => |lev| stdout.print("{s}", .{lev.asString()}),
                    .min_priority => |min| stdout.print(">={}", .{min}),
                    .max_priority => |max| stdout.print("<={}", .{max}),
                    .priority_range => |range| stdout.print("{}-{}", .{ range.min, range.max }),
                    .custom_name => |name| stdout.print("custom:{s}", .{name}),
                    .any => stdout.print("any", .{}),
                }
            }

            stdout.print(", messages: {}\n", .{rule.messages.len});
        }
    }

    pub fn resetOnceFired(self: *Rules) void {
        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        for (self.rules.items) |*rule| {
            rule.resetFired();
        }
    }

    // Evaluation
    pub fn evaluate(self: *Rules, record: *const Record) ?[]const RuleMessage {
        return self.evaluateWithAllocator(record, null);
    }

    /// Evaluates rules against a record using an optional scratch allocator.
    /// If scratch_allocator is provided, it will be used for temporary allocations.
    /// This is useful for arena allocators that batch-free memory.
    pub fn evaluateWithAllocator(self: *Rules, record: *const Record, scratch_allocator: ?std.mem.Allocator) ?[]const RuleMessage {
        const alloc = scratch_allocator orelse self.allocator;

        if (!self.enabled) {
            _ = self.stats.evaluations_skipped.fetchAdd(1, .monotonic);
            return null;
        }

        self.mutex.lockUncancelable(Utils.io());
        defer self.mutex.unlock(Utils.io());

        if (self.rules.items.len == 0) return null;

        if (self.on_before_evaluate) |cb| {
            cb(record);
        }

        _ = self.stats.rules_evaluated.fetchAdd(1, .monotonic);

        var matched_messages: std.ArrayList(RuleMessage) = .empty;
        errdefer matched_messages.deinit(alloc);

        var matched_count: usize = 0;

        for (self.rules.items) |*rule| {
            const matched = rule.matches(record);

            if (self.on_rule_evaluated) |cb| {
                cb(rule, record, matched);
            }

            if (matched) {
                _ = self.stats.rules_matched.fetchAdd(1, .monotonic);
                matched_count += 1;

                if (self.on_rule_matched) |cb| {
                    cb(rule, record);
                }

                var emitted_for_rule: usize = 0;
                for (rule.messages) |msg| {
                    if (emitted_for_rule >= self.config.max_messages_per_rule) break;
                    matched_messages.append(alloc, msg) catch continue;
                    emitted_for_rule += 1;
                    _ = self.stats.messages_emitted.fetchAdd(1, .monotonic);
                }

                rule.markFired();
            }
        }

        if (self.on_after_evaluate) |cb| {
            cb(record, matched_count);
        }

        if (matched_messages.items.len == 0) {
            matched_messages.deinit(alloc);
            return null;
        }

        const result = matched_messages.toOwnedSlice(alloc) catch null;
        if (result) |msgs| {
            if (self.on_messages_attached) |cb| {
                cb(record, msgs.len);
            }
        }
        return result;
    }

    // Formatting
    pub fn formatMessages(self: *Rules, messages: []const RuleMessage, writer: anytype, use_color: bool) !void {
        const enable_colors = use_color and self.config.enable_colors;

        for (messages) |msg| {
            try writer.writeAll("\n");
            try writer.writeAll(self.config.indent);

            if (enable_colors) {
                if (msg.use_background and msg.background_color != null) {
                    try writer.writeAll("\x1b[");
                    try writer.writeAll(msg.getColor());
                    try writer.writeByte(';');
                    try writer.writeAll(msg.background_color.?);
                    try writer.writeByte('m');
                } else {
                    try writer.writeAll("\x1b[");
                    try writer.writeAll(msg.getColor());
                    try writer.writeByte('m');
                }
            }

            try writer.writeAll(msg.getPrefix(self.config.symbols));
            try writer.writeAll(" ");

            if (msg.title) |title| {
                if (enable_colors) try writer.writeAll("\x1b[1m");
                try writer.writeAll(title);
                try writer.writeAll(": ");
                if (enable_colors) {
                    try writer.writeAll("\x1b[0m\x1b[");
                    try writer.writeAll(msg.getColor());
                    try writer.writeByte('m');
                }
            }

            try writer.writeAll(msg.message);

            if (msg.url) |url| {
                try writer.writeAll(" (");
                if (enable_colors) try writer.writeAll("\x1b[4m");
                try writer.writeAll(url);
                if (enable_colors) {
                    try writer.writeAll("\x1b[0m\x1b[");
                    try writer.writeAll(msg.getColor());
                    try writer.writeByte('m');
                }
                try writer.writeAll(")");
            }

            if (enable_colors) {
                try writer.writeAll("\x1b[0m");
            }
        }
    }

    pub fn formatMessagesJson(self: *Rules, messages: []const RuleMessage, writer: anytype, pretty: bool) !void {
        _ = self;
        const indent = if (pretty) "    " else "";
        const newline = if (pretty) "\n" else "";
        const sep = if (pretty) ": " else ":";

        try writer.writeAll("[");
        try writer.writeAll(newline);

        for (messages, 0..) |msg, i| {
            try writer.writeAll(indent);
            try writer.writeByte('{');
            try writer.writeAll(newline);

            try writer.writeAll(indent);
            try writer.writeAll(indent);
            try writer.writeAll("\"category\"");
            try writer.writeAll(sep);
            try writer.writeByte('"');
            try writer.writeAll(@tagName(msg.category));
            try writer.writeAll("\"");

            if (msg.title) |title| {
                try writer.writeAll(",");
                try writer.writeAll(newline);
                try writer.writeAll(indent);
                try writer.writeAll(indent);
                try writer.writeAll("\"title\"");
                try writer.writeAll(sep);
                try writer.writeByte('"');
                try escapeJsonString(writer, title);
                try writer.writeAll("\"");
            }

            try writer.writeAll(",");
            try writer.writeAll(newline);
            try writer.writeAll(indent);
            try writer.writeAll(indent);
            try writer.writeAll("\"message\"");
            try writer.writeAll(sep);
            try writer.writeByte('"');
            try escapeJsonString(writer, msg.message);
            try writer.writeAll("\"");

            if (msg.url) |url| {
                try writer.writeAll(",");
                try writer.writeAll(newline);
                try writer.writeAll(indent);
                try writer.writeAll(indent);
                try writer.writeAll("\"url\"");
                try writer.writeAll(sep);
                try writer.writeByte('"');
                try escapeJsonString(writer, url);
                try writer.writeAll("\"");
            }

            try writer.writeAll(newline);
            try writer.writeAll(indent);
            try writer.writeByte('}');

            if (i + 1 < messages.len) {
                try writer.writeAll(",");
            }
            try writer.writeAll(newline);
        }

        try writer.writeAll("]");
    }

    /// Escapes a JSON string. Delegates to the shared utility in utils.zig.
    const escapeJsonString = Utils.escapeJsonString;

    // Statistics
    pub fn getStats(self: *const Rules) RulesStats {
        return self.stats;
    }

    pub fn resetStats(self: *Rules) void {
        self.stats.reset();
    }

    // Aliases
    pub const on = enable;
    pub const off = disable;
    pub const activate = enable;
    pub const deactivate = disable;
    pub const start = enable;
    pub const stop = disable;
    pub const addRule = add;
    pub const removeRule = remove;
    pub const deleteRule = remove;
    pub const delete = remove;
    pub const activateRule = enableRule;
    pub const deactivateRule = disableRule;

    /// Alias for setAllEnabled
    pub const setEnabledAll = setAllEnabled;

    /// Alias for removeByName
    pub const removeNamed = removeByName;

    /// Alias for enabledRuleCount
    pub const enabledCount = enabledRuleCount;

    /// Alias for disabledRuleCount
    pub const disabledCount = disabledRuleCount;

    /// Alias for wouldMatchAny
    pub const hasMatch = wouldMatchAny;

    /// Alias for matchingRuleIds
    pub const previewRuleIds = matchingRuleIds;

    /// Alias for matchingRuleCount
    pub const previewRuleCount = matchingRuleCount;
    pub const matchCount = matchingRuleCount;

    /// Alias for firstMatchingRuleId
    pub const previewFirstRuleId = firstMatchingRuleId;
    pub const firstMatchId = firstMatchingRuleId;

    /// Alias for matchingRuleIdsWithAllocator
    pub const previewRuleIdsWithAllocator = matchingRuleIdsWithAllocator;

    /// Alias for sortByPriority
    pub const sortRules = sortByPriority;

    /// Alias for setRulePriority
    pub const updatePriority = setRulePriority;

    /// Alias for removeDisabledRules
    pub const pruneDisabled = removeDisabledRules;
    pub const removeInactive = removeDisabledRules;

    /// Alias for initFromGlobalConfig
    pub const createFromGlobalConfig = initFromGlobalConfig;

    /// Alias for syncWithGlobalConfig
    pub const syncWithGlobal = syncWithGlobalConfig;

    /// Alias for initWithConfig
    pub const createWithConfig = initWithConfig;

    /// Alias for isEnabled
    pub const active = isEnabled;

    /// Alias for configure
    pub const setConfiguration = configure;

    /// Alias for setUnicode
    pub const unicode = setUnicode;

    /// Alias for setColors
    pub const colors = setColors;

    /// Alias for setConfig
    pub const configuration = setConfig;

    /// Alias for getConfig
    pub const getConfiguration = getConfig;

    /// Alias for setRuleMatchedCallback
    pub const onRuleMatched = setRuleMatchedCallback;

    /// Alias for setRuleEvaluatedCallback
    pub const onRuleEvaluated = setRuleEvaluatedCallback;

    /// Alias for setMessagesAttachedCallback
    pub const onMessagesAttached = setMessagesAttachedCallback;

    /// Alias for setEvaluationErrorCallback
    pub const onEvaluationError = setEvaluationErrorCallback;

    /// Alias for setBeforeEvaluateCallback
    pub const onBeforeEvaluate = setBeforeEvaluateCallback;

    /// Alias for setAfterEvaluateCallback
    pub const onAfterEvaluate = setAfterEvaluateCallback;

    /// Alias for addOrUpdate
    pub const upsert = addOrUpdate;

    /// Alias for hasRule
    pub const containsRule = hasRule;

    /// Alias for getById
    pub const getRule = getById;

    /// Alias for clear
    pub const clearAll = clear;

    /// Alias for count
    pub const ruleCount = count;

    /// Alias for resetOnceFired
    pub const resetOnce = resetOnceFired;

    /// Alias for evaluateWithAllocator
    pub const evaluateWithAlloc = evaluateWithAllocator;

    /// Alias for formatMessages
    pub const format = formatMessages;

    /// Alias for formatMessagesJson
    pub const formatJson = formatMessagesJson;

    /// Alias for getStats
    pub const statistics = getStats;

    /// Alias for resetStats
    pub const resetStatistics = resetStats;

    pub const Error = error{
        TooManyRules,
        OutOfMemory,
    };
};

/// Convenience builders for creating rule messages.
pub const RuleMessageBuilder = struct {
    pub fn cause(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.cause(msg);
    }

    pub fn fix(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.fix(msg);
    }

    pub fn suggest(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.suggest(msg);
    }

    pub fn action(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.action(msg);
    }

    pub fn docs(title: []const u8, url: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.docs(title, url);
    }

    pub fn report(title: []const u8, url: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.report(title, url);
    }

    pub fn note(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.note(msg);
    }

    pub fn caution(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.caution(msg);
    }

    pub fn perf(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.perf(msg);
    }

    pub fn security(msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.security(msg);
    }

    pub fn custom(prefix_str: []const u8, msg: []const u8) Rules.RuleMessage {
        return Rules.RuleMessage.custom(prefix_str, msg);
    }
};

/// Convenience builders for level matching.
pub const LevelMatchBuilder = struct {
    pub fn exact(lev: Level) Rules.LevelMatch {
        return .{ .exact = lev };
    }

    pub fn errors() Rules.LevelMatch {
        return Rules.LevelMatch.errors();
    }

    pub fn warnings() Rules.LevelMatch {
        return Rules.LevelMatch.warnings();
    }

    pub fn all() Rules.LevelMatch {
        return Rules.LevelMatch.all();
    }

    pub fn minPriority(min: u8) Rules.LevelMatch {
        return .{ .min_priority = min };
    }

    pub fn maxPriority(max: u8) Rules.LevelMatch {
        return .{ .max_priority = max };
    }

    pub fn range(min: u8, max: u8) Rules.LevelMatch {
        return .{ .priority_range = .{ .min = min, .max = max } };
    }

    pub fn customLevel(name: []const u8) Rules.LevelMatch {
        return .{ .custom_name = name };
    }

    pub const err = exact;
    pub const warn = warnings;
    pub const info = exact;
};

// Tests
test "rules basic" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    try std.testing.expect(!rules.enabled);
    try std.testing.expectEqual(@as(usize, 0), rules.count());
}

test "rules add and evaluate" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test diagnostic" },
        .{ .category = .solution_suggestion, .message = "Test help" },
    };

    try rules.add(.{
        .id = 0,
        .level_match = .{ .exact = .err },
        .messages = &messages,
    });

    var record = Record.init(std.testing.allocator, .err, "Test error");
    defer record.deinit();

    const result = rules.evaluate(&record);
    try std.testing.expect(result != null);
    if (result) |msgs| {
        defer std.testing.allocator.free(msgs);
        try std.testing.expectEqual(@as(usize, 2), msgs.len);
    }
}

test "rules once firing" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .general_information, .message = "This should fire once" },
    };

    try rules.add(.{
        .id = 0,
        .once = true,
        .level_match = .{ .exact = .info },
        .messages = &messages,
    });

    var record = Record.init(std.testing.allocator, .info, "Test");
    defer record.deinit();

    const result1 = rules.evaluate(&record);
    try std.testing.expect(result1 != null);
    if (result1) |msgs| {
        defer std.testing.allocator.free(msgs);
    }

    const result2 = rules.evaluate(&record);
    try std.testing.expect(result2 == null);
}

test "rules remove" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test" },
    };

    try rules.add(.{ .id = 1, .messages = &messages });
    try rules.add(.{ .id = 2, .messages = &messages });
    try rules.add(.{ .id = 3, .messages = &messages });

    try std.testing.expectEqual(@as(usize, 3), rules.count());

    const removed = rules.remove(2);
    try std.testing.expect(removed);
    try std.testing.expectEqual(@as(usize, 2), rules.count());

    const not_removed = rules.remove(999);
    try std.testing.expect(!not_removed);
}

test "rules enable disable" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    rules.enable();
    try std.testing.expect(rules.isEnabled());

    rules.disable();
    try std.testing.expect(!rules.isEnabled());
}

test "rules clear" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test" },
    };

    try rules.add(.{ .id = 1, .messages = &messages });
    try rules.add(.{ .id = 2, .messages = &messages });

    try std.testing.expectEqual(@as(usize, 2), rules.count());

    rules.clear();
    try std.testing.expectEqual(@as(usize, 0), rules.count());
}

test "rules format messages" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test message" },
    };

    var buf = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer buf.deinit();

    try rules.formatMessages(&messages, &buf.writer, false);

    try std.testing.expect(buf.written().len > 0);
    try std.testing.expect(std.mem.indexOf(u8, buf.written(), "Test message") != null);
}

test "rules message builders" {
    const msg1 = Rules.RuleMessage.cause("Error occurred");
    try std.testing.expectEqual(Rules.MessageCategory.error_analysis, msg1.category);

    const msg2 = Rules.RuleMessage.fix("Apply this fix");
    try std.testing.expectEqual(Rules.MessageCategory.solution_suggestion, msg2.category);

    const msg3 = Rules.RuleMessage.docs("API Docs", "https://example.com");
    try std.testing.expect(msg3.url != null);
}

test "rules statistics" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test" },
    };

    try rules.add(.{
        .id = 1,
        .level_match = .{ .exact = .err },
        .messages = &messages,
    });

    var record = Record.init(std.testing.allocator, .err, "Test");
    defer record.deinit();

    const result = rules.evaluate(&record);
    if (result) |msgs| {
        defer std.testing.allocator.free(msgs);
    }

    const stats = rules.getStats();
    try std.testing.expect(stats.rules_evaluated.load(.monotonic) > 0);
    try std.testing.expect(stats.rules_matched.load(.monotonic) > 0);
}

test "rules count helpers" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    try std.testing.expect(!rules.hasRules());

    const messages = [_]Rules.RuleMessage{
        .{ .category = .general_information, .message = "count helper" },
    };

    try rules.add(.{
        .id = 11,
        .level_match = .{ .any = {} },
        .messages = &messages,
    });

    try std.testing.expectEqual(@as(usize, 1), rules.totalRuleCount());
    try std.testing.expect(rules.hasRules());
}

test "rules json format" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test error" },
        .{ .category = .solution_suggestion, .message = "Fix it", .url = "https://example.com" },
    };

    var buf = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer buf.deinit();

    try rules.formatMessagesJson(&messages, &buf.writer, false);

    try std.testing.expect(buf.written().len > 0);
    try std.testing.expect(std.mem.indexOf(u8, buf.written(), "error_analysis") != null);
    try std.testing.expect(std.mem.indexOf(u8, buf.written(), "solution_suggestion") != null);
}

test "rules duplicate id detection" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test" },
    };

    // Add first rule
    try rules.add(.{ .id = 1, .messages = &messages });
    try std.testing.expectEqual(@as(usize, 1), rules.count());

    // Try to add duplicate - should fail
    const result = rules.add(.{ .id = 1, .messages = &messages });
    try std.testing.expectError(error.RuleIdAlreadyExists, result);
    try std.testing.expectEqual(@as(usize, 1), rules.count());

    // Add different ID - should work
    try rules.add(.{ .id = 2, .messages = &messages });
    try std.testing.expectEqual(@as(usize, 2), rules.count());

    // Check hasRule
    try std.testing.expect(rules.hasRule(1));
    try std.testing.expect(rules.hasRule(2));
    try std.testing.expect(!rules.hasRule(3));
}

test "rules addOrUpdate" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages1 = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Original" },
    };

    const messages2 = [_]Rules.RuleMessage{
        .{ .category = .solution_suggestion, .message = "Updated" },
    };

    // Add first rule
    try rules.addOrUpdate(.{ .id = 1, .messages = &messages1 });
    try std.testing.expectEqual(@as(usize, 1), rules.count());

    // Update same ID - should update, not add
    try rules.addOrUpdate(.{ .id = 1, .messages = &messages2 });
    try std.testing.expectEqual(@as(usize, 1), rules.count());

    // Verify the rule was updated
    if (rules.getById(1)) |rule| {
        try std.testing.expectEqual(Rules.MessageCategory.solution_suggestion, rule.messages[0].category);
    }
}

test "rules config presets" {
    // Test development preset
    const dev = Rules.RulesConfig.development();
    try std.testing.expect(dev.enabled);
    try std.testing.expect(dev.use_unicode);
    try std.testing.expect(dev.enable_colors);
    try std.testing.expect(dev.show_rule_id);
    try std.testing.expect(dev.verbose);

    // Test production preset
    const prod = Rules.RulesConfig.production();
    try std.testing.expect(prod.enabled);
    try std.testing.expect(!prod.use_unicode);
    try std.testing.expect(!prod.enable_colors);
    try std.testing.expect(!prod.show_rule_id);
    try std.testing.expect(!prod.verbose);

    // Test ASCII preset
    const ascii = Rules.RulesConfig.ascii();
    try std.testing.expect(ascii.enabled);
    try std.testing.expect(!ascii.use_unicode);
    try std.testing.expect(ascii.enable_colors);

    // Test disabled preset
    const disabled = Rules.RulesConfig.disabled();
    try std.testing.expect(!disabled.enabled);

    // Test silent preset
    const silent = Rules.RulesConfig.silent();
    try std.testing.expect(silent.enabled);
    try std.testing.expect(!silent.console_output);
    try std.testing.expect(!silent.file_output);

    // Test console-only preset
    const console_only = Rules.RulesConfig.consoleOnly();
    try std.testing.expect(console_only.enabled);
    try std.testing.expect(console_only.console_output);
    try std.testing.expect(!console_only.file_output);

    // Test file-only preset
    const file_only = Rules.RulesConfig.fileOnly();
    try std.testing.expect(file_only.enabled);
    try std.testing.expect(!file_only.console_output);
    try std.testing.expect(file_only.file_output);
}

test "rules config advanced fields" {
    // Test default values
    const default_config = Rules.RulesConfig{};
    try std.testing.expectEqual(false, default_config.enabled);
    try std.testing.expectEqual(true, default_config.client_rules_enabled);
    try std.testing.expectEqual(true, default_config.builtin_rules_enabled);
    try std.testing.expectEqual(true, default_config.use_unicode);
    try std.testing.expectEqual(true, default_config.enable_colors);
    try std.testing.expectEqual(false, default_config.show_rule_id);
    try std.testing.expectEqual(false, default_config.include_rule_id_prefix);
    try std.testing.expectEqual(true, default_config.include_in_json);
    try std.testing.expectEqual(Constants.RulesConstants.default_max_rules, default_config.max_rules);
    try std.testing.expectEqual(Constants.RulesConstants.default_max_messages, default_config.max_messages_per_rule);
    try std.testing.expectEqual(true, default_config.console_output);
    try std.testing.expectEqual(true, default_config.file_output);
    try std.testing.expectEqual(false, default_config.verbose);
    try std.testing.expectEqual(false, default_config.sort_by_severity);
}

test "rules initWithConfig" {
    const config = Rules.RulesConfig.development();
    var rules = Rules.initWithConfig(std.testing.allocator, config);
    defer rules.deinit();

    // Verify config was applied
    try std.testing.expect(rules.config.use_unicode);
    try std.testing.expect(rules.config.enable_colors);
    try std.testing.expect(rules.config.show_rule_id);
    try std.testing.expect(rules.config.verbose);
}

test "rules setConfig and getConfig" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    // Get initial config
    const initial = rules.getConfig();
    try std.testing.expect(initial.use_unicode); // default is true

    // Set new config
    var new_config = Rules.RulesConfig{};
    new_config.use_unicode = false;
    new_config.enable_colors = false;
    new_config.verbose = true;
    rules.setConfig(new_config);

    // Verify config was updated
    const updated = rules.getConfig();
    try std.testing.expect(!updated.use_unicode);
    try std.testing.expect(!updated.enable_colors);
    try std.testing.expect(updated.verbose);
}

test "rules message category prefixes" {
    // Unicode prefixes
    try std.testing.expect(std.mem.indexOf(u8, Rules.MessageCategory.error_analysis.prefix(), "cause") != null);
    try std.testing.expect(std.mem.indexOf(u8, Rules.MessageCategory.solution_suggestion.prefix(), "fix") != null);
    try std.testing.expect(std.mem.indexOf(u8, Rules.MessageCategory.best_practice.prefix(), "suggest") != null);
    try std.testing.expect(std.mem.indexOf(u8, Rules.MessageCategory.documentation_link.prefix(), "docs") != null);

    // ASCII prefixes (lowercase)
    try std.testing.expect(std.mem.indexOf(u8, Rules.MessageCategory.error_analysis.prefixAscii(), "cause") != null);
    try std.testing.expect(std.mem.indexOf(u8, Rules.MessageCategory.solution_suggestion.prefixAscii(), "fix") != null);
}

test "rules message category colors" {
    // Test default colors exist
    try std.testing.expect(Rules.MessageCategory.error_analysis.defaultColor().len > 0);
    try std.testing.expect(Rules.MessageCategory.solution_suggestion.defaultColor().len > 0);
    try std.testing.expect(Rules.MessageCategory.security_notice.defaultColor().len > 0);
}

test "rules message all builders" {
    // Test all message builders
    const cause = Rules.RuleMessage.cause("cause message");
    try std.testing.expectEqual(Rules.MessageCategory.error_analysis, cause.category);

    const fix = Rules.RuleMessage.fix("fix message");
    try std.testing.expectEqual(Rules.MessageCategory.solution_suggestion, fix.category);

    const suggest = Rules.RuleMessage.suggest("suggest message");
    try std.testing.expectEqual(Rules.MessageCategory.best_practice, suggest.category);

    const action = Rules.RuleMessage.action("action message");
    try std.testing.expectEqual(Rules.MessageCategory.action_required, action.category);

    const note = Rules.RuleMessage.note("note message");
    try std.testing.expectEqual(Rules.MessageCategory.general_information, note.category);

    const caution = Rules.RuleMessage.caution("caution message");
    try std.testing.expectEqual(Rules.MessageCategory.warning_explanation, caution.category);

    const perf = Rules.RuleMessage.perf("perf message");
    try std.testing.expectEqual(Rules.MessageCategory.performance_tip, perf.category);

    const security = Rules.RuleMessage.security("security message");
    try std.testing.expectEqual(Rules.MessageCategory.security_notice, security.category);

    const docs = Rules.RuleMessage.docs("Title", "https://example.com");
    try std.testing.expectEqual(Rules.MessageCategory.documentation_link, docs.category);
    try std.testing.expect(docs.url != null);
    try std.testing.expect(docs.title != null);

    const report = Rules.RuleMessage.report("Bug Report", "https://github.com/example/issues");
    try std.testing.expectEqual(Rules.MessageCategory.bug_report, report.category);
    try std.testing.expect(report.url != null);
}

test "rules level match builders" {
    // Test level match builders
    const exact = Rules.LevelMatch.level(.err);
    try std.testing.expectEqual(Level.err, exact.exact);

    const errors = Rules.LevelMatch.errors();
    try std.testing.expectEqual(@as(u8, 40), errors.min_priority);

    const warnings = Rules.LevelMatch.warnings();
    try std.testing.expectEqual(@as(u8, 30), warnings.min_priority);

    const all = Rules.LevelMatch.all();
    _ = all.any; // Just check it compiles
}

test "rules once-firing behavior" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();
    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test" },
    };

    try rules.add(.{
        .id = 1,
        .once = true,
        .level_match = .{ .exact = .err },
        .messages = &messages,
    });

    var record = Record.init(std.testing.allocator, .err, "Test");
    defer record.deinit();

    // First evaluation should match
    const result1 = rules.evaluate(&record);
    try std.testing.expect(result1 != null);
    if (result1) |msgs| std.testing.allocator.free(msgs);

    // Second evaluation should not match (once = true)
    const result2 = rules.evaluate(&record);
    try std.testing.expect(result2 == null);

    // Reset once-fired status
    rules.resetOnceFired();

    // Should match again after reset
    const result3 = rules.evaluate(&record);
    try std.testing.expect(result3 != null);
    if (result3) |msgs| std.testing.allocator.free(msgs);
}

test "rules formatting with config" {
    var rules = Rules.initWithConfig(std.testing.allocator, Rules.RulesConfig.development());
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Error occurred" },
        .{ .category = .solution_suggestion, .message = "Try this fix" },
    };

    var buf = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer buf.deinit();

    // Test with colors enabled
    try rules.formatMessages(&messages, &buf.writer, true);
    try std.testing.expect(buf.written().len > 0);
    try std.testing.expect(std.mem.indexOf(u8, buf.written(), "Error occurred") != null);
    try std.testing.expect(std.mem.indexOf(u8, buf.written(), "Try this fix") != null);
}

test "rules stats reset" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();
    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "Test" },
    };

    try rules.add(.{
        .id = 1,
        .level_match = .{ .exact = .err },
        .messages = &messages,
    });

    var record = Record.init(std.testing.allocator, .err, "Test");
    defer record.deinit();

    // Evaluate to generate stats
    const result = rules.evaluate(&record);
    if (result) |msgs| std.testing.allocator.free(msgs);

    // Verify stats were updated
    var stats = rules.getStats();
    try std.testing.expect(stats.rules_evaluated.load(.monotonic) > 0);

    // Reset stats
    rules.resetStats();

    // Verify stats were reset
    stats = rules.getStats();
    try std.testing.expectEqual(@as(Constants.AtomicUnsigned, 0), stats.rules_evaluated.load(.monotonic));
    try std.testing.expectEqual(@as(Constants.AtomicUnsigned, 0), stats.rules_matched.load(.monotonic));
}

test "rules enable disable all and counts" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "msg" },
    };

    try rules.add(.{ .id = 1, .messages = &messages });
    try rules.add(.{ .id = 2, .messages = &messages, .enabled = false });
    try rules.add(.{ .id = 3, .messages = &messages });

    try std.testing.expectEqual(@as(usize, 2), rules.enabledRuleCount());
    try std.testing.expectEqual(@as(usize, 1), rules.disabledRuleCount());

    const changed = rules.setAllEnabled(false);
    try std.testing.expectEqual(@as(usize, 2), changed);
    try std.testing.expectEqual(@as(usize, 0), rules.enabledRuleCount());
    try std.testing.expectEqual(@as(usize, 3), rules.disabledRuleCount());
}

test "rules preview ids and once rule non-destructive" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();
    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .general_information, .message = "once" },
    };

    try rules.add(.{
        .id = 11,
        .once = true,
        .level_match = .{ .exact = .info },
        .messages = &messages,
    });

    var record = Record.init(std.testing.allocator, .info, "hello");
    defer record.deinit();

    const preview = rules.matchingRuleIds(&record);
    try std.testing.expect(preview != null);
    if (preview) |ids| {
        defer std.testing.allocator.free(ids);
        try std.testing.expectEqual(@as(usize, 1), ids.len);
        try std.testing.expectEqual(@as(u32, 11), ids[0]);
    }

    // Rule should still fire once after preview.
    const first_eval = rules.evaluate(&record);
    try std.testing.expect(first_eval != null);
    if (first_eval) |msgs| std.testing.allocator.free(msgs);

    const second_eval = rules.evaluate(&record);
    try std.testing.expect(second_eval == null);
}

test "rules max messages per rule is enforced" {
    var cfg = Rules.RulesConfig.development();
    cfg.max_messages_per_rule = 2;

    var rules = Rules.initWithConfig(std.testing.allocator, cfg);
    defer rules.deinit();
    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "m1" },
        .{ .category = .solution_suggestion, .message = "m2" },
        .{ .category = .best_practice, .message = "m3" },
    };

    try rules.add(.{
        .id = 21,
        .level_match = .{ .exact = .err },
        .messages = &messages,
    });

    var record = Record.init(std.testing.allocator, .err, "boom");
    defer record.deinit();

    const result = rules.evaluate(&record);
    try std.testing.expect(result != null);
    if (result) |msgs| {
        defer std.testing.allocator.free(msgs);
        try std.testing.expectEqual(@as(usize, 2), msgs.len);
    }
}

test "rules sorting by priority via config" {
    var cfg = Rules.RulesConfig.development();
    cfg.sort_by_severity = true;

    var rules = Rules.initWithConfig(std.testing.allocator, cfg);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .general_information, .message = "m" },
    };

    try rules.add(.{ .id = 100, .priority = 10, .messages = &messages });
    try rules.add(.{ .id = 200, .priority = 90, .messages = &messages });
    try rules.add(.{ .id = 300, .priority = 50, .messages = &messages });

    const list_ref = rules.rules.items;
    try std.testing.expectEqual(@as(u32, 200), list_ref[0].id);
    try std.testing.expectEqual(@as(u32, 300), list_ref[1].id);
    try std.testing.expectEqual(@as(u32, 100), list_ref[2].id);
}

test "rules matching count first match and priority update" {
    var cfg = Rules.RulesConfig.development();
    cfg.sort_by_severity = true;

    var rules = Rules.initWithConfig(std.testing.allocator, cfg);
    defer rules.deinit();
    rules.enable();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .general_information, .message = "m" },
    };

    try rules.add(.{ .id = 1, .priority = 10, .level_match = .{ .exact = .err }, .message_contains = "db", .messages = &messages });
    try rules.add(.{ .id = 2, .priority = 20, .level_match = .{ .exact = .err }, .message_contains = "db", .messages = &messages });
    try rules.add(.{ .id = 3, .priority = 5, .level_match = .{ .exact = .warning }, .messages = &messages });

    var record = Record.init(std.testing.allocator, .err, "db timeout");
    defer record.deinit();

    try std.testing.expectEqual(@as(usize, 2), rules.matchingRuleCount(&record));
    try std.testing.expectEqual(@as(?u32, 2), rules.firstMatchingRuleId(&record));

    try std.testing.expect(rules.setRulePriority(1, 99));
    try std.testing.expectEqual(@as(?u32, 1), rules.firstMatchingRuleId(&record));
    try std.testing.expect(!rules.setRulePriority(999, 1));
}

test "rules remove disabled rules helper" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();

    const messages = [_]Rules.RuleMessage{
        .{ .category = .general_information, .message = "m" },
    };

    try rules.add(.{ .id = 10, .enabled = true, .messages = &messages });
    try rules.add(.{ .id = 11, .enabled = false, .messages = &messages });
    try rules.add(.{ .id = 12, .enabled = false, .messages = &messages });

    const removed = rules.removeDisabledRules();
    try std.testing.expectEqual(@as(usize, 2), removed);
    try std.testing.expectEqual(@as(usize, 1), rules.count());
    try std.testing.expect(rules.hasRule(10));
}

test "rules concurrent stress loop" {
    var rules = Rules.init(std.testing.allocator);
    defer rules.deinit();
    rules.enable();

    var cfg = rules.getConfig();
    cfg.max_messages_per_rule = 2;
    cfg.sort_by_severity = true;
    rules.configure(cfg);

    const db_messages = [_]Rules.RuleMessage{
        .{ .category = .error_analysis, .message = "database timeout detected" },
        .{ .category = .solution_suggestion, .message = "retry query with backoff" },
    };
    const cache_messages = [_]Rules.RuleMessage{
        .{ .category = .performance_tip, .message = "cache miss path" },
        .{ .category = .best_practice, .message = "warm critical cache keys" },
    };
    const generic_messages = [_]Rules.RuleMessage{
        .{ .category = .general_information, .message = "generic rule" },
    };

    for (0..24) |i| {
        const idx_u32: u32 = @intCast(i + 1);
        const priority: u8 = @intCast((i * 13) % 100);
        try rules.add(.{
            .id = idx_u32,
            .name = if ((i % 2) == 0) "db-rule" else "cache-rule",
            .priority = priority,
            .level_match = if ((i % 3) == 0)
                .{ .exact = .err }
            else if ((i % 3) == 1)
                .{ .exact = .warning }
            else
                .{ .any = {} },
            .message_contains = if ((i % 2) == 0) "database" else "cache",
            .messages = if ((i % 2) == 0)
                &db_messages
            else if ((i % 5) == 0)
                &generic_messages
            else
                &cache_messages,
        });
    }

    const worker_count = 6;
    const worker_iterations = 3_000;
    const control_iterations = 1_200;

    const WorkerCtx = struct {
        rules: *Rules,
        iterations: usize,
    };

    const Worker = struct {
        fn run(ctx: *WorkerCtx) void {
            var i: usize = 0;
            while (i < ctx.iterations) : (i += 1) {
                const level: Level = switch (i % 4) {
                    0 => .info,
                    1 => .warning,
                    2 => .err,
                    else => .debug,
                };
                const message = switch (i % 3) {
                    0 => "database timeout",
                    1 => "cache miss",
                    else => "ok",
                };

                var record = Record.init(std.heap.page_allocator, level, message);
                defer record.deinit();

                _ = ctx.rules.wouldMatchAny(&record);

                if ((i % 8) == 0) {
                    if (ctx.rules.matchingRuleIdsWithAllocator(&record, std.heap.page_allocator)) |ids| {
                        std.heap.page_allocator.free(ids);
                    }
                }

                if ((i % 11) == 0) {
                    if (ctx.rules.evaluateWithAllocator(&record, std.heap.page_allocator)) |messages| {
                        std.heap.page_allocator.free(messages);
                    }
                }
            }
        }
    };

    const ControlCtx = struct {
        rules: *Rules,
        iterations: usize,
    };

    const Controller = struct {
        fn run(ctx: *ControlCtx) void {
            var i: usize = 0;
            while (i < ctx.iterations) : (i += 1) {
                _ = ctx.rules.setAllEnabled((i & 1) == 0);
                ctx.rules.sortByPriority();
                _ = ctx.rules.enabledRuleCount();
                _ = ctx.rules.disabledRuleCount();
                if ((i % 5) == 0) {
                    _ = ctx.rules.removeByName("does-not-exist");
                }
                if ((i % 3) == 0) {
                    _ = ctx.rules.setAllEnabled(true);
                }
            }
        }
    };

    var worker_contexts: [worker_count]WorkerCtx = undefined;
    var worker_threads: [worker_count]std.Thread = undefined;

    var control_ctx = ControlCtx{
        .rules = &rules,
        .iterations = control_iterations,
    };
    const control_thread = try std.Thread.spawn(.{}, Controller.run, .{&control_ctx});

    for (0..worker_count) |i| {
        worker_contexts[i] = .{
            .rules = &rules,
            .iterations = worker_iterations,
        };
        worker_threads[i] = try std.Thread.spawn(.{}, Worker.run, .{&worker_contexts[i]});
    }

    for (worker_threads) |thread| {
        thread.join();
    }
    control_thread.join();

    _ = rules.setAllEnabled(true);

    const total_rules = rules.count();
    const enabled_rules = rules.enabledRuleCount();
    const disabled_rules = rules.disabledRuleCount();
    try std.testing.expectEqual(total_rules, enabled_rules + disabled_rules);

    var final_record = Record.init(std.testing.allocator, .err, "database timeout");
    defer final_record.deinit();

    const final_match_ids = rules.matchingRuleIdsWithAllocator(&final_record, std.testing.allocator) orelse return error.TestUnexpectedResult;
    defer std.testing.allocator.free(final_match_ids);
    try std.testing.expect(final_match_ids.len > 0);

    const final_messages = rules.evaluateWithAllocator(&final_record, std.testing.allocator) orelse return error.TestUnexpectedResult;
    defer std.testing.allocator.free(final_messages);
    try std.testing.expect(final_messages.len > 0);

    const stats = rules.getStats();
    try std.testing.expect(stats.getRulesEvaluated() > 0);
    try std.testing.expect(stats.getRulesMatched() > 0);
    try std.testing.expect(stats.getMessagesEmitted() > 0);
    try std.testing.expect(rules.wouldMatchAny(&final_record));
}

test "regex rule matching" {
    const allocator = std.testing.allocator;
    var rules = Rules.init(allocator);
    defer rules.deinit();
    rules.enabled = true;

    const rule_msg = [_]Rules.RuleMessage{
        Rules.RuleMessage.cause("Out of memory on heap"),
        Rules.RuleMessage.fix("Increase standard buffer limits or check leaks"),
    };

    try rules.add(.{
        .id = 9988,
        .name = "oom_detector",
        .level_match = .{ .exact = .err },
        .message_regex = "out of memory \\d+",
        .messages = &rule_msg,
    });

    var r1 = Record.init(allocator, .err, "fatal error: out of memory 4096 bytes");
    defer r1.deinit();

    var r2 = Record.init(allocator, .err, "some other general error");
    defer r2.deinit();

    try std.testing.expect(rules.wouldMatchAny(&r1));
    try std.testing.expect(!rules.wouldMatchAny(&r2));

    const matched_messages = rules.evaluateWithAllocator(&r1, allocator) orelse return error.TestUnexpectedResult;
    defer allocator.free(matched_messages);
    try std.testing.expectEqual(@as(usize, 2), matched_messages.len);
}

test "duration rule matching" {
    const allocator = std.testing.allocator;
    var rules = Rules.init(allocator);
    defer rules.deinit();
    rules.enabled = true;

    const rule_msg = [_]Rules.RuleMessage{
        Rules.RuleMessage.perf("Slow operation detected"),
    };

    try rules.add(.{
        .id = 5566,
        .name = "slow_op_detector",
        .min_duration_ns = 500_000_000, // 500ms
        .messages = &rule_msg,
    });

    var r1 = Record.init(allocator, .info, "query user data");
    r1.duration_ns = 600_000_000; // 600ms (should match)
    defer r1.deinit();

    var r2 = Record.init(allocator, .info, "query user data fast");
    r2.duration_ns = 100_000_000; // 100ms (should not match)
    defer r2.deinit();

    try std.testing.expect(rules.wouldMatchAny(&r1));
    try std.testing.expect(!rules.wouldMatchAny(&r2));
}
