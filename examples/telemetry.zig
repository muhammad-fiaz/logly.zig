const std = @import("std");
const logly = @import("logly");

var threaded = std.Io.Threaded.init_single_threaded;
const io = threaded.io();
pub fn main() !void {
    // Setup allocator
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Initialize logger
    var logger = try logly.Logger.init(allocator);
    defer logger.deinit();

    try logger.info("OpenTelemetry Integration Example", null);

    // Example 1: File-based telemetry (development/testing)
    try fileBasedTelemetry(allocator);

    // Example 2: Jaeger integration (production)
    try jaegerTelemetry(allocator);

    // Example 3: Zipkin integration
    try zipkinTelemetry(allocator);

    // Example 4: Google Cloud Trace
    try googleCloudTelemetry(allocator);

    // Example 5: Datadog APM
    try datadogTelemetry(allocator);

    // Example 6: AWS X-Ray
    try awsXRayTelemetry(allocator);

    // Example 7: Azure Application Insights
    try azureTelemetry(allocator);

    // Example 8: Generic OTEL Collector
    try genericOTELTelemetry(allocator);

    // Example 9: Custom callbacks
    try customCallbacksTelemetry(allocator);

    // Example 10: Metrics recording
    try metricsExample(allocator);

    // Example 11: Google Analytics GA4
    try googleAnalyticsTelemetry(allocator);

    // Example 12: Google Tag Manager
    try googleTagManagerTelemetry(allocator);

    // Example 13: W3C Trace Context and Baggage
    try traceContextExample(allocator);

    // Example 14: Parent-child spans
    try parentChildSpansExample(allocator);

    // Example 15: Custom provider
    try customProviderTelemetry(allocator);

    // Example 16: Exporter statistics
    try exporterStatsExample(allocator);

    // Example 17: High-throughput configuration
    try highThroughputExample(allocator);

    try logger.info("Example Completed", null);
}

/// Example 1: File-based telemetry for development
fn fileBasedTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 1: File-Based Telemetry\n", .{});

    var config = logly.TelemetryConfig.file(".zig-cache/telemetry_example_spans.jsonl");
    config.serviceName = "example-app";
    config.serviceVersion = "1.0.0";
    config.environment = "development";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Create a span
    var span = try telemetry.startSpan("request_processing", .{
        .kind = .server,
    });
    defer span.deinit();

    try span.setAttribute("http.method", logly.SpanAttribute{ .string = "GET" });
    try span.setAttribute("http.url", logly.SpanAttribute{ .string = "/api/users" });
    try span.setAttribute("http.status_code", logly.SpanAttribute{ .integer = 200 });

    try span.addEvent("request_started", null);
    try span.addEvent("database_query", null);
    try span.addEvent("response_sent", null);

    span.end();
    try telemetry.endSpan(&span);
    try telemetry.exportSpans();

    std.debug.print("[OK] File-based telemetry configured\n", .{});
    std.debug.print("  Spans written to: .zig-cache/telemetry_example_spans.jsonl\n", .{});
}

/// Example 2: Jaeger integration
fn jaegerTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 2: Jaeger Integration\n", .{});

    var config = logly.TelemetryConfig.jaeger();
    config.serviceName = "user-service";
    config.serviceVersion = "2.1.0";
    // Demo runs offline; numeric host avoids DNS and fails fast when no
    // collector is listening.
    config.exporterEndpoint = "http://127.0.0.1:4318/v1/traces";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var rootSpan = try telemetry.startSpan("handle_user_request", .{
        .kind = .server,
    });
    defer rootSpan.deinit();

    try rootSpan.setAttribute("user.id", logly.SpanAttribute{ .string = "user-123" });

    rootSpan.end();
    try telemetry.endSpan(&rootSpan);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Jaeger integration configured\n", .{});
    std.debug.print("  Endpoint: {s}\n", .{config.exporterEndpoint.?});
}

/// Example 3: Zipkin integration
fn zipkinTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 3: Zipkin Integration\n", .{});

    var config = logly.TelemetryConfig.zipkin();
    config.serviceName = "order-service";
    config.exporterEndpoint = "http://127.0.0.1:9411/api/v2/spans";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var span = try telemetry.startSpan("create_order", .{
        .kind = .server,
    });
    defer span.deinit();

    try span.setAttribute("order.id", logly.SpanAttribute{ .string = "order-456" });
    try span.setAttribute("order.amount", logly.SpanAttribute{ .float = 99.99 });

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Zipkin integration configured\n", .{});
    std.debug.print("  Endpoint: {s}\n", .{config.exporterEndpoint.?});
}

