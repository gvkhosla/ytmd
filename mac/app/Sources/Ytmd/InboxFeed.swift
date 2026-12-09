import Foundation

struct InboxVideo: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let channelID: String
    let channel: String
    let published: Date

    var url: URL {
        // The parser only accepts an 11-character YouTube identifier.
        URL(string: "https://www.youtube.com/watch?v=\(id)")!
    }

    var thumbnail: URL { InboxVideo.thumbnail(id) }

    static func thumbnail(_ id: String) -> URL {
        URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg")!
    }
}

/// One-click channels offered on the empty Inbox. Stored as channel IDs, so
/// following one needs no handle lookup; each was resolved from its @handle.
struct SuggestedChannel: Identifiable, Equatable, Sendable {
    let id: String
    let name: String

    static let all: [SuggestedChannel] = [
        SuggestedChannel(id: "UCsBjURrPoezykLs9EqgamOA", name: "Fireship"),
        SuggestedChannel(id: "UCYO_jab_esuFRV4b17AJtAw", name: "3Blue1Brown"),
        SuggestedChannel(id: "UCXUPKJO5MZQN11PqgIvyuvQ", name: "Andrej Karpathy"),
        SuggestedChannel(id: "UCJIfeSCssxSC_Dhc5s7woww", name: "Lex Clips"),
    ]
}

struct PublicChannelFeed: Equatable, Sendable {
    let id: String
    let title: String
    let videos: [InboxVideo]

    static let maximumChannels = 12

