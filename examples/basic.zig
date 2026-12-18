const std = @import("std");
const logly = @import("logly");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Enable ANSI colors on Windows (no-op on Linux/macOS)
    // This ensures colors display correctly on all platforms
    _ = logly.Terminal.enableAnsiColors();

    // Create logger (auto-sink enabled by default)
    const configInit = logly.Config.default();
    const logger = try logly.Logger.initWithConfig(allocator, configInit);
    defer logger.deinit();

    // Configure to show filename and line number (clickable in terminals)
    var config = logly.Config.default();
    config.showFilename = true;
    config.showLineno = true;
    config.captureStackTrace = true; // Enable stack trace capture
    config.symbolizeStackTrace = true; // Enable symbolization
    logger.configure(config);

    // Log at different levels - entire line is colored!
    // Colors: trace=cyan, debug=blue, info=white, success=green,
    //         warning=yellow, error=red, fail=magenta, critical=bright_red
    // Pass @src() to get clickable file:line:column in terminal output
    try logger.info("This is an info message", @src());
    try logger.success("Operation completed successfully!", @src());
    try logger.warning("This is a warning", @src());
    try logger.err("This is an error", @src());
    try logger.fail("Operation failed", @src());
    try logger.critical("Critical system error!", @src());
    try logger.notice("Notice Message", @src());
    try logger.fatal("Fatal error encountered!", @src());

    // Flush console sink before switching output streams so logger
    // output (stdout) stays ordered relative to section headers (stderr).
    try logger.flush();

    // Without @src(), file/line won't be displayed
    std.debug.print("\nLogs without @src() (no file:line)\n", .{});
    try logger.info("This log has no source location", null);
    try logger.flush();

    std.debug.print("\nBasic logging example completed!\n", .{});
}