/// Example 4: Google Cloud Trace
fn googleCloudTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 4: Google Cloud Trace\n", .{});

    var config = logly.TelemetryConfig.googleCloud("my-project", "my-api-key");
    config.serviceName = "gcp-service";
    config.region = "us-central1";
    // Demo runs offline: point at a local collector instead of the real
    // Cloud Trace ingestion endpoint.
    config.exporterEndpoint = "http://127.0.0.1:4318/v1/traces";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var span = try telemetry.startSpan("cloud_operation", .{});
    defer span.deinit();

    try span.setAttribute("gcp.resource.type", logly.SpanAttribute{ .string = "gae_app" });

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Google Cloud Trace configured\n", .{});
    std.debug.print("  Project: {s}\n", .{config.projectId.?});
}

/// Example 5: Datadog APM
fn datadogTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 5: Datadog APM\n", .{});

    var config = logly.TelemetryConfig.datadog("my-datadog-api-key");
    config.serviceName = "datadog-service";
    config.environment = "production";
    config.exporterEndpoint = "http://127.0.0.1:8126/v0.3/traces";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var span = try telemetry.startSpan("api_request", .{
        .kind = .server,
    });
    defer span.deinit();

    try span.setAttribute("dd.trace_id", logly.SpanAttribute{ .string = span.traceId });

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Datadog APM configured\n", .{});
    std.debug.print("  Endpoint: {s}\n", .{config.exporterEndpoint.?});
}

/// Example 6: AWS X-Ray
fn awsXRayTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 6: AWS X-Ray\n", .{});

    var config = logly.TelemetryConfig.awsXray("us-east-1");
    config.serviceName = "aws-lambda-function";
    config.environment = "production";
    config.exporterEndpoint = "http://127.0.0.1:2000";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var span = try telemetry.startSpan("lambda_handler", .{
        .kind = .server,
    });
    defer span.deinit();

    try span.setAttribute("aws.lambda.function_name", logly.SpanAttribute{ .string = "my-function" });
    try span.setAttribute("aws.region", logly.SpanAttribute{ .string = "us-east-1" });

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] AWS X-Ray configured\n", .{});
    std.debug.print("  Region: {s}\n", .{config.region.?});
}

/// Example 7: Azure Application Insights
fn azureTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 7: Azure Application Insights\n", .{});

    var config = logly.TelemetryConfig.azure("InstrumentationKey=my-key;IngestionEndpoint=https://...");
    config.serviceName = "azure-app-service";
    config.region = "eastus";
    // Demo runs offline: point at a local collector instead of the real
    // Application Insights ingestion endpoint.
    config.exporterEndpoint = "http://127.0.0.1:4318/v2.1/track";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var span = try telemetry.startSpan("azure_operation", .{});
    defer span.deinit();

    try span.setAttribute("azure.resource_group", logly.SpanAttribute{ .string = "my-rg" });

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Azure Application Insights configured\n", .{});
}

/// Example 8: Generic OTEL Collector
fn genericOTELTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 8: Generic OTEL Collector\n", .{});

    var config = logly.TelemetryConfig.otelCollector("http://localhost:4318/v1/traces");
    config.serviceName = "otel-client";
    config.samplingStrategy = .alwaysOn;

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var span = try telemetry.startSpan("traced_operation", .{});
    defer span.deinit();

    try span.setAttribute("otel.provider", logly.SpanAttribute{ .string = "generic" });

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Generic OTEL Collector configured\n", .{});
    std.debug.print("  Endpoint: {s}\n", .{config.exporterEndpoint.?});
}

/// Example 9: Custom callbacks
fn customCallbacksTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 9: Custom Callbacks\n", .{});

    var config = logly.TelemetryConfig.file(".zig-cache/telemetry_example_callbacks.jsonl");
    config.onSpanStart = spanStartCallback;
    config.onSpanEnd = spanEndCallback;
    config.onMetricRecorded = metricRecordedCallback;
    config.onError = errorCallback;

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    var span = try telemetry.startSpan("callback_example", .{});
    defer span.deinit();
    defer {
        span.end();
        _ = telemetry.endSpan(&span) catch {};
    }

    std.debug.print("[OK] Custom callbacks registered\n", .{});
}

