---
title: Log Filtering Guide
description: Filter logs by level, module, message pattern, and custom rules in Logly.zig. Learn to create allow/deny rules, batch filtering, and sink-level filters for precise log control.
head:
  - - meta
    - name: keywords
      content: log filtering, zig log filter, log level filter, message pattern, module filter, log rules, conditional logging
---

# Filtering

Logly.zig provides rule-based log filtering. Filter logs by level, message patterns, modules, and more. Filters work with all sink types: console, file, and JSON.

## Overview

The `Filter` module allows you to:
- Filter by minimum/maximum log level
- Filter by message content patterns
- Filter by module name prefix
- Apply filters globally or per-sink
- Use pre-built filter presets for common scenarios

You can switch the runtime combination strategy with `filter.setMode(.any)`, `filter.setMode(.all)`, and related mode helpers.

## Basic Usage

```zig
const std = @import("std");
const logly = @import("logly");
const Filter = logly.Filter;

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Enable colors on Windows
     _ = logly.Terminal.enableAnsiColors();

    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // Create a filter
    var filter = Filter.init(allocator);
    defer filter.deinit();

    // Only allow warning and above
    try filter.addMinLevel(.warning);

    // Apply filter to logger (applies to ALL sinks)
    logger.setFilter(&filter);

    // These will be filtered out (below warning level)
    try logger.debug("Debug message - filtered", @src());
    try logger.info("Info message - filtered", @src());

    // These will pass through
    try logger.warn("Warning message - passes", @src());
    try logger.err("Error message - passes", @src());
}
```

## Filter Rules

### Level Filtering

Filter by minimum and/or maximum level:

```zig
var filter = Filter.init(allocator);
defer filter.deinit();

// Only warning and above
try filter.addMinLevel(.warning);

// Restrict the upper bound: info through warning only
try filter.addMinLevel(.info);
try filter.addMaxLevel(.warning);
```

### Module Prefix Filtering

Filter by module name prefix:

```zig
var filter = Filter.init(allocator);
defer filter.deinit();

// Only logs from modules starting with "database"
try filter.addModulePrefix("database");

// Add another module prefix
try filter.addModulePrefix("auth");
```

### Message Content Filtering

Filter by message content with allow/drop actions:

```zig
var filter = Filter.init(allocator);
defer filter.deinit();

// Drop logs containing "heartbeat"
try filter.addMessageFilter("heartbeat", .deny);

// Allow logs containing "error"
try filter.addMessageFilter("error", .allow);
```

### Regex Filtering

Filter messages or modules using regex-like patterns:

```zig
var filter = Filter.init(allocator);
defer filter.deinit();

// Support for: *, +, ?, ., \d, \w, \s, etc.
try filter.allowRegex("user_\\d+");
try filter.denyRegex("debug_.*");
```

## Filter Presets

Logly provides pre-built filter configurations for common scenarios:

```zig
const FilterPresets = logly.FilterPresets;

// Errors only - filter for error level and above
var errors_only = try FilterPresets.errorsOnly(allocator);
defer errors_only.deinit();

// Production - info level and above, excludes debug noise
var production = try FilterPresets.production(allocator);
defer production.deinit();

// Module-specific - only logs from a specific module
var module_only = try FilterPresets.moduleOnly(allocator, "database");
defer module_only.deinit();
```

## Using Filters

The `shouldLog` method checks if a log record should pass through:

```zig
var filter = Filter.init(allocator);
defer filter.deinit();

try filter.addMinLevel(.info);

var debug_record = logly.Record.init(allocator, .debug, "Debug message");
defer debug_record.deinit();
const debug_passes = filter.shouldLog(&debug_record); // false

var info_record = logly.Record.init(allocator, .info, "Info message");
defer info_record.deinit();
const info_passes = filter.shouldLog(&info_record); // true

var db_record = logly.Record.init(allocator, .info, "Query executed");
defer db_record.deinit();
db_record.module = "database";
const db_log = filter.shouldLog(&db_record); // true
```

## Per-Sink Filtering

Logly supports filtering at both the logger level and per-sink level. Per-sink filtering uses the `FilterConfig` struct within `SinkConfig`, which provides fine-grained control over which messages each sink receives.

### FilterConfig Options

