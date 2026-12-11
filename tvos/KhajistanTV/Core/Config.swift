import Foundation

/// Where the app talks to. Everything here is public by design: the anon key is the same
/// literal the site ships in scripts/kj-chrome.js (payload role "anon"), so it grants a
/// signed-out visitor nothing a browser does not already have. No other key belongs here.
enum KJConfig {
    /// Where sign-in lives, as this app's bar names it. Shared messages name it through this;
    /// the phone app's own Config says Library.
    static let signInDoor = "Account"

    static let site = URL(string: "https://khajistan-archive.pages.dev")!
    /// The database, directly or by the site's /sb/ proxy where its host cannot be reached (SupabaseRoute).
    static var supabase: URL { SupabaseRoute.base }
    static let anonKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InFvanlzZWdlZGR6dHN4ZG1oamZiIiwicm9sZSI6ImFub24iLCJpYXQiOjE2Nzc1MjM5MjQsImV4cCI6MTk5MzA5OTkyNH0.iz8hhr1TYYLWk9HyI0b_yxqlzGJgyuXKsBO_2_kuQ94"
    static let streamHost = "customer-0svgnorro16tedsf.cloudflarestream.com"
    static let userAgent = "KhajistanTV/1.0 (tvOS)"
    /// The shop's Storefront API (scripts kj-storefront-config.js): the permanent Shopify host and
    /// its public, read-and-cart-only Storefront token, which the website ships to every visitor.
    static let storefrontDomain = "khajistan.myshopify.com"
    static let storefrontToken = "6067a42799481881942ce2cf6dd32635"
    static let previewUser = "khajistan"
    static let keychainService = "com.khajistan.tv"
}

/// URL building shared by the Core files.
enum KJURL {
    /// Pages redirects .html requests to extensionless URLs. Foundation drops Basic auth on
    /// that redirect, so protected site pages must be requested at their final URL directly.
    /// Local fixtures and every other origin keep their original paths.
    static func canonicalSitePage(_ url: URL) -> URL {
        guard url.scheme == KJConfig.site.scheme, url.host == KJConfig.site.host,
              url.port == nil || url.port == 443, url.user == nil, url.password == nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath.hasSuffix(".html") else { return url }
        // A directory index is served at its folder: /about/index.html -> /about/ (CodeRabbit, 2026-12-11).
        let path = parts.percentEncodedPath
        parts.percentEncodedPath = path.hasSuffix("/index.html") ? String(path.dropLast(10)) : String(path.dropLast(5))
        return parts.url ?? url
    }

    /// Percent-encodes everything except RFC 3986 unreserved characters, so `+`, `&`, `=`,
    /// `#` and `/` inside an opaque id can never be read as query syntax. `URLQueryItem`
    /// leaves some of those alone, which is why it is not used for ids.
    static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// An absolute path ("/data/x.json", never "//host/x" or a full URL) placed on the site
    /// origin. A path that names another host is a nil, not a redirect of the app.
    static func sitePath(_ reference: String) -> URL? {
        guard reference.hasPrefix("/"), !reference.hasPrefix("//"),
              var parts = URLComponents(string: reference) else { return nil }
        parts.scheme = KJConfig.site.scheme
        parts.host = KJConfig.site.host
        return parts.url
    }
}