/// Example 10: Metrics recording
fn metricsExample(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 10: Metrics Recording\n", .{});

    var config = logly.TelemetryConfig.file(".zig-cache/telemetry_example_metrics.jsonl");
    config.metricFormat = .json;

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    try telemetry.recordMetric("http.request.duration_ms", 123.45, .{
        .kind = .gauge,
        .unit = "ms",
        .description = "HTTP request duration",
    });

    try telemetry.recordMetric("system.cpu.usage", 45.6, .{
        .kind = .gauge,
        .unit = "%",
    });

    try telemetry.recordMetric("process.memory.rss", 1024.0 * 1024.0 * 256.0, .{
        .kind = .gauge,
        .unit = "bytes",
    });

    try telemetry.recordMetric("errors.total", 5.0, .{
        .kind = .counter,
    });

    try telemetry.exportMetrics();

    std.debug.print("[OK] Metrics recorded and exported\n", .{});
    std.debug.print("  Metrics: http.request.duration_ms, system.cpu.usage, process.memory.rss, errors.total\n", .{});
}

// Callback functions
fn spanStartCallback(_: []const u8, name: []const u8) void {
    std.debug.print("  [CALLBACK] Span started: {s}\n", .{name});
}

fn spanEndCallback(_: []const u8, durationNs: u64) void {
    const durationMs = @as(f64, @floatFromInt(durationNs)) / 1_000_000.0;
    std.debug.print("  [CALLBACK] Span ended: {d:.2}ms\n", .{durationMs});
}

fn metricRecordedCallback(name: []const u8, value: f64) void {
    std.debug.print("  [CALLBACK] Metric recorded: {s} = {d}\n", .{ name, value });
}

fn errorCallback(errorMsg: []const u8) void {
    std.debug.print("  [CALLBACK] Error: {s}\n", .{errorMsg});
}

/// Exports spans without failing the example when no collector is running.
/// Failed payloads stay queued for the next flush.
fn exportSpansBestEffort(telemetry: *logly.Telemetry) void {
    telemetry.exportSpans() catch |err| {
        std.debug.print("  [INFO] No collector reachable; payload retained for retry ({s})\n", .{@errorName(err)});
    };
}
/// Example 11: Google Analytics GA4
fn googleAnalyticsTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 11: Google Analytics GA4\n", .{});

    // Configure Google Analytics Measurement Protocol
    var config = logly.TelemetryConfig.googleAnalytics("G-XXXXXXXXXX", "api_secret_xxx");
    // Demo runs offline: point at a local collector instead of the real
    // Analytics Measurement Protocol endpoint.
    config.exporterEndpoint = "http://127.0.0.1:4318/mp/collect";
    config.serviceName = "analytics-service";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Record user engagement as a span
    var span = try telemetry.startSpan("page_view", .{
        .kind = .client,
    });
    defer span.deinit();

    try span.setAttribute("page.url", logly.SpanAttribute{ .string = "/products/item-123" });
    try span.setAttribute("page.title", logly.SpanAttribute{ .string = "Product Details" });
    try span.setAttribute("user.id", logly.SpanAttribute{ .string = "user-456" });

    // Record metrics for analytics
    try telemetry.recordCounter("page_views", 1.0);
    try telemetry.recordGauge("session_duration", 45.5);

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Google Analytics GA4 configured\n", .{});
    std.debug.print("  Measurement ID: {s}\n", .{config.projectId.?});
    std.debug.print("  Batch size: {d}\n", .{config.batchSize});
}

/// Example 12: Google Tag Manager
fn googleTagManagerTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 12: Google Tag Manager\n", .{});

    // Configure Google Tag Manager server-side endpoint
    var config = logly.TelemetryConfig.googleTagManager(
        "http://127.0.0.1:4318/collect",
        "gtm-api-key",
    );
    config.serviceName = "gtm-service";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Track e-commerce event
    var span = try telemetry.startSpan("purchase", .{
        .kind = .producer,
    });
    defer span.deinit();

    try span.setAttribute("transaction.id", logly.SpanAttribute{ .string = "T12345" });
    try span.setAttribute("transaction.revenue", logly.SpanAttribute{ .float = 199.99 });
    try span.setAttribute("currency", logly.SpanAttribute{ .string = "USD" });

    span.end();
    try telemetry.endSpan(&span);
    exportSpansBestEffort(&telemetry);

    std.debug.print("[OK] Google Tag Manager configured\n", .{});
    std.debug.print("  Endpoint: {s}\n", .{config.exporterEndpoint.?});
}

