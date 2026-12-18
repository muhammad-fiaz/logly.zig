import { defineConfig } from "vitepress";
import llmstxt from "vitepress-plugin-llms";

// Site configuration
const SITE_ORIGIN = "https://muhammad-fiaz.github.io";
const BASE_PATH = "/logly.zig/";
const CLEAN_URLS = false;
export const SITE_URL = `${SITE_ORIGIN}${BASE_PATH}`.replace(/\/$/, "");
export const SITE_NAME = "Logly.zig";
export const SITE_DESCRIPTION =
  "High-performance structured logging library for Zig with async I/O, explicit rotation/thread-pool/scheduler controls, JSON output, ANSI colors, and enterprise features like redaction, metrics, and distributed tracing.";

// Google Analytics and Google Tag Manager IDs
export const GA_ID = "G-6BVYCRK57P";
export const GTM_ID = "GTM-P4M9T8ZR";

// Google AdSense Client ID
export const ADSENSE_CLIENT_ID = "ca-pub-2040560600290490";

// SEO Keywords
export const KEYWORDS =
  "zig, logging, logger, structured logging, async logging, json logging, file rotation, explicit rotation control, thread pool, scheduler, invoke system, metrics, metrics export, prometheus, tracing, telemetry, redaction, filtering, sampling, runtime sampling control, compression, zstd compression, brotli compression, queue utilization, distributed tracing, zig library, production logging, enterprise logging";


