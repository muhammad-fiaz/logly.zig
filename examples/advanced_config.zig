const std = @import("std");
const logly = @import("logly");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Initialize logger
    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // Configure with advanced options
    var config = logly.Config.default();

    // 1. Custom Log Format
    // Available placeholders: {time}, {level}, {message}, {module}, {function}, {file}, {line}
    config.log_format = "{time} | {level} | {message}";

    // 2. Time Format Options:
    //    - Config.TimeFormat.default_pattern (default) - Human readable format with milliseconds
    //    - Config.TimeFormat.unix - Unix timestamp in seconds
    //    - Config.TimeFormat.unix_ms - Unix timestamp in milliseconds
    config.time_format = logly.Config.TimeFormat.unix;

    // 3. Timezone (Local or UTC)
    config.timezone = .utc;

    // 4. Stack Trace Configuration
    config.capture_stack_trace = true;
    config.symbolize_stack_trace = true;

    // 5. Optional logger arena scratch allocator for high-throughput temporary allocations
    config.use_arena_allocator = true;
    config.arena_reset_threshold = 64 * 1024;
    // Equivalent builder style:
    // config = config.withArenaAllocator();

    logger.configure(config);

    // Log some messages
    try logger.info("This is a message with custom format", @src());
    try logger.warning("Notice the timestamp is now a unix timestamp", @src());

    // Change format dynamically
    config.log_format = "[{level}] {message} (at {time})";
    config.time_format = logly.Config.TimeFormat.default_pattern; // Switch back to human readable
    logger.configure(config);

    try logger.success("Now the format has changed!", @src());
    try logger.err("And the time format is back to readable datetime", @src());

    // Example with module/function context (simulated)
    // Note: In real usage, these are automatically captured if show_module/show_function are true
    // and the format string includes {module}/{function}
    config.log_format = "{level}: {message} [Module: {module}]";
    config.show_module = true;
    logger.configure(config);

    try logger.info("Message with module info", @src());
}