/// Example 13: W3C Trace Context and Baggage
fn traceContextExample(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 13: W3C Trace Context & Baggage\n", .{});

    var config = logly.TelemetryConfig.file(".zig-cache/telemetry_example_context.jsonl");
    config.serviceName = "context-service";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Create a span
    var span = try telemetry.startSpan("distributed_operation", .{
        .kind = .server,
    });
    defer span.deinit();

    // Generate W3C traceparent header for downstream services
    const traceparent = try telemetry.getTraceparentHeader(&span);
    defer allocator.free(traceparent);

    std.debug.print("  Generated traceparent: {s}\n", .{traceparent});

    // Create and populate baggage for context propagation
    var baggage = logly.Baggage.init(allocator);
    defer baggage.deinit();

    try baggage.set("user_id", "user-789");
    try baggage.set("tenant_id", "tenant-abc");
    try baggage.set("request_source", "mobile-app");

    // Generate W3C baggage header
    const baggageHeader = try baggage.toHeaderValue(allocator);
    defer allocator.free(baggageHeader);

    std.debug.print("  Generated baggage: {s}\n", .{baggageHeader});

    // Parse traceparent header (simulating receiving from upstream)
    const parsed = logly.Telemetry.parseTraceparentHeader(traceparent);
    if (parsed) |ctx| {
        std.debug.print("  Parsed trace_id: {s}\n", .{ctx.traceId});
        std.debug.print("  Parsed span_id: {s}\n", .{ctx.spanId});
        std.debug.print("  Sampled: {}\n", .{ctx.sampled});
    }

    // Parse baggage header
    var parsedBaggage = try logly.Baggage.fromHeaderValue(allocator, "user_id=test,session=abc");
    defer parsedBaggage.deinit();

    span.end();
    try telemetry.endSpan(&span);
    try telemetry.exportSpans();

    std.debug.print("[OK] W3C Trace Context and Baggage demonstrated\n", .{});
}

/// Example 14: Parent-child spans with context propagation
fn parentChildSpansExample(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 14: Parent-Child Spans\n", .{});

    var config = logly.TelemetryConfig.file(".zig-cache/telemetry_example_parent_child.jsonl");
    config.serviceName = "nested-service";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Create parent span
    var parent = try telemetry.startSpan("http_request", .{
        .kind = .server,
    });
    defer parent.deinit();

    try parent.setAttribute("http.method", logly.SpanAttribute{ .string = "POST" });
    try parent.setAttribute("http.url", logly.SpanAttribute{ .string = "/api/orders" });

    // Create child span using helper method
    var child1 = try telemetry.startSpanWithContext("validate_input", &parent, .{
        .kind = .internal,
    });
    defer child1.deinit();
    try child1.addEvent("validation_started", null);
    child1.end();
    try telemetry.endSpan(&child1);

    // Create another child span
    var child2 = try telemetry.startSpanWithContext("database_insert", &parent, .{
        .kind = .client,
    });
    defer child2.deinit();
    try child2.setAttribute("db.system", logly.SpanAttribute{ .string = "postgresql" });
    try child2.setAttribute("db.statement", logly.SpanAttribute{ .string = "INSERT INTO orders..." });
    child2.setStatus(.ok);
    child2.end();
    try telemetry.endSpan(&child2);

    // End parent span. `endSpan` transfers the span's strings into the
    // telemetry buffer and empties the local span, so capture the trace
    // id first if it is still needed afterwards.
    parent.setStatus(.ok);
    parent.end();
    const parentTraceId = try allocator.dupe(u8, parent.traceId);
    defer allocator.free(parentTraceId);
    try telemetry.endSpan(&parent);

    // Get telemetry stats
    const stats = telemetry.getStats();
    std.debug.print("  Total spans created: {d}\n", .{stats.totalSpansCreated});
    std.debug.print("  Pending spans: {d}\n", .{stats.pendingSpans});

    try telemetry.exportSpans();

    std.debug.print("[OK] Parent-child spans demonstrated\n", .{});
    std.debug.print("  Parent trace_id: {s}\n", .{parentTraceId});
}

/// Custom exporter callback function
var customExportCount: u32 = 0;

fn customExporterCallback() anyerror!void {
    customExportCount += 1;
    std.debug.print("  [CUSTOM EXPORTER] Export #{d} triggered!\n", .{customExportCount});
    // In a real implementation, you would:
    // 1. Collect spans/metrics from a buffer
    // 2. Serialize them to your custom format
    // 3. Send to your backend over HTTP(S), TCP, or UDP
}

