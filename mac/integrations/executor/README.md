# Private beta: pick channels from YouTube subscriptions

This optional Executor app requests only `youtube.readonly` and exposes a single read query for the current user's subscriptions. It has no application storage. It does not retrieve Watch History, captions, or the personalized Home feed.

1. Deploy these two source files as an app in your Executor workspace. In its **Accounts** tab, connect the **YouTube subscriptions (read-only)** account. Hosted testing reported that a Google Web OAuth client is required: enable YouTube Data API v3 and register the exact redirect URI Executor shows. Enter the client details only in Executor's secure form. Never put them into the Mac app or a channel file.
2. Run the app's `subscriptions` query. If necessary, pass its `nextPageToken` as `pageToken` for another page. Pick only the channels you want in your Inbox.
3. Save a JSON file like `{"channels":["UCE_M8A5yxnLfW0KghEeajjw"]}`. Open **Inbox → Import a channel list…** in ytmd. It accepts up to 12 public channel IDs (including channels already followed) and doesn't import Google credentials or account metadata.

The Mac app refreshes the selected public feeds directly. It does not call Executor, hold its credentials, or automatically sync your subscriptions. OAuth and live authenticated API calls require a connected test account and haven't been verified end to end.
