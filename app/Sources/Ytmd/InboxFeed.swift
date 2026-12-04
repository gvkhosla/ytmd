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

    /// The private beta transfers only selected channel IDs, never a token,
    /// account identifier, or the user's full subscription list.
    static func importedChannels(from data: Data) throws -> [String] {
        struct Transfer: Decodable { let channels: [String] }
        guard data.count <= 4096,
              let file = try? JSONDecoder().decode(Transfer.self, from: data),
              (1...maximumChannels).contains(file.channels.count),
              file.channels.allSatisfy(validChannelID) else { throw InboxFeedError.invalidList }
        var seen = Set<String>()
        return file.channels.filter { seen.insert($0).inserted }
    }
}

enum InboxFeedError: LocalizedError {
    case invalidChannel, unavailable, invalidFeed, invalidList

    var errorDescription: String? {
        switch self {
        case .invalidChannel: "Use a public YouTube channel ID or a youtube.com/channel/… link. @handles aren’t supported in this preview."
        case .unavailable: "YouTube didn’t return a public feed for this channel. Check the link or try again later."
        case .invalidFeed: "YouTube returned a feed ytmd couldn’t read."
        case .invalidList: "Choose a JSON file with a channels array of up to \(PublicChannelFeed.maximumChannels) valid channel IDs."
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