    /// A channel ID or canonical /channel/ URL. Handles are deliberately not
    /// resolved through HTML or private YouTube endpoints.
    static func channelID(_ text: String) -> String? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if validChannelID(input) { return input }
        guard let url = URLComponents(string: input),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil,
              url.path.hasPrefix("/channel/") else { return nil }
        var id = String(url.path.dropFirst("/channel/".count))
        if id.hasSuffix("/") { id.removeLast() }
        return validChannelID(id) ? id : nil
    }

    static func validChannelID(_ id: String) -> Bool {
        id.hasPrefix("UC") && validIdentifier(id, length: 24)
    }

    fileprivate static func validIdentifier(_ id: String, length: Int) -> Bool {
        id.utf8.count == length && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func recent(_ feeds: [PublicChannelFeed], since: Date, now: Date) -> [InboxVideo] {
        var seen = Set<String>()
        return feeds.flatMap(\.videos)
            .filter { $0.published >= since && $0.published <= now }
            .sorted { $0.published == $1.published ? $0.id < $1.id : $0.published > $1.published }
            .filter { seen.insert($0.id).inserted }
    }

    /// Turns what people actually copy — `@handle`, a channel URL, or a video
    /// URL — into a channel ID. Only YouTube pages are fetched, without cookies.
    static func resolveChannel(_ text: String) async throws -> String {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = channelID(input) { return id }
        let page: URL
        if input.hasPrefix("@"), input.count > 1, !input.contains("/") {
            guard let url = URL(string: "https://www.youtube.com/" + (input.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? input)) else { throw InboxFeedError.invalidChannel }
            page = url
        } else if var parts = URLComponents(string: input.contains("://") ? input : "https://" + input),
                  let host = parts.host?.lowercased(),
                  ["youtube.com", "www.youtube.com", "m.youtube.com", "youtu.be"].contains(host) {
            parts.scheme = "https"
            if host == "youtu.be" {
                parts.host = "www.youtube.com"
                parts.queryItems = [URLQueryItem(name: "v", value: String(parts.path.dropFirst()))]
                parts.path = "/watch"
            } else {
                parts.host = "www.youtube.com"
            }
            guard let url = parts.url else { throw InboxFeedError.invalidChannel }
            page = url
        } else {
            throw InboxFeedError.invalidChannel
        }
        let html = try await fetchPage(page)
        let watch = page.path == "/watch" || page.path.hasPrefix("/shorts/") || page.path.hasPrefix("/live/")
        // On channel pages the canonical link names the channel. On video pages
        // the owner's ID is the most frequent channelId in the page data.
        if !watch, let id = firstMatch(#"<link rel="canonical" href="https://www\.youtube\.com/channel/(UC[A-Za-z0-9_-]{22})""#, in: html) {
            return id
        }
        if let id = firstMatch(#"<meta itemprop="channelId" content="(UC[A-Za-z0-9_-]{22})""#, in: html) { return id }
        let counts = allMatches(#""channelId":"(UC[A-Za-z0-9_-]{22})""#, in: html).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        if let id = counts.max(by: { $0.value < $1.value })?.key { return id }
        if let id = firstMatch(#""externalId":"(UC[A-Za-z0-9_-]{22})""#, in: html) { return id }
        throw InboxFeedError.unavailable
    }

    private static func fetchPage(_ url: URL) async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host?.hasSuffix("youtube.com") == true else { throw InboxFeedError.unavailable }
        return String(decoding: data.prefix(4_000_000), as: UTF8.self)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        allMatches(pattern, in: text, limit: 1).first
    }

    private static func allMatches(_ pattern: String, in text: String, limit: Int = 200) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).prefix(limit).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    static func fetch(_ id: String) async throws -> Self {
        guard validChannelID(id),
              let url = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(id)") else {
            throw InboxFeedError.invalidChannel
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse,
              http.url?.host == "www.youtube.com", http.url?.scheme == "https",
              http.statusCode == 200 else { throw InboxFeedError.unavailable }
        guard http.expectedContentLength <= 1_000_000 else { throw InboxFeedError.invalidFeed }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_000_000 else { throw InboxFeedError.invalidFeed }
            data.append(byte)
        }
        return try parse(data, channelID: id)
    }

    /// Arguments for yt-dlp's flat listing of a channel's /videos tab, used
    /// when YouTube's RSS feed fails (it returns 404/503 for hours at a time).
    /// One request, no cookies, no config; dates are approximate (day).
    static func listingArguments(_ id: String) -> [String] {
        ["--ignore-config", "--no-warnings", "--flat-playlist", "--playlist-items", "1:15",
         "--extractor-args", "youtubetab:approximate_date", "--socket-timeout", "10",
         "--dump-single-json", "--", "https://www.youtube.com/channel/\(id)/videos"]
    }

    static func parseListing(_ data: Data, channelID: String) throws -> Self {
        guard validChannelID(channelID) else { throw InboxFeedError.invalidChannel }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["entries"] as? [[String: Any]] else { throw InboxFeedError.invalidFeed }
        if let listed = (root["channel_id"] as? String) ?? (root["id"] as? String), listed != channelID {
            throw InboxFeedError.invalidFeed
        }
        let title = ((root["channel"] as? String) ?? (root["uploader"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw InboxFeedError.invalidFeed }
        var videos: [InboxVideo] = []
        for entry in entries.prefix(30) {
            guard let id = entry["id"] as? String, validIdentifier(id, length: 11),
                  let name = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let stamp = (entry["timestamp"] as? NSNumber)?.doubleValue ?? (entry["release_timestamp"] as? NSNumber)?.doubleValue
            else { continue }
            videos.append(InboxVideo(id: id, title: String(name.prefix(600)), channelID: channelID,
                                     channel: title, published: Date(timeIntervalSince1970: stamp)))
        }
        guard !videos.isEmpty else { throw InboxFeedError.invalidFeed }
        return Self(id: channelID, title: title, videos: videos)
    }

    static func parse(_ data: Data, channelID: String) throws -> Self {
        guard validChannelID(channelID) else { throw InboxFeedError.invalidChannel }
        guard data.count <= 1_000_000,
              let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE") else { throw InboxFeedError.invalidFeed }
        let reader = AtomReader(channelID: channelID)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), reader.validRoot, !reader.title.isEmpty else { throw InboxFeedError.invalidFeed }
        return Self(id: channelID, title: reader.title, videos: reader.videos)
    }
}

enum InboxFeedError: LocalizedError {
    case invalidChannel, unavailable, invalidFeed, alreadyFollowing, tooMany

    var errorDescription: String? {
        switch self {
        case .alreadyFollowing: "You already follow this channel."
        case .tooMany: "You can follow up to \(PublicChannelFeed.maximumChannels) channels. Unfollow one first."
        case .invalidChannel: "Paste a channel @handle, a channel link, or a link to any of its videos."
        case .unavailable: "YouTube didn’t return a public feed for this channel. Check the link or try again later."
        case .invalidFeed: "YouTube returned a feed ytmd couldn’t read."
        }
    }
}

private final class AtomReader: NSObject, XMLParserDelegate {
    private static let atom = "http://www.w3.org/2005/Atom"
    private static let youtube = "http://www.youtube.com/xml/schemas/2015"
    private let channelID: String
    private let iso = ISO8601DateFormatter()
    private var depth = 0
    private var inEntry = false
    private var capture: Field?
    private var buffer = ""
    private var candidate = Entry()

    private enum Field { case channelTitle, videoTitle, videoID, videoChannel, published }
    private struct Entry {
        var id = ""
        var title = ""
        var channelID = ""
        var published: Date?
    }

    private(set) var validRoot = false
    private(set) var title = ""
    private(set) var videos: [InboxVideo] = []

    init(channelID: String) { self.channelID = channelID }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI ns: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        depth += 1
        switch (depth, ns, name) {
        case (1, Self.atom, "feed"): validRoot = true
        case (2, Self.atom, "title"): capture = .channelTitle
        case (2, Self.atom, "entry"): inEntry = true; candidate = Entry()
        case (3, Self.atom, "title") where inEntry: capture = .videoTitle
        case (3, Self.atom, "published") where inEntry: capture = .published
        case (3, Self.youtube, "videoId") where inEntry: capture = .videoID
        case (3, Self.youtube, "channelId") where inEntry: capture = .videoChannel
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capture != nil, buffer.count < 600 { buffer += String(string.prefix(600 - buffer.count)) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI ns: String?, qualifiedName qName: String?) {
        if let field = capture, (field == .channelTitle ? depth == 2 : depth == 3) {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            switch field {
            case .channelTitle: title = text
            case .videoTitle: candidate.title = text
            case .videoID: candidate.id = text
            case .videoChannel: candidate.channelID = text
            case .published: candidate.published = iso.date(from: text)
            }
            capture = nil
            buffer = ""
        }
        if depth == 2, ns == Self.atom, name == "entry" {
            inEntry = false
            if candidate.channelID == channelID,
               PublicChannelFeed.validIdentifier(candidate.id, length: 11),
               !candidate.title.isEmpty, let published = candidate.published {
                videos.append(InboxVideo(id: candidate.id, title: candidate.title, channelID: channelID,
                                         channel: title, published: published))
            }
        }
        depth -= 1
    }
}