export default defineConfig({
  lang: "en-US",
  title: SITE_NAME,
  description: SITE_DESCRIPTION,
  base: BASE_PATH,
  lastUpdated: true,
  cleanUrls: CLEAN_URLS,

  sitemap: {
    hostname: `${SITE_URL}/`,
  },

  vite: {
    plugins: [llmstxt()],
  },

  head: [
    [
      "meta",
      { name: "viewport", content: "width=device-width, initial-scale=1.0" },
    ],
    ["meta", { name: "google-adsense-account", content: ADSENSE_CLIENT_ID }],
    // Primary Meta Tags
    ["meta", { name: "title", content: SITE_NAME }],
    ["meta", { name: "description", content: SITE_DESCRIPTION }],
    ["meta", { name: "keywords", content: KEYWORDS }],
    ["meta", { name: "author", content: "Muhammad Fiaz" }],
    ["meta", { name: "robots", content: "index, follow" }],
    ["meta", { name: "language", content: "English" }],
    ["meta", { name: "revisit-after", content: "7 days" }],
    ["meta", { name: "generator", content: "VitePress" }],

    // Open Graph / Facebook
    ["meta", { property: "og:type", content: "website" }],
    ["meta", { property: "og:url", content: SITE_URL }],
    ["meta", { property: "og:title", content: SITE_NAME }],
    ["meta", { property: "og:description", content: SITE_DESCRIPTION }],
    ["meta", { property: "og:image", content: `${SITE_URL}/cover.png` }],
    ["meta", { property: "og:image:width", content: "1200" }],
    ["meta", { property: "og:image:height", content: "630" }],
    [
      "meta",
      {
        property: "og:image:alt",
        content: "Logly.zig - High Performance Zig Logging Library",
      },
    ],
    ["meta", { property: "og:site_name", content: SITE_NAME }],
    ["meta", { property: "og:locale", content: "en_US" }],

    // Twitter Card
    ["meta", { name: "twitter:card", content: "summary_large_image" }],
    ["meta", { name: "twitter:url", content: SITE_URL }],
    ["meta", { name: "twitter:title", content: SITE_NAME }],
    ["meta", { name: "twitter:description", content: SITE_DESCRIPTION }],
    ["meta", { name: "twitter:image", content: `${SITE_URL}/cover.png` }],
    ["meta", { name: "twitter:creator", content: "@muhammadfiaz_" }],

    // Canonical URL

    // Favicons
    ["link", { rel: "icon", href: `${BASE_PATH}favicon.ico` }],
    [
      "link",
      {
        rel: "icon",
        type: "image/png",
        sizes: "16x16",
        href: `${BASE_PATH}favicon-16x16.png`,
      },
    ],
    [
      "link",
      {
        rel: "icon",
        type: "image/png",
        sizes: "32x32",
        href: `${BASE_PATH}favicon-32x32.png`,
      },
    ],
    [
      "link",
      {
        rel: "apple-touch-icon",
        sizes: "180x180",
        href: `${BASE_PATH}apple-touch-icon.png`,
      },
    ],
    [
      "link",
      {
        rel: "icon",
        type: "image/png",
        sizes: "192x192",
        href: `${BASE_PATH}android-chrome-192x192.png`,
      },
    ],
    [
      "link",
      {
        rel: "icon",
        type: "image/png",
        sizes: "512x512",
        href: `${BASE_PATH}android-chrome-512x512.png`,
      },
    ],
    ["link", { rel: "manifest", href: `${BASE_PATH}site.webmanifest` }],

    // Theme color
    ["meta", { name: "theme-color", content: "#f7a41d" }],
    ["meta", { name: "msapplication-TileColor", content: "#f7a41d" }],

    // Google Analytics (gtag.js)
    [
      "script",
      {
        async: "",
        src: `https://www.googletagmanager.com/gtag/js?id=${GA_ID}`,
      },
    ],
    [
      "script",
      {},
      `window.dataLayer = window.dataLayer || [];
function gtag(){dataLayer.push(arguments);}
gtag('js', new Date());
gtag('config', '${GA_ID}');`,
    ],

    // Google Tag Manager
    ...(GTM_ID
      ? ([
          [
            "script",
            {},
            `(function(w,d,s,l,i){w[l]=w[l]||[];w[l].push({'gtm.start': new Date().getTime(),event:'gtm.js'});var f=d.getElementsByTagName(s)[0], j=d.createElement(s), dl=l!='dataLayer'?'&l='+l:''; j.async=true; j.src='https://www.googletagmanager.com/gtm.js?id='+i+dl; f.parentNode.insertBefore(j,f);})(window,document,'script','dataLayer','${GTM_ID}');`,
          ],
        ] as [string, Record<string, string>, string][])
      : []),

    // Google AdSense
    [
      "script",
      {
        async: "",
        src: `https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?client=${ADSENSE_CLIENT_ID}`,
        crossorigin: "anonymous",
      },
    ],
    // Microsoft Clarity
    [
      "script",
      {},
      `(function(c,l,a,r,i,t,y){
        c[a]=c[a]||function(){(c[a].q=c[a].q||[]).push(arguments)};
        t=l.createElement(r);t.async=1;t.src="https://www.clarity.ms/tag/"+i;
        y=l.getElementsByTagName(r)[0];y.parentNode.insertBefore(t,y);
      })(window, document, "clarity", "script", "z5vdzih779");`,
    ],
  ],

  ignoreDeadLinks: [/.*\.zig$/],

  transformHtml(html) {
    const noscript = `<noscript><iframe src="https://www.googletagmanager.com/ns.html?id=${GTM_ID}" height="0" width="0" style="display:none;visibility:hidden"></iframe></noscript>`;
    return html.replace(/<body([^>]*)>/, `<body$1>\n    ${noscript}`);
  },

  transformPageData(pageData) {
    // Dynamic OG image generation based on page title
    const pageTitle = pageData.title || SITE_NAME;
    const pageDescription = pageData.description || SITE_DESCRIPTION;
    const canonicalUrl = `${SITE_URL}/${pageData.relativePath.replace(/(^|\/)index\.md$/, "$1").replace(/\.md$/, CLEAN_URLS ? "" : ".html")}`;
    pageData.frontmatter.head ??= [];
    pageData.frontmatter.head.push(
      ["link", { rel: "canonical", href: canonicalUrl }],
      [
        "meta",
        { property: "og:title", content: `${pageTitle} | ${SITE_NAME}` },
      ],
      ["meta", { property: "og:url", content: canonicalUrl }],
    );

    if (pageData.frontmatter.description) {
      pageData.frontmatter.head.push(
        [
          "meta",
          {
            property: "og:description",
            content: pageData.frontmatter.description,
          },
        ],
        [
          "meta",
          { name: "description", content: pageData.frontmatter.description },
        ],
      );
    }

    // Dynamic JSON-LD Schema
    const isHome = pageData.relativePath === "index.md";
    const lastUpdated = pageData.lastUpdated
      ? new Date(pageData.lastUpdated).toISOString()
      : new Date().toISOString();

    // Base Graph
    const graph: Record<string, unknown>[] = [];

    // 1. WebSite Schema (Global, but usually best on Home)
    if (isHome) {
      graph.push({
        "@type": "WebSite",
        name: SITE_NAME,
        url: SITE_URL,
        description: SITE_DESCRIPTION,
        author: {
          "@type": "Person",
          name: "Muhammad Fiaz",
          url: "https://github.com/muhammad-fiaz",
        },
      });
    }

    // 2. Main Entity Schema (SoftwareApplication or TechArticle)
    const authorSchema = {
      "@type": "Person",
      name: "Muhammad Fiaz",
      url: "https://muhammadfiaz.com",
      sameAs: [
        "https://github.com/muhammad-fiaz",
        "https://www.linkedin.com/in/muhammad-fiaz-",
        "https://x.com/muhammadfiaz_",
      ],
    };

    const primarySchema: Record<string, unknown> = {
      "@type": isHome ? "SoftwareApplication" : "TechArticle",
      name: isHome ? SITE_NAME : pageTitle,
      description: pageDescription,
      url: canonicalUrl,
      image: `${SITE_URL}/cover.png`,
      author: authorSchema,
      publisher: {
        "@type": "Organization",
        name: "Logly.zig",
        url: SITE_URL,
        logo: {
          "@type": "ImageObject",
          url: `${SITE_URL}/logo.png`,
        },
      },
    };

    if (isHome) {
      Object.assign(primarySchema, {
        applicationCategory: "DeveloperApplication",
        operatingSystem: "Cross-platform",
        programmingLanguage: "Zig",
        offers: {
          "@type": "Offer",
          price: "0",
          priceCurrency: "USD",
        },
        downloadUrl: "https://github.com/muhammad-fiaz/logly.zig",
        softwareVersion: "0.2.2",
        license: "https://opensource.org/licenses/MIT",
      });
    } else {
      // Extract section from path (e.g. guide/getting-started -> Guide)
      const pathParts: string[] = String(pageData.relativePath).split("/");
      const section =
        pathParts.length > 1
          ? pathParts[0].charAt(0).toUpperCase() + pathParts[0].slice(1)
          : "Documentation";

      Object.assign(primarySchema, {
        headline: pageTitle,
        articleSection: section,
        mainEntityOfPage: {
          "@type": "WebPage",
          "@id": canonicalUrl,
        },
        datePublished: "2025-01-01T00:00:00Z", // Approximate launch date
        dateModified: lastUpdated,
      });
    }
    graph.push(primarySchema);

    // 3. BreadcrumbList Schema
    const breadcrumbs: Record<string, unknown>[] = [
      { "@type": "ListItem", position: 1, name: "Home", item: `${SITE_URL}/` },
    ];
    if (!isHome) {
      breadcrumbs.push({
        "@type": "ListItem",
        position: 2,
        name: pageTitle,
        item: canonicalUrl,
      });
    }
    graph.push({ "@type": "BreadcrumbList", itemListElement: breadcrumbs });

    pageData.frontmatter.head.push([
      "script",
      { type: "application/ld+json" },
      JSON.stringify({
        "@context": "https://schema.org",
        "@graph": graph,
      }),
    ]);
  },

  themeConfig: {
    logo: "/logo.png",
    siteTitle: "Logly.zig",

    nav: [
      { text: "Home", link: "/" },
      { text: "Guide", link: "/guide/getting-started" },
      { text: "API", link: "/api/logger" },
      { text: "Examples", link: "/examples/basic" },
      {
        text: "Support",
        items: [
          {
            text: "💖 Sponsor",
                        link: "https://github.com/sponsors/muhammad-fiaz",
          },
          { text: "☕ Donate", link: "https://pay.muhammadfiaz.com" },
                ],
      },
      { text: "GitHub", link: "https://github.com/muhammad-fiaz/logly.zig" },
    ],

    sidebar: [
      {
        text: "Introduction",
        items: [
          { text: "What is Logly?", link: "/guide/introduction" },
          { text: "Installation", link: "/guide/installation" },
          { text: "Getting Started", link: "/guide/getting-started" },
          { text: "Quick Start", link: "/guide/quick-start" },
        ],
      },
      {
        text: "Core Concepts",
        items: [
          { text: "Log Levels", link: "/guide/log-levels" },
          { text: "Configuration", link: "/guide/configuration" },
          { text: "Hot Reload", link: "/guide/hot-reload" },
          { text: "Colors & Styling", link: "/guide/colors" },
          { text: "Sinks", link: "/guide/sinks" },
          { text: "Formatting", link: "/guide/formatting" },
          { text: "MessagePack Binary", link: "/guide/msgpack" },
          { text: "Custom Levels", link: "/guide/custom-levels" },
        ],
      },
      {
        text: "Core Features",
        items: [
          { text: "File Rotation", link: "/guide/rotation" },
          { text: "JSON Logging", link: "/guide/json" },
          { text: "Context Binding", link: "/guide/context" },
          { text: "Callbacks", link: "/guide/callbacks" },
          { text: "Source Location", link: "/guide/source-location" },
          { text: "Stack Traces", link: "/guide/stack-traces" },
        ],
      },
      {
        text: "Advanced Features",
        items: [
          { text: "Async Logging", link: "/guide/async" },
          { text: "Compression", link: "/guide/compression" },
          { text: "Memory-Mapped Sinks", link: "/guide/mmap" },
          { text: "Thread Pool", link: "/guide/thread-pool" },
          { text: "Scheduler", link: "/guide/scheduler" },
          { text: "Invoke System", link: "/guide/invoke" },
          { text: "Compile-Time Settings", link: "/guide/compile-time" },
          { text: "Network Logging", link: "/guide/network-logging" },
        ],
      },
      {
        text: "System & Operations",
        items: [
          { text: "Crash & Panic Handler", link: "/guide/crash-handler" },
        ],
      },
      {
        text: "Enterprise Features",
        items: [
          { text: "Filtering", link: "/guide/filtering" },
          { text: "Sampling", link: "/guide/sampling" },
          { text: "Redaction", link: "/guide/redaction" },
          { text: "Metrics", link: "/guide/metrics" },
          { text: "Distributed Tracing", link: "/guide/tracing" },
          { text: "Distributed Systems", link: "/guide/distributed" },
          { text: "Telemetry (OpenTelemetry)", link: "/guide/telemetry" },
          { text: "Tamper-Evident Chaining", link: "/guide/tamper-evident" },
          { text: "Customizations", link: "/guide/customizations" },
          { text: "Allocator Usage", link: "/guide/arena-allocation" },
        ],
      },
      {
        text: "API Reference",
        items: [
          { text: "Logger", link: "/api/logger" },
          { text: "Config", link: "/api/config" },
          { text: "Distributed Config", link: "/api/distributed" },
          { text: "Level", link: "/api/level" },
          { text: "addSink Reference", link: "/api/add-sink" },
          { text: "Sink", link: "/api/sink" },
          { text: "Formatter", link: "/api/formatter" },
          { text: "Rotation", link: "/api/rotation" },
          { text: "Invoke", link: "/api/invoke" },
          { text: "Filter", link: "/api/filter" },
          { text: "Sampler", link: "/api/sampler" },
          { text: "Redactor", link: "/api/redactor" },
          { text: "Metrics", link: "/api/metrics" },
          { text: "Telemetry", link: "/api/telemetry" },
          { text: "Network", link: "/api/network" },
          { text: "Record", link: "/api/record" },
          { text: "Async Queue", link: "/api/async" },
          { text: "Compression", link: "/api/compression" },
          { text: "Thread Pool", link: "/api/thread-pool" },
          { text: "Scheduler", link: "/api/scheduler" },
          { text: "Constants", link: "/api/constants" },
          { text: "Callbacks", link: "/api/callbacks" },
          { text: "Customizations", link: "/api/customizations" },
          { text: "Utils", link: "/api/utils" },
        ],
      },
      {
        text: "Code Examples",
        items: [
          { text: "Basic Usage", link: "/examples/basic" },
          { text: "File Logging", link: "/examples/file-logging" },
          { text: "Rotation", link: "/examples/rotation" },
          { text: "JSON Logging", link: "/examples/json" },
          { text: "JSON Extended", link: "/examples/json-extended" },
          { text: "Invoke System", link: "/examples/invoke" },
          { text: "Custom Colors", link: "/examples/custom-colors" },
          { text: "Custom Theme", link: "/examples/custom-theme" },
          { text: "Color Control", link: "/examples/color-control" },
          { text: "Context", link: "/examples/context" },
          { text: "Callbacks", link: "/examples/callbacks" },
          { text: "Async Logging", link: "/examples/async-logging" },
          { text: "Network Logging", link: "/examples/network-logging" },
          { text: "Advanced Config", link: "/examples/advanced-config" },

          { text: "Module Levels", link: "/examples/module-levels" },
          { text: "Custom Levels Full", link: "/examples/custom-levels-full" },
          { text: "Sink Formats", link: "/examples/sink-formats" },
          { text: "Serialization Formats", link: "/examples/formats" },
          { text: "Formatted Logging", link: "/examples/formatted-logging" },
          { text: "Time Formatting", link: "/examples/time" },
          { text: "Filtering", link: "/examples/filtering" },
          { text: "Sampling", link: "/examples/sampling" },
          { text: "Redaction", link: "/examples/redaction" },
          { text: "Metrics", link: "/examples/metrics" },
          { text: "Tracing", link: "/examples/tracing" },
          { text: "Telemetry", link: "/examples/telemetry" },
          { text: "Distributed Logging", link: "/examples/distributed" },
          { text: "Compression", link: "/examples/compression" },
          { text: "Thread Pool", link: "/examples/thread-pool" },
          { text: "Scheduler", link: "/examples/scheduler" },
          { text: "Dynamic Path", link: "/examples/dynamic-path" },
          { text: "Sink Write Modes", link: "/examples/write-modes" },
          { text: "Append/Overwrite", link: "/examples/append-overwrite" },
          { text: "Production Config", link: "/examples/production-config" },
          { text: "Filter Advanced", link: "/examples/filter-advanced" },
          { text: "Formatter Advanced", link: "/examples/formatter-advanced" },
          { text: "Sink Advanced", link: "/examples/sink-advanced" },
          { text: "Redaction Advanced", link: "/examples/redaction-advanced" },
          { text: "Crash Handler", link: "/examples/crash-handler" },
          { text: "Hot Reload", link: "/examples/hot-reload" },
            { text: "Memory Mapped (mmap)", link: "/examples/mmap" },
            { text: "Context Filtering", link: "/examples/context-filter" },
            { text: "Customizations", link: "/examples/customizations" },
            { text: "Allocator Usage", link: "/examples/allocator-strategies" },
            { text: "Advanced Features", link: "/examples/advanced-features" },
            { text: "Advanced Async", link: "/examples/async-advanced" },
            { text: "Color Options", link: "/examples/color-options" },
            { text: "Color Modes", link: "/examples/color-modes" },
            { text: "Compression Demo", link: "/examples/compression-demo" },
            { text: "Minimal Compression", link: "/examples/compression-minimal" },
            { text: "Config Presets", link: "/examples/config-presets" },
            { text: "Distributed JSON", link: "/examples/distributed-json" },
            { text: "JSON Logging", link: "/examples/json-logging" },
            { text: "Mmap Sink", link: "/examples/mmap-sink" },
            { text: "Advanced Network", link: "/examples/network-advanced" },
            { text: "Network Send Helpers", link: "/examples/network-send-helpers" },
            { text: "Pipeline Controls", link: "/examples/pipeline-controls" },
            { text: "Redaction Truncate", link: "/examples/redaction-truncate" },
            { text: "Rotation Helpers", link: "/examples/rotation-helpers" },
            { text: "Key Sampling", link: "/examples/sampling-key" },
            { text: "Sink Write Modes", link: "/examples/sink-write-modes" },
            { text: "Telemetry Metrics Export", link: "/examples/telemetry-metrics-export" },
            { text: "Telemetry Metric Names", link: "/examples/telemetry-metric-names" },
            { text: "Minimal Telemetry", link: "/examples/telemetry-mini" },
            { text: "Tamper-Evident Chaining", link: "/examples/tamper-evident" },
            { text: "Stack Traces", link: "/examples/stack-traces" },
            { text: "Runtime Config Override", link: "/examples/runtime-config-override" },
        ],
      },
    ],

    socialLinks: [
      { icon: "github", link: "https://github.com/muhammad-fiaz/logly.zig" },
    ],

    footer: {
      message: "Released under the MIT License.",
      copyright: `Copyright © 2025-${new Date().getFullYear()} Muhammad Fiaz`,
        },

    search: {
      provider: "local",
    },

    editLink: {
      pattern:
        "https://github.com/muhammad-fiaz/logly.zig/edit/main/docs/:path",
      text: "Edit this page on GitHub",
    },

    lastUpdated: {
      text: "Last updated",
      formatOptions: {
        dateStyle: "medium",
        timeStyle: "short",
      },
    },
  },
});
