## Does saving a bundle keep its contents out of the agent’s context?

**No, not by itself.** Applying an idea from the [Manus context engineering talk at 15:54](https://www.youtube.com/watch?v=6_BcCthVvb8&t=954s) to ytmd uncovered an easy mistake: a tool can write its result to disk *and still print it*. The talk describes keeping a path instead of a long content field. The following is our adaptation, not a claim the speakers made about ytmd.

**Repo evidence:** [ytmd’s bundle writer](https://github.com/gvkhosla/ytmd/blob/11917b648ab3e3d1d6f036ccdc3c9ec4079b27e7/ytmd#L1450-L1456) attaches the saved path to the response. In a fresh library we imported the talk’s available English auto-captions and queried `path`. The saved JSON was 18,226 bytes. Standard output was another 18,324 bytes, including nine evidence items. Those are bytes, not tokens; paths and captions can change the exact counts.

**Decision:** when the agent only needs a handoff, redirect successful stdout and keep the known path. Don't change the CLI default: callers that want inline evidence still need it. Keep stderr and the exit status so a failed write isn't mistaken for a successful handoff.

```sh
# With ytmd installed; uses a new library, not your existing captions.
export YTMD_DIR="$(mktemp -d)"
ytmd add 'https://www.youtube.com/watch?v=6_BcCthVvb8' --json >/dev/null &&
ytmd bundle 6_BcCthVvb8 --query path --out "$YTMD_DIR/talk.json" --json >/dev/null &&
ytmd verify "$YTMD_DIR/talk.json" --json
```

To reproduce the comparison, redirect the bundle command to `"$YTMD_DIR/stdout.json"` rather than `/dev/null`, then compare both files with `wc -c`. Verification returned `ok: true` in the measured run. This checks the saved evidence against the local source; it doesn't establish that path-only handoffs improve agent answers. If an agent immediately reads the whole file again, the proposed saving disappears. This example uses selected passages, not a full-video review.

## Try this on your repo: ten-person pilot

Bring a captioned technical talk, a repo you can inspect locally, and Pi, Codex, or Claude Code. Set aside 30 minutes. **To volunteer, comment “interested” and name your agent on the pilot issue.** Don't post a private repo, transcripts, contact details, or proprietary code.

[Set up ytmd](https://gvkhosla.github.io/ytmd/#install), then ask your agent: “Does the advice in [video] apply to [decision] in this repo? Show one timestamp, one code reference, and the smallest test that could change the decision. Don't edit anything.” A justified no-change decision counts. Missing captions or an installation failure are useful findings too.