/// Example 15: Custom provider implementation
fn customProviderTelemetry(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 15: Custom Provider\n", .{});

    // Configure custom provider with callback
    var config = logly.TelemetryConfig.custom(&customExporterCallback);
    config.serviceName = "custom-backend-service";
    config.serviceVersion = "1.0.0";
    config.batchSize = 50;
    config.batchTimeoutMs = 2000;

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Create spans that will be exported via custom callback
    var span = try telemetry.startSpan("custom_operation", .{
        .kind = .internal,
    });
    defer span.deinit();

    try span.setAttribute("custom.field", logly.SpanAttribute{ .string = "custom_value" });
    try span.setAttribute("custom.priority", logly.SpanAttribute{ .integer = 1 });

    span.end();
    try telemetry.endSpan(&span);

    // This triggers the custom exporter callback
    try telemetry.exportSpans();

    std.debug.print("[OK] Custom provider configured\n", .{});
    std.debug.print("  Provider: custom\n", .{});
    std.debug.print("  Export callback invoked: {d} time(s)\n", .{customExportCount});
}

/// Example 16: Exporter statistics monitoring
fn exporterStatsExample(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 16: Exporter Statistics\n", .{});

    var config = logly.TelemetryConfig.file(".zig-cache/telemetry_example_stats.jsonl");
    config.serviceName = "stats-service";

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Create multiple spans
    var i: u32 = 0;
    while (i < 5) : (i += 1) {
        var span = try telemetry.startSpan("batch_operation", .{});
        defer span.deinit();
        try span.setAttribute("iteration", logly.SpanAttribute{ .integer = @intCast(i) });
        span.end();
        try telemetry.endSpan(&span);
    }

    // Record some metrics
    try telemetry.recordCounter("exports.count", 5.0);
    try telemetry.recordGauge("queue.depth", 100.0);

    // Export spans
    try telemetry.exportSpans();
    try telemetry.exportMetrics();

    // Get exporter statistics
    const stats = telemetry.getExporterStats();
    std.debug.print("  Exporter Statistics\n", .{});
    std.debug.print("  Spans exported: {d}\n", .{stats.getSpansExported()});
    std.debug.print("  Bytes sent: {d}\n", .{stats.getBytesExported()});
    std.debug.print("  Export errors: {d}\n", .{stats.getExportErrors()});
    std.debug.print("  Error rate: {d:.2}%\n", .{stats.getErrorRate() * 100.0});

    // Get telemetry stats
    const telemetryStats = telemetry.getStats();
    std.debug.print("  Telemetry Statistics\n", .{});
    std.debug.print("  Total spans created: {d}\n", .{telemetryStats.totalSpansCreated});
    std.debug.print("  Total spans exported: {d}\n", .{telemetryStats.totalSpansExported});
    std.debug.print("  Total metrics recorded: {d}\n", .{telemetryStats.totalMetricsRecorded});

    std.debug.print("[OK] Exporter statistics demonstrated\n", .{});
}

/// Example 17: High-throughput configuration
fn highThroughputExample(allocator: std.mem.Allocator) !void {
    std.debug.print("\nExample 17: High-Throughput Configuration\n", .{});

    // Use pre-configured high-throughput settings
    var config = logly.TelemetryConfig.highThroughput();
    config.serviceName = "high-volume-service";

    std.debug.print("  Configuration:\n", .{});
    std.debug.print("    Provider: {s}\n", .{@tagName(config.provider)});
    std.debug.print("    Batch size: {d}\n", .{config.batchSize});
    std.debug.print("    Batch timeout: {d}ms\n", .{config.batchTimeoutMs});
    std.debug.print("    Sampling strategy: {s}\n", .{@tagName(config.samplingStrategy)});
    std.debug.print("    Sampling rate: {d:.2}%\n", .{config.samplingRate * 100.0});

    var telemetry = try logly.Telemetry.init(allocator, config);
    defer telemetry.deinit();

    // Simulate high-throughput span creation
    const startTime = std.Io.Clock.awake.now(io).toNanoseconds();
    var created: u32 = 0;
    while (created < 100) : (created += 1) {
        var span = try telemetry.startSpan("high_throughput_op", .{});
        defer span.deinit();
        span.end();
        try telemetry.endSpan(&span);
    }
    const elapsedNs = std.Io.Clock.awake.now(io).toNanoseconds() - startTime;
    const elapsedMs = @as(f64, @floatFromInt(elapsedNs)) / 1_000_000.0;

    exportSpansBestEffort(&telemetry);

    std.debug.print("  Created {d} spans in {d:.2}ms\n", .{ created, elapsedMs });
    std.debug.print("  Throughput: {d:.0} spans/sec\n", .{@as(f64, @floatFromInt(created)) / (elapsedMs / 1000.0)});
    std.debug.print("[OK] High-throughput configuration demonstrated\n", .{});
}
