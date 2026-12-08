# Making ytmd a real product

ytmd is a finished OSS mechanic: YouTube captions → cited evidence in an existing coding agent. That is not a company. Zero stars, zero forks, no observed users outside the founder.

## Known
- Local, model-free, captions-required. No account, no graph, no billing.
- TranscriptAPI / youtube-skills already sell “get the transcript.”
- PRODUCT.md forbids a browser app until the agent workflow is validated.

## Believed
- The job that could be a product is **apply this talk to this repo**, not **fetch a transcript**.
- The buyer is an engineer (or a tiny team) already living in Pi/Claude/Codex, not “YouTube power users.”

## Hoped
- If the skill rides git repos, teammates adopt it without a landing page.

## Bottleneck
Activation with strangers. More CLI surface will not create a product.

## Do not productize
- Hosted caption API (commodity)
- Whisper fallback (kills the positioning)
- Summarizer web app (you already refused this)
- Seats before anyone repeats the job

## Real product, if it exists
A paid or team habit: paste a talk → agent changes the codebase with timestamps. ytmd is the retrieval layer. The product is the applied change.

## Gate
Five people outside you run one video against one repo this week. Success = at least one comes back for a second video without you in the loop. Fail = keep it as a sharp OSS tool and stop calling it a startup.

## Decision, 2026-12-08
ytmd for Mac is the product; the CLI and skill are the engine and a power-user extra, not removed. The app does one job: follow up to 12 channels → daily digest with a verdict and gist → open a video, read its brief, watch from the key moment. Everything else is cut or hidden. The gate is unchanged: five people outside the founder use it, and at least one keeps coming back without prompting.
