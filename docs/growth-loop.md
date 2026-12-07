# Growth loop — ytmd

ytmd is local, accountless, and model-free. There is no social graph to fake. The native share unit is **an agent skill that travels with a repo**, not a referral code.

## 1. Loop type

**Product loop** (repo-borne skill), not viral invites, not a content mill, not sales.

## 2. Why this one

- **Viral (invite):** no multiplayer surface. Captions stay on disk.
- **Content:** a demo helps once; it does not compound inside the product.
- **Sales:** no buyer, no seat.
- **Product:** coding agents already copy skills through git. One engineer adding ytmd to a repo is how Pi/Claude skills actually spread.

The trigger is already the job: someone pastes a YouTube URL into an agent. The missing hop is that the *next* agent in that repo has the skill without a blog post.

## 3. Mechanics

1. **Trigger:** engineer needs a talk applied to this codebase.
2. **Action:** `ytmd skill --agent all` (global) or a project install that writes `.agents/skills/ytmd` + a one-line AGENTS.md pointer.
3. **Value:** cited, budgeted evidence in the same session (map → read/context → timestamps).
4. **Share:** the skill file and “paste a YouTube URL” line ship in the repo.
5. **New user:** teammate or downstream fork opens the repo in Pi/Claude/Codex; skill is already there.
6. **Repeat:** they add it to the next repo they own.

Do not watermark every transcript dump. The share is the skill, not spam in captions.

## 4. Metric

**Repos that contain a ytmd skill file or AGENTS.md ytmd pointer, per week.**

Proxy until that is countable: GitHub code search hits for `name: ytmd` in SKILL.md, plus clones of gvkhosla/ytmd. Stars are vanity. Activation is still “first cited answer on a real video.”

## 5. Smallest test (one week)

Ship `ytmd skill --project` (or `--dir .`) that copies the packaged SKILL.md into `.agents/skills/ytmd/` and appends one AGENTS.md line if the file exists.

Then add it to **one** of your own public repos that already gets agent traffic (open-cli or ytmd itself). Do not post five Discords first.

Pass: a stranger’s agent session in that repo runs ytmd without a separate install lecture. Fail: only you use the project skill.

## 6. After the test

If the pointer works, record the 60-second demo (`docs/demo.md`) and post it **once** in the Pi or Claude Code community as proof, not as the loop.

Do not add accounts, leaderboards, or “share to unlock.”