```zig
pub const FilterConfig = struct {
    includeModules: ?[]const []const u8 = null,   // Only log these modules
    excludeModules: ?[]const []const u8 = null,   // Exclude these modules
    includeMessages: ?[]const []const u8 = null,  // Only log messages containing these
    excludeMessages: ?[]const []const u8 = null,  // Exclude messages containing these
};
```

### Console Sink with Filtering

```zig
const std = @import("std");
const logly = @import("logly");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

     _ = logly.Terminal.enableAnsiColors();

    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // Console sink that only logs auth and database modules
     _ = try logger.add(.{
        .level = .debug,
        .filter = .{
            .includeModules = &.{ "auth", "database" },
            .excludeMessages = &.{ "heartbeat", "ping" },
        },
    });

    // Logs from auth module - passes
    try logger.info("[auth] User logged in", @src());

    // Logs from database module - passes
    try logger.debug("[database] Query executed", @src());

    // Filtered out - wrong module
    try logger.info("[http] Request received", @src());

    // Filtered out - contains excluded message
    try logger.debug("[auth] heartbeat check", @src());
}
```

### File Sink with Filtering

```zig
const std = @import("std");
const logly = @import("logly");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // Error log file - only errors and critical
     _ = try logger.add(.{
        .path = "logs/errors.log",
        .level = .err,
        .maxLevel = .critical,
        .filter = .{
            .excludeMessages = &.{ "health_check", "monitoring" },
        },
    });

    // Audit log file - only specific modules
     _ = try logger.add(.{
        .path = "logs/audit.log",
        .level = .info,
        .filter = .{
            .includeModules = &.{ "auth", "security", "admin" },
        },
    });

    // Debug log file - everything except noisy modules
     _ = try logger.add(.{
        .path = "logs/debug.log",
        .level = .debug,
        .filter = .{
            .excludeModules = &.{ "metrics", "heartbeat" },
        },
    });

    // Goes to audit.log only
    try logger.info("[auth] User login successful", @src());

    // Goes to errors.log
    try logger.err("Database connection failed", @src());

    // Goes to debug.log only (filtered from others)
    try logger.debug("Processing request", @src());
}
```

### JSON Sink with Filtering

```zig
const std = @import("std");
const logly = @import("logly");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // JSON logs for production - structured data
     _ = try logger.add(.{
        .path = "logs/app.json",
        .format = .json,
        .level = .info,
        .filter = .{
            .includeModules = &.{ "api", "service", "handler" },
            .excludeMessages = &.{ "DEBUG", "TRACE" },
        },
    });

    // JSON error logs for alerting systems
     _ = try logger.add(.{
        .path = "logs/alerts.json",
        .format = .json,
        .level = .err,
        .filter = .{
            .includeMessages = &.{ "CRITICAL", "ALERT", "FATAL" },
        },
    });

    // API logs - goes to app.json
    try logger.info("[api] Request processed", @src());

    // Critical error - goes to both files
    try logger.crit("CRITICAL: System failure", @src());

    // Regular error - only app.json
    try logger.err("[service] Connection timeout", @src());
}
```

### Multiple Sinks with Different Filters

```zig
const std = @import("std");
const logly = @import("logly");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

     _ = logly.Terminal.enableAnsiColors();

    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // Console - development view (all debug+)
     _ = try logger.add(.{
        .level = .debug,
    });

    // File - production logs (info+, no debug noise)
     _ = try logger.add(.{
        .path = "logs/production.log",
        .level = .info,
        .filter = .{
            .excludeModules = &.{ "debug", "test", "mock" },
        },
    });

    // JSON - structured logs for log aggregation
     _ = try logger.add(.{
        .path = "logs/structured.json",
        .format = .json,
        .level = .info,
        .filter = .{
            .includeModules = &.{ "api", "database", "auth", "service" },
        },
    });

    // Errors file - critical errors only
     _ = try logger.add(.{
        .path = "logs/critical.log",
        .level = .err,
        .filter = .{
            .excludeMessages = &.{ "warning", "notice" },
        },
    });

    // Log some messages
    try logger.debug("[debug] Variable value: 42", @src());  // Console only
    try logger.info("[api] Request received", @src());       // Console, production.log, structured.json
    try logger.warn("[database] Slow query", @src());        // Console, production.log
    try logger.err("Critical database error", @src());       // All sinks
}
```

