import Foundation

@main
struct InboxChecks {
    static func main() async throws {
        let apple = "UCE_M8A5yxnLfW0KghEeajjw"
        let other = "UCabcdefghijklmnopqrstuv"
        precondition(PublicChannelFeed.channelID(" \(apple)\n") == apple)
        precondition(PublicChannelFeed.channelID("https://www.youtube.com/channel/\(apple)/?si=share") == apple)
        for link in [
            "https://youtube.com.evil.example/channel/\(apple)",
            "https://youtube.com@evil.example/channel/\(apple)",
            "https://none@youtube.com/channel/\(apple)",
            "http://www.youtube.com/channel/\(apple)",
            "https://www.youtube.com/channel/\(apple)/videos",
            "https://www.youtube.com/@apple",
            "https://www.youtube.com/watch?v=6_BcCthVvb8",
        ] {
            precondition(PublicChannelFeed.channelID(link) == nil, link)
        }

        func entry(_ id: String, _ date: String, channel: String = apple) -> String {
            """
            <entry><yt:videoId>\(id)</yt:videoId><yt:channelId>\(channel)</yt:channelId>
            <title>Ideas &amp; tests</title><published>\(date)</published>
            <media:group><media:title>Not the title</media:title></media:group>
            <link rel="alternate" href="https://elsewhere.test/"/>
            </entry>
            """
        }
        let feedXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:yt="http://www.youtube.com/xml/schemas/2015"
              xmlns:media="http://search.yahoo.com/mrss/">
        <title>Public channel</title>
        \(entry("B8vBySs1oqg", "2026-12-02T14:00:58+00:00"))
        \(entry("xyzABCDEFGH", "2026-12-01T10:20:30Z"))
        \(entry("ABCDEFGHIJK", "2026-11-02T14:00:58Z"))
        \(entry("abcdefghijk", "2026-12-05T00:00:00Z"))
        \(entry("not/videoid", "2026-12-03T00:00:00Z"))
        \(entry("ABCDEFGHIJL", "2026-12-03T00:00:00Z", channel: other))
        \(entry("ABCDEFGHIJM", "no timestamp"))
        </feed>
        """
        let feed = try PublicChannelFeed.parse(Data(feedXML.utf8), channelID: apple)
        precondition(feed.title == "Public channel")
        precondition(feed.videos.count == 4)
        precondition(feed.videos[0].title == "Ideas & tests")
        precondition(feed.videos[0].channel == feed.title)
        precondition(feed.videos[0].url.absoluteString == "https://www.youtube.com/watch?v=B8vBySs1oqg")
        let iso = ISO8601DateFormatter()
        let since = iso.date(from: "2026-11-26T14:00:58Z")!
        let now = iso.date(from: "2026-12-03T14:00:58Z")!
        let recent = PublicChannelFeed.recent([feed, feed], since: since, now: now)
        precondition(recent.map(\.id) == ["B8vBySs1oqg", "xyzABCDEFGH"])
        let doctype = #"<!DOCTYPE feed [<!ENTITY file SYSTEM "file:///etc/hosts">]>"#
        for bad in ["not xml", feedXML.replacingOccurrences(of: "</feed>", with: ""), doctype + feedXML] {
            precondition((try? PublicChannelFeed.parse(Data(bad.utf8), channelID: apple)) == nil)
        }
        let suggested = SuggestedChannel.all.map(\.id)
        precondition(!suggested.isEmpty && suggested.count <= PublicChannelFeed.maximumChannels)
        precondition(Set(suggested).count == suggested.count)
        precondition(suggested.allSatisfy { PublicChannelFeed.channelID($0) == $0 })
        // yt-dlp listing fallback, used when the RSS feed endpoint fails.
        let listing = """
        {"id": "\(apple)", "channel": "Public channel", "channel_id": "\(apple)", "entries": [
          {"id": "B8vBySs1oqg", "title": "Newest", "timestamp": 1796688000},
          {"id": "bad/id", "title": "Skipped", "timestamp": 1796688000},
          {"id": "xyzABCDEFGH", "title": "No date"},
          {"id": "ABCDEFGHIJK", "title": "Older", "timestamp": 1796428800}
        ]}
        """
        let listed = try PublicChannelFeed.parseListing(Data(listing.utf8), channelID: apple)
        precondition(listed.title == "Public channel")
        precondition(listed.videos.map(\.id) == ["B8vBySs1oqg", "ABCDEFGHIJK"])
        precondition(listed.videos[0].published == Date(timeIntervalSince1970: 1796688000))
        let wrongChannel = listing.replacingOccurrences(of: "\"channel_id\": \"\(apple)\"", with: "\"channel_id\": \"UCxxxxxxxxxxxxxxxxxxxxxx\"")
        precondition((try? PublicChannelFeed.parseListing(Data(wrongChannel.utf8), channelID: apple)) == nil)
        precondition((try? PublicChannelFeed.parseListing(Data("{}".utf8), channelID: apple)) == nil)
        precondition(PublicChannelFeed.listingArguments(apple).contains("--ignore-config"))
        precondition(PublicChannelFeed.listingArguments(apple).last == "https://www.youtube.com/channel/\(apple)/videos")
        print("Inbox checks passed: channel IDs, suggested channels, JSON limits, XML, titles, canonical links, recent results and the yt-dlp listing fallback.")
        if CommandLine.arguments.contains("--live") {
            let publicFeed = try await PublicChannelFeed.fetch(apple)
            precondition(publicFeed.title == "Apple" && !publicFeed.videos.isEmpty)
            print("Live public feed: \(publicFeed.title), \(publicFeed.videos.count) uploads")
            for channel in SuggestedChannel.all {
                let feed = try await PublicChannelFeed.fetch(channel.id)
                precondition(!feed.videos.isEmpty, channel.name)
                print("Live suggested feed: \(feed.title), \(feed.videos.count) uploads")
            }
        }
    }
}
