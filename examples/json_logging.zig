const std = @import("std");
const logly = @import("logly");

pub fn main() !void {
    // Enable ANSI colors on Windows
    _ = logly.Terminal.enableAnsiColors();

    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    // Enable JSON output with colors
    var config = logly.Config.default();
    config.format = .json;
    config.prettyJson = true;
    config.color = true; // Enable colors for JSON output
    config.captureStackTrace = true;
    config.symbolizeStackTrace = true;
    logger.configure(config);

    // Bind context that will appear in all logs
    try logger.bind("app", .{ .string = "myapp" });
    try logger.bind("version", .{ .string = "1.0.0" });
    try logger.bind("environment", .{ .string = "production" });

    try logger.info("Application started", @src());
    try logger.success("All systems operational", @src());

    // Add request-specific context
    try logger.bind("request_id", .{ .string = "req-12345" });
    try logger.bind("user_id", .{ .string = "user-67890" });

    try logger.info("Processing user request", @src());

    // Clean up request context
    logger.unbind("request_id");
    logger.unbind("user_id");

    try logger.info("Request completed", @src());

    // Demonstrate stack trace in JSON
    try logger.err("Something went wrong!", @src());
    try logger.flush();

    std.debug.print("\nJSON logging example completed!\n", .{});
}