### Combining Logger and Sink Filters

You can use both logger-level filters and per-sink filters together:

```zig
const std = @import("std");
const logly = @import("logly");
const Filter = logly.Filter;

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // Global filter - minimum info level
    var global_filter = Filter.init(allocator);
    defer global_filter.deinit();
    try global_filter.addMinLevel(.info);
    logger.setFilter(&global_filter);

    // Console sink - additional module filter
     _ = try logger.add(.{
        .level = .info,
        .filter = .{
            .includeModules = &.{ "app", "core" },
        },
    });

    // File sink - different module focus
     _ = try logger.add(.{
        .path = "logs/database.log",
        .level = .info,
        .filter = .{
            .includeModules = &.{ "database", "query" },
        },
    });

    // Filtered by global filter (below info)
    try logger.debug("[app] Debug info", @src());

    // Passes global, goes to console (matches include_modules)
    try logger.info("[app] Starting application", @src());

    // Passes global, goes to file (matches include_modules)
    try logger.info("[database] Connection established", @src());

    // Passes global but filtered by both sinks (wrong module)
    try logger.info("[http] Server started", @src());
}
```

## Best Practices

1. **Use presets**: Start with `FilterPresets` for common scenarios
2. **Combine with sampling**: Use `Sampler` for volume control in addition to filtering
3. **Test your filters**: Verify filtering works at different levels
4. **Document filter rules**: Add comments explaining why each rule exists

## New Features (v0.1.8)

### Improved Regex Engine

The filtering engine uses a centralized regex-like matcher with support for:
- Standard quantifiers: `*`, `+`, `?`
- Character classes: `\d`, `\w`, `\s` (and negated `\D`, `\W`, `\S`)
- Anchored matching with `matchRegexPattern`
- Full string searching with `findRegexPattern`

### Batch Evaluation

```zig
var filter = Filter.init(allocator);
defer filter.deinit();

try filter.addMinLevel(.warning);

// Evaluate multiple records at once (more efficient)
var record = Record.init(allocator, .warning, "Example");
defer record.deinit();
const records = [_]*const Record{&record};
var results: [1]bool = undefined;
filter.shouldLogBatch(&records, &results);
```

### Additional Methods

```zig
// Fast path - check if all logs are allowed
if (filter.isEmpty()) {
    // No rules, skip evaluation
}

// Statistics
const allowed = filter.allowedCount();
const denied = filter.deniedCount();
const total = filter.totalProcessed();
filter.resetStats();

// State checks
const count = filter.count();
const has = filter.hasRules();
const empty = filter.isEmpty();
```

## Dot-Notation Context Filtering (v0.2.0)

When using structured logging, records are bound with complex metadata key-value contexts (e.g. mapping `user.id` or `service.name` to strings or integers). Traditional filters are limited to standard level and message checks. Logly `v0.2.0` introduces deep structured log filtering using dot-notation keys.

By using dot-notation, Logly recursively traverses nested structured JSON objects in your log records' contexts to execute precise allow/deny matching rules at runtime.

### Example Configuration

```zig
var filter = logly.Filter.init(allocator);
defer filter.deinit();

// Only allow records where the context contains "user.id" matching "42"
try filter.addContextPathMatch("user.id", "42", .allow);

// Deny records where the context contains "service.name" matching "legacy"
try filter.addContextPathMatch("service.name", "legacy", .deny);

logger.setFilter(&filter);
```

### Context Evaluation Rules
* **Dot-Notation Pathing**: You can query deep nested paths like `network.client.ip` or `transactions.details.amount`.
* **Flexible Datatypes**: Integer, Float, Boolean, and String values are all converted to string representation during matching for maximum compatibility.

## See Also

- [Filter API](/api/filter) - Full API reference
- [Filtering Example](/examples/filtering) - Code examples
- [Context Filter Example](/examples/context-filter) - Context path filtering code example
- [Sampling](/guide/sampling) - Rate limiting and probability-based filtering
- [Redaction](/guide/redaction) - Sensitive data masking
- [Configuration](/guide/configuration) - Global configuration options
