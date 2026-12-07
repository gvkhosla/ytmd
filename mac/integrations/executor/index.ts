import { array, bearer, decodeJson, defineApp, defineProvider, oauth2, object, query, router, string } from "apps";

const google = defineProvider({
  name: "YouTube subscriptions (read-only)",
  hosts: ["youtube.googleapis.com"],
  auth: {
    oauth: oauth2({
      discover: "https://accounts.google.com",
      scopes: ["https://www.googleapis.com/auth/youtube.readonly"],
      authorizationParams: { access_type: "offline", prompt: "consent" },
      request: ({ access_token }) => bearer(access_token),
      clientGuide: "If Executor asks for a client, enable YouTube Data API v3 in a Google Cloud project and configure a Web OAuth client with the redirect URL shown here. Use only the YouTube read-only scope.",
    }),
  },
});

const Page = object({
  nextPageToken: string().optional(),
  items: array(object({
    snippet: object({
      title: string(),
      resourceId: object({ channelId: string() }),
    }),
  })),
});

export default defineApp({ user: { accounts: { google } } }, {
  tools: router({
    subscriptions: query({
      description: "List one page of your own YouTube subscriptions. Select channels yourself; the Mac app imports a JSON object with a channels array of selected IDs.",
      input: object({ pageToken: string().optional() }),
      output: object({
        channels: array(object({ id: string(), title: string() })),
        nextPageToken: string().optional(),
      }),
    }, async (ctx, { pageToken }) => {
      if (pageToken && pageToken.length > 1024) throw new Error("Page token is too long");
      const url = new URL("https://youtube.googleapis.com/youtube/v3/subscriptions");
      url.search = new URLSearchParams({
        part: "snippet",
        mine: "true",
        maxResults: "50",
        fields: "nextPageToken,items(snippet(title,resourceId(channelId))",
        ...(pageToken && { pageToken }),
      }).toString();
      const page = await decodeJson(await ctx.fetch(url.toString(), {
        method: "GET",
        headers: ctx.user.accounts.google.headers(),
        signal: ctx.signal,
        redirect: "error",
      }), Page);
      return {
        channels: page.items.map(({ snippet }) => ({
          id: snippet.resourceId.channelId,
          title: snippet.title,
        })).filter(({ id }) => /^UC[A-Za-z0-9_-]{22}$/.test(id)),
        ...(page.nextPageToken && { nextPageToken: page.nextPageToken }),
      };
    }),
  }),
});
