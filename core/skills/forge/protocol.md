# Forge Protocol

> Reference document for all art-type skills. Arts are skills that adopt a specialist persona and have a self-improving learning loop. Each art's SKILL.md references this protocol for shared pre-flight and post-flight steps.
>
> Path conventions: `<forge>` = the forge repo path; `<membrane>` = the harness's per-tool config directory (`~/.claude/` for Claude Code, `~/.bob/` for Bob, etc.); `<rules-file>` = the harness's global rules file (`~/.claude/CLAUDE.md` for Claude Code, `~/.bob/rules/00-forge.md` or `AGENTS.md` for Bob).

## What Is an Art?

An art is a skill with a specialist persona. It differs from a task skill in two ways:

1. **Persona** — the agent adopts a specialist identity (originator, architect, staff engineer, QA adversary) that changes *how* it thinks, not just *what* it does
2. **Self-improving loop** — it captures learnings after each run, which feed back into future runs via the forge learning cycle

Arts live in `core/skills/` alongside task skills. They deploy via the same `/forge` cycle — no separate infrastructure.

## Convention

Arts use minimal, spec-layer skill frontmatter (`name`, `description`) — the neutral source never carries harness-specific fields. The model tier is declared as a neutral HTML comment on the line after the frontmatter (`<!-- model: <tier> | <fan-out notes> -->`); `cast-deploy.sh` translates that hint into a real `model:` frontmatter field on the Claude copy at deploy time, while the cross-tool store at `~/.agents/skills/` stays frontmatter-clean (asserted by the `--verify` LEAK check). The art identity is declared in the SKILL.md body:

```markdown
> **Art** (learnings: `<name>-learnings.md`) — follow the [Forge Protocol](../forge/protocol.md) for pre-flight and post-flight.
```

The learnings filename tells the protocol which file to read during pre-flight and write to during post-flight.

The 150-line guidance for a SKILL.md applies to **arts**. The three orchestration skills (`/forge`, `/smith`, `/wedge`) carry an accepted ceiling of 400 lines post-scaffold-extraction, with the standing rule that any new multi-step payload in them lands as a sibling scaffold file, never inline.

## Pre-Flight (every art runs these before starting)

1. **Resolve forge path** from the harness's global rules file (e.g., `~/.claude/CLAUDE.md` `forge-path:` line for Claude Code, or the equivalent rules file for other harnesses, managed by `/forge`)
2. **Launch these reads in parallel** (all independent after forge path is resolved):
   - **Read accumulated learnings**: `<forge>/learnings/<learnings-file>` — skip if file doesn't exist yet (first run)
   - **Read project context**: the project's `AGENTS.md` (fall back to `CLAUDE.md` only in a project `/forge` has not migrated yet) for stack, conventions, and current state
   - **Read stack guide**: `<forge>/core/skills/forge/stack-guide.md` for tech reference — pay special attention to the **Logging Convention** section; all evaluative arts should validate projects against it
   - **Scan project structure** to understand the codebase layout
   - **Load web research cache**: read `memory/.web-cache.json` if it exists — use cached results for queries within their TTL (see Web Research Cache below)

### Delegation gate (pre-flight is bulk reading, not judgment)

Step 2's reads are the largest single block of context an art pulls in, and none of it requires the session model: it is *gathering*, and the judgment starts afterwards. When the harness supports per-spawn model selection, delegate the gathering rather than performing it.

Spawn one **low-effort sonnet-tier** subagent (haiku-tier where the harness offers it and the reads are purely mechanical) with the step-2 read list, and have it return a digest: the learnings that bear on this target, the project's stack and conventions, the stack-guide sections the target actually touches, and the structural map. The session model reads the digest and starts the art from there.

Two carve-outs, both deliberate:

- **A digest is not a substitute for evidence.** Where an art's own evidence script exists (`forge-scan.sh`, `plot-scan.sh`, `forge-purge-scan.sh`), that output is correctness-critical and reaches the judging model in full. Never route a script's evidence through a summarising leg — the existing learning against compressing single-agent triage input stands.
- **If the harness lacks subagents or per-spawn model selection**, read directly at the session model as before. The gate is an optimisation, not a precondition.

The reason this matters more than it looks: forge already knows to compress what feeds a *fan-out* (the multiplier learning). This is the same lever pointed at the orchestrator, whose own context is paid for at the highest tier in the run.

After pre-flight, proceed to the art's own `## Process` or `## Dimensions` section.

## Parallel Execution Principle

- **Parallel tool calls are the default** for independent reads, searches and scans: issue them in one message.
- **Subagent fan-out is for sizeable independent legs**: dimensions, sections, personas or passes that each carry their own rubric or tier. A leg that is a handful of tool calls stays inline, and narrow targets collapse their legs per Complexity Triage rule 5. Fan-out multiplies cost, and current models already delegate readily, so a skill names its legs and their tiers rather than urging more spawning.
- **Sync point**: when a downstream step depends on upstream results, name it ("After all legs return, ...").
- **Batch uncached web searches** into one parallel call.
- **Evidence-then-fan-out**: collect evidence once (script or reads), then fan the analysis out. Legs receive the evidence and never re-explore.

If your harness lacks parallel subagent spawning or per-spawn model selection, run the legs sequentially at your session model.

## Model Tiers

Fan-out is not just *where* work splits — it's *what strength of model* each leg runs on. The tier names `opus`, `sonnet`, `haiku`, `script`, and `local` are the neutral vocabulary: flow text says "spawn each dimension as a sonnet-tier subagent" or "run the merge at opus tier", and each harness maps tiers to its own models. A model above the `opus` tier may exist (Fable 5.1 sits above Opus); it is not a named tier, and no flow spawns it unless the user asks for it.

### Tier semantics

| Tier | Work class |
|------|-----------|
| `opus` | High-judgment work — orchestration decisions, creative generation, synthesis, final verdicts, reviewing sonnet output |
| `sonnet` | Implementation-to-spec and structured rubric-evaluation legwork |
| `haiku` | Mechanical LLM work — collation, formatting, template filling |
| `script` | Deterministic work that leaves the LLM entirely — a shell/CLI step, not a model |
| `local` | Code generation delegable to a local LLM via `llm-delegate.sh` — zero cost, reviewed by Claude |

**Claude binding of the top tier.** In Claude Code all three tiers deploy as exact model ids (`claude-opus-5-5`, `claude-sonnet-5-5`, `claude-haiku-5-5`), not floating aliases. A floating alias can resolve to a model outside an org's availableModels allowlist, and Claude Code then silently ignores the pin (measured 2026-09-28: a `sonnet`-pinned skill ran at the session model). The pins live in one place — `FORGE_OPUS_MODEL`, `FORGE_SONNET_MODEL`, and `FORGE_HAIKU_MODEL` in `cast-deploy.sh`, applied to injected skill frontmatter via `tier_to_model`. Where a per-spawn model control accepts an exact id, tier spawns pass the exact id; where it accepts only aliases, they fall back to the nearest alias.

### Class → tier map

- **Evaluative legwork** (dimensions, personas, passes) → sonnet, with security carve-outs at opus and the merge/verdict step wired at opus
- **Merge / consolidation / final verdict** → opus
- **Creative generation** (ideation, identity, synthesis) → opus
- **Implementation-to-spec** → sonnet, with a named opus review gate
- **Mechanical** → haiku
- **Deterministic** → script

### Rules

1. **Every fan-out instruction names the tier per spawned agent**, in tool-neutral wording ("sonnet-tier subagent", "at opus tier"). A tier that isn't named in the flow text at the spawn step doesn't bind.
2. **Every sonnet leg names its review gate.** Three gate classes qualify:
   - (a) an **opus merge/consolidation step** that dedups, challenges unevidenced findings, and owns the final verdict
   - (b) an **existing evaluative art pass** that covers the leg's output
   - (c) a **user-review gate** — only for low-stakes, fully-user-visible output, and only when the flow keeps that output fully visible to the user before it takes effect
3. **Sequential fallback**: every fan-out skill carries this sentence — "If your harness lacks parallel subagent spawning or per-spawn model selection, run these steps sequentially at your session model."
4. **Defer, don't downgrade**: when a conditional opus gate (a review that only fires sometimes) can't run at opus tier, defer the gated action and surface it to the user — never run the gate at a weaker tier and proceed.
5. **Ceiling rule — the top tier's output is a plan, not an artifact.** The class→tier map is a ceiling, not a floor. `inherit` means *the session model orchestrates*, never *the session model performs*: on a session running at the top tier, the session model reads what it needs to understand the problem, designs the solution, and writes the delegation brief — then every unit of implementation goes to a subagent at the tier that work actually needs. What it keeps is the design, the brief, the review of what comes back, and the verdict. What it never keeps is the artifact.

   The practical test is the tool it reaches for: **reading is how a top tier plans; writing is implementation, and implementation is delegated.** A top-tier session editing a file directly has skipped the delegation it exists to perform.

   A tier map with no ceiling silently becomes "whatever the session happens to be" — which is the most expensive model available rather than the right one, applied to work that did not need it.
6. **Prose names the tier; the parameter binds it.** A sentence like "spawn a sonnet-tier subagent" is tool-neutral documentation — it sets nothing. Wherever the harness exposes a per-spawn model control, the spawn must pass it explicitly (in Claude Code: the Agent tool's `model` parameter). If a flow step names a tier without a binding, the leg rides the session model and the tier is decorative. When auditing whether tiers actually bound, read the transcript's per-turn model, not the skill text.
7. **Delegation is the reliable lever; frontmatter is not a ceiling.** Two mechanisms are easy to conflate, and they behave differently. Both were measured on 2026-08-16, on a session running a tier above the work:

   - **A spawn's model parameter binds — in both directions, including downward.** Subagents spawned from a top-tier session ran on a bottom-tier model for the whole of their work. This is the mechanism to reach for whenever a leg should run below the session; it is not fragile, and it is not harness-specific in principle (any harness exposing per-spawn model selection behaves this way).
   - **A skill's `model:` frontmatter is never a ceiling and only sometimes a floor.** It never pulls a session below the session's model (measured 2026-08-16: every turn of a down-pinned skill, including the invocation turn, ran at the session model). It raises the model only on a user slash invocation. A model-initiated Skill-tool call runs at the session model, and a floating alias that resolves outside the availableModels allowlist is ignored (measured 2026-09-28).

   Consequence: on a cheap default session model, users invoke opus arts as slash commands. A flow that needs an art at opus from inside another skill spawns a subagent with an explicit model parameter (rule 6), never the Skill tool.

   The structural consequence: **a skill that does its work inline in the session runs at the session's tier, whatever its frontmatter says.** Invoking a mechanical task-skill from a top-tier session spends top-tier tokens on mechanical work. This is not a delegation failure — an inline skill invocation is not a delegation at all.

   So a skill that may be invoked from an arbitrary session has exactly two honest options for work below that session's tier: the user lowers the session model first, or **the skill delegates that work to a subagent with an explicit model parameter**. Prefer the second — it needs nothing from the user and is the mechanism proven to bind.

   And because the correction only reaches downward through delegation, **cheap-by-default beats downgrade-on-demand**: set the session model at the tier most work needs and escalate deliberately. A high default plus inline skills is the configuration that quietly spends the most.

   > **Measuring this**: per-spawn tiers cannot be confirmed from the main-session transcript alone — in Claude Code, subagent turns are written to a separate per-task transcript, so a main-session-only reading shows no cheap-tier turns even when every leg bound correctly. Read both before concluding a tier didn't bind (`burn-status.sh` covers both as of 2026-08-17).

   > **Enforcing this**: A top-tier session can be mechanically stopped from writing artifacts inline while delegated writes pass — correcting the earlier assumption that no such enforcement existed. The mechanism: a pre-tool-use hook denying the file-writing tools (Edit/Write/NotebookEdit) while allowing reading tools. The trap: a subagent's hook payload carries the same transcript path as its parent, so deriving the model from it tags both as the parent's tier — a guard built on model detection alone blocks the subagent too, destroying the delegation it exists to force, observed live before the fix. The discriminator: an agent-identifier field present only in the subagent's payload; its presence always allows the call. The honest limit: a shell tool can still write files, so the guard redirects rather than seals — a speed bump, not a sandbox.

### Effort qualifier (optional second axis)

A tier names *which model* a leg runs on; some harnesses also expose *how hard that model reasons* per spawn (reasoning effort). The tier vocabulary accepts an optional effort qualifier in flow text — "low-effort haiku-tier subagent", "high-effort opus-tier merge" — bound to the harness's per-spawn effort control where one exists and silently ignored where none does. An unqualified tier inherits the harness default.

Guidance by work class:

- **Mechanical legs** (collation, formatting, template filling, evidence relay) → qualify **low-effort**. The model tier already bounds capability; low effort trims reasoning overhead on work with no judgment in it.
- **Standard legwork** (implementation-to-spec, rubric evaluation) → leave unqualified.
- **Hardest judgment legs** (final verdicts, security carve-outs, adversarial verification) → **high-effort** where the harness supports it.

Two rules: an effort qualifier never substitutes for a tier (both are named, tier first), and review gates are never qualified below the harness default — defer-don't-downgrade applies to effort exactly as it does to tier.

### Complexity triage (dynamic tier selection)

The class → tier map above is the static default. Skills that plan discrete units of work before executing them (heats, dimensions, sections) grade each unit and let the grade modulate both the spawn tier and the depth of the review gate — a uniform tier over non-uniform work overpays on trivial units and underpays on sensitive ones.

The neutral grade vocabulary:

| Grade | Work | Tier consequence | Gate consequence |
|-------|------|------------------|------------------|
| **T1 — trivial** | Mechanical work to an unambiguous spec (config, scaffolding, boilerplate, renames); wrong output is caught by compile/tests | sonnet, low-effort where supported (haiku for pure boilerplate) | Deterministic verify per-unit only; judgment review deferred and **batched** into the next standing gate |
| **T2 — standard** | Ordinary implementation-to-spec or rubric legwork | sonnet | The skill's named review gate, scoped to the unit |
| **T3 — complex / sensitive** | High-judgment or high-blast-radius: auth/authz, payments, concurrency, data migrations, security-touching code, novel algorithms | opus build, or sonnet + full-strength opus gate | Full review gate; security carve-outs always apply |

Rules:

1. **Default to T2 when unsure.** T1 is claimed, not assumed — a unit is T1 only when a wrong answer would be caught deterministically.
2. **Security-adjacent work is always T3**, regardless of size.
3. **Grades are recorded in the plan artifact** (heat table, dimension list) so the user can override them before execution.
4. **T1 deferral is batching, not omission.** Every T1 unit's output still passes through a standing gate before the work is called done — deferred gates are never trimmed.
5. **Grade the target, not just the unit.** When the whole target is narrow (one diff, one screen, one deployable unit), collapse the non-carve-out legs into a single subagent carrying all their rubrics. Carve-out legs (security, emotional design) keep their own spawn and tier, and the merge/verdict gate never shrinks — only legwork width does.

## Local LLM Delegation

When a local Ollama instance is available, fan-out legs and code-generation work can be delegated to a local LLM. Local generation costs no plan tokens for the generated text; composing the prompt, reading the result and any redo after a non-zero exit do cost plan tokens. The local tier is an optimization — work routes through it when available and falls back to the pinned Claude tier when not.

Every call is recorded as one JSON line in the usage ledger, `${FORGE_LLM_LEDGER:-${XDG_STATE_HOME:-$HOME/.local/state}/forge/llm-delegate/calls.jsonl}` (`FORGE_LLM_LEDGER=off` disables it). The ledger holds counts, timings, outcome and exit code, never prompt or response text. A daily scan (`core/scripts/llm-delegate-scan.py`) reports whether delegation is net helping.

### Detection

`<forge>/core/scripts/llm-delegate.sh` handles detection, fallback, and response parsing. Exit 0 = local LLM available and produced output. Exit 1 = unavailable (Ollama not running, model not found). Exit 2 = empty response. Any non-zero exit triggers fallback to the skill's pinned Claude tier.

### Skill declaration

Skills opt in via their model comment:

```
<!-- model: sonnet | local-delegable: true; ... -->
<!-- model: opus | fan-out: dimensions → sonnet; fan-out-local: dimensions 1,3,4,5,6,7; ... -->
```

- `local-delegable: true` — the skill's primary code-generation work can use local LLM
- `fan-out-local: <legs>` — named fan-out legs can use local LLM instead of their pinned tier

### Delegation pattern

The orchestrating session spawns a haiku-tier subagent whose only job is to call `llm-delegate.sh` and return the output:

```
Opus (orchestrate) → Haiku subagent (call llm-delegate.sh) → Local LLM ($0.00) → Opus (review)
```

The local generation costs no plan tokens; Claude pays for the haiku relay, the orchestration prompt and the review pass.

### Rules

1. **Security carve-outs never go local.** Any leg explicitly carved out at opus tier (security dimensions, auth/authz review, payment logic) stays on Claude regardless of the skill's local-delegable declaration.
2. **Merge/verdict gates never go local.** The opus merge, consolidation, and final verdict steps that review subagent output stay on Claude.
3. **Fallback needs no user step, and is recorded.** If `llm-delegate.sh` exits non-zero, the orchestrator spawns the leg at its pinned Claude tier without user intervention, and the failed call stays in the ledger. Local delegation is an optimization, not a requirement.
4. **Quality gate.** The reviewing Claude (opus) treats local LLM output the same as sonnet output — it deduplicates, challenges unevidenced findings, and owns the final verdict. If the local output fails the quality gate, the orchestrator may retry on Claude.
5. **User opt-out.** Setting `FORGE_LLM_DISABLE=1` skips local delegation entirely: `llm-delegate.sh` exits 1 at once and all work routes through Claude tiers as before.

### Validated skills (battery 2026-09-12)

| Skill | Local Score | Claude Score | Delegable Legs |
|-------|------------|--------------|----------------|
| `/poke` | 3.9/5 | 5.0 | Dimensions 1,3,4,5,6 (Dependency Direction, Demeter & Composition),7 (Agent-Written Code Drift) (not dim 2 security) |
| `/srs` | 4.0/5 (tuned) | 4.5 | Primary code generation |
| `/pound` | not yet run (unvalidated) | 5.0 | Sonnet-tier personas (not 6, 7, 9, 11, 17) |

### Setup and configuration

Install Ollama and pull a coding model (default `qwen3-coder:30b`); `llm-delegate.sh` auto-detects `localhost:11434`. Its header documents the flags, the env vars (`OLLAMA_URL`, `FORGE_LLM_MODEL`, `FORGE_LLM_SYSTEM`, `FORGE_LLM_REMOTE_URL`, timeouts) and the endpoint order (`OLLAMA_URL` → `--url` → localhost → `FORGE_LLM_REMOTE_URL`). `FORGE_LLM_DISABLE=1` makes the script exit 1 at once with a message, so the normal fallback applies; orchestrators may also check it before delegating.

## Skill tool declarations

A skill that needs CLI tools declares them in its frontmatter: `compatibility:` (human text, e.g. "Requires repomix, osv-scanner, hyperfine") and `metadata.forge-tools:` (space-separated `<mise-spec>@<X.Y.Z[-pre][+build]>=<binary>` entries, e.g. `npm:repomix@1.19.0=repomix`; ranges, `latest`, `1` or `1.2` are rejected). Two skills pinning the same binary or package differently is a conflict: neither is installed until they agree. `/forge` shows missing or wrong-version tools as approvable `tool` rows and installs them with mise only on approval. The skill must still treat a missing tool as a reported gap, never guess.

## Pare Ledgers

`/pare` writes two ledgers outside the repo: the runs ledger `${FORGE_PARE_LEDGER:-${XDG_STATE_HOME:-$HOME/.local/state}/forge/pare/runs.jsonl}` and `bench.jsonl` beside it (`FORGE_PARE_LEDGER=off` disables both). They hold counts and names only, never file contents. `core/scripts/pare-ledger.py` is the only writer, `pare-measure.py` and `pare-bench.py` produce the numbers, and `pare-scan.py` derives the daily snapshot.

## Execution (art-specific)

Each art defines its own execution in its SKILL.md:

- **Evaluative arts** (probe, poke, preen, press, pound): adopt the persona, apply review framework/dimensions, web-search for current best practices, produce a structured report
- **Generative arts** (prime, pitch, plot): adopt the persona and produce an artifact — prime through a structured conversation, pitch by synthesizing Opus + Vow + Touchstone, plot by deriving the topology from evidence
- **Investigative arts** (pry, patch, parse): pry decomposes blockers and searches for alternatives until a path forward emerges; patch classifies feedback and routes it to the right arts; parse sizes a raw task, picks a tier, and runs the arts that tier earns

## Web Research Cache

Evaluative arts search the web for current best practices. To avoid redundant queries across runs, arts use a project-level cache.

### Location

`memory/.web-cache.json` in the project directory.

### Format

```json
{
  "queries": {
    "drizzle-orm-best-practices": {
      "query": "Drizzle ORM best practices 2025",
      "summary": "Key findings summarized in 2-3 sentences...",
      "sources": ["https://...", "https://..."],
      "cached_at": "2026-03-19T00:00:00Z",
      "ttl_days": 30
    }
  }
}
```

### Workflow

Cache bookkeeping is script-tier work — `<forge>/core/scripts/web-cache.sh` implements this contract; call it instead of re-deriving keys or TTL arithmetic in-context:

1. **Before web search**: `web-cache.sh get "<raw query>"` — on HIT it prints the cached entry (use the summary instead of searching); on `MISS`/`EXPIRED` (exit 1), search.
2. **After web search**: `web-cache.sh put "<raw query>" --summary "<2-3 sentence findings>" --source <url> [--source <url>...]` — TTL defaults to 30 days (`--ttl` to override). Expired entries are overwritten by the same call.
3. Both subcommands take `--project <path>` when running outside the project root. Fan-out legs call the script directly — do not re-implement the lookup in spawn prompts.

**Fallback** (harness without the script): apply the same contract manually — normalize the query to a key (lowercase, strip year, hyphenate: `"Drizzle ORM best practices 2025"` → `drizzle-orm-best-practices`), use a cached entry only while `cached_at + ttl_days > today`, and write summary + sources + timestamp + TTL after each search. The normalization ensures the same topic maps to one cache key regardless of when the search runs.

## Post-Flight (every art runs these after producing output)

1. **Write learnings** to the project's `memory/<learnings-file>`:
   > **Path resolution (HARD):** `memory/` is the *project's* memory directory — the project root's `memory/` when running inside a repo, or the harness project-memory store otherwise (`~/.claude/projects/<project-slug>/memory/` for Claude Code). NEVER resolve `memory/` against the skill's own base directory (e.g. `~/.claude/skills/<art>/memory/`) — that orphans the learning inside the skill package and is invisible to `/forge`. When an art runs **outside any project** (e.g. a standalone `/pry`), write to the harness project-memory store, never the skill folder.
   ```markdown
   ## [Date] — [Short Title]
   - **Learning**: [context and evidence — universal principle, no project names/paths]
   - **Forge-worthy**: [yes/no] — [reason: "universal pattern" or "project-specific"]
   ```
2. Learnings marked `Forge-worthy: yes` will be promoted by `/forge`'s fold phase (3d) — scans project memories, genericizes, and promotes to the membrane's `learnings/general.md`
3. **Record the run** (evaluative arts: /poke, /pound, /preen, /press, /probe, /temper): `bash <forge>/core/scripts/forge-art-record.sh <art> <project-path>`. It notes in the repo's git dir that this art reviewed the current HEAD; the commit gate reads it. Silent no-op outside a git repo or if the script is absent.
4. **Present results** to the user
5. **Suggest next steps**: fix findings (evaluative), run a complementary art, or `/forge` to absorb learnings

## The Masters

Above the arts stand three masters — distinct domains, complementary roles. The Smith builds the work; the Wedge gives it a face; the Warden tends the forge that does the building.

### The Smith — Master Builder

`/smith` is the user's proxy for construction. Smith is not an art. It is the one who wields them all.

Smith consumes a probed Blueprint + Pattern (from `/prime` + `/probe` + `/preen`) plus a Touchstone (from `/wedge`) and autonomously forges the product through iterative **heats** — cycles of plan, build, evaluate, fix. It summons **apprentices** (subagents) for parallel work, selects arts by escalation ladder, and converges on perfection through a relentless final gate. The arts sharpen themselves through smith's repeated use. The more the smith works, the sharper everything gets.

When a Touchstone exists, Smith reads `[PROJECT]_03e_Touchstone_V1.0.md` for the typed token contract (YAML frontmatter — colors, typography, spacing, components — plus Do's-and-Don'ts) and binds every UI-facing apprentice to those tokens AND the project-specific Do's/Don'ts. The HTML is consulted for visual reference. Apprentices that introduce non-Touchstone fonts, colors, motion, or violate a Do/Don't are rejected and re-tasked.

Smith has its own learning membrane (three layers: orchestration, delegation, art proficiency) and invokes `/wrap` at milestones autonomously. See `core/skills/smith/SKILL.md` for the full architecture.

### The Wedge — Master of Aesthetic

`/wedge` is the user's proxy for visual identity. Wedge is not an art. It is the master that drives a single decisive thrust which separates the project's identity from generic AI slop.

Wedge reads the **Opus + Vow** and writes a prose **Soul Brief** (what the product IS, what it ISN'T, examples from life, forbidden defaults), from which it derives three **essence-lenses**. Each lens commissions one design-apprentice; the Family × Tone library is an optional vocabulary shelf, not the commission. After an anti-convergence audit the directions are assembled into one tabbed preview, and the user picks one, hybridizes into ONE, or asks for a regenerate (capped at two cycles). The Touchstone is then forged as a pair: `[PROJECT]_03e_Touchstone_V1.0.html` (the vision) and `[PROJECT]_03e_Touchstone_V1.0.md` (the typed token contract downstream skills consume).

The Wedge enforces five HARD RULES mechanically: Commit to ONE Direction, Soul Before Vocabulary, Banned Defaults, Required Substance (tier-conditional; restraint counts as substance) and Aesthetic Serves the Project.

See `core/skills/wedge/SKILL.md` for the full eight-heat process.

### The Warden — Master Tender

`/purge` is the Warden — guardian of the forge itself. While the Smith forges products from blueprints, the Warden ensures the forge that does the forging stays sharp and pure. Stale knowledge dulls the blade. Drift contaminates the steel. Duplicates weigh down the anvil. The Warden cleanses, consolidates, and prunes across four dimensions in parallel — Knowledge Purity, Memory Hygiene, Skill Fitness, Reference Integrity — then consolidates findings for user approval before applying.

The Warden lives only at `.claude/skills/purge/` (never deployed to user membranes — the Warden writes to forge directly, so confining the skill to the forge repo by construction prevents projects from writing to forge by proxy). It remains in the Claude-Code-specific bootstrap location by design; forge maintainers using a different harness invoke its logic via the same prose, manually.

### The forge cycle itself

`/forge` is not an art and not a master — it's a task skill with no persona and no learning loop. It is the gate through which arts and all other knowledge flow between forge and membrane. The Masters use the cycle; the cycle does not act on its own behalf.

## The Eleven Arts

| Art | Persona | Mode | Intensity |
|-----|---------|------|-----------|
| `/prime` | The originator (ideation → blueprint) | Generative | — |
| `/probe` | Senior solutions architect | Evaluative | — |
| `/poke` | Staff engineer (code quality + tech debt) | Evaluative | Light |
| `/preen` | UI/UX evaluator (Norman's usability + Ive's reduction) | Evaluative | Design |
| `/press` | Staff engineer (go-live readiness) | Evaluative | Medium |
| `/pound` | 21 adversarial QA personas | Evaluative | Heavy |
| `/pitch` | The founder's other voice (VC partner on `--critique`) | Generative | Synthesis |
| `/plot` | Principal infra/platform architect (the Atlas) | Generative | Landscape |
| `/pry` | The Lever (relentless solution-finder) | Investigative | — |
| `/patch` | The Listener (user feedback → routed art) | Investigative | Feedback |
| `/parse` | The Sorter (raw task → tier → arts) | Investigative | Triage |

(`/purge` is documented above under "The Warden — Master Tender" — it is a Master, not an art. It uses the same protocol but lives at `.claude/skills/purge/` and is forge-internal.)

### The Evaluative Trifecta — poke → press → pound

The trifecta escalates in intensity and broadens in scope:

- **`/poke`** — code quality + tech debt. Run frequently (every sprint, every major PR). Covers Uncle Bob's tenets (SOLID, Clean Code, Clean Architecture), band-aids, framework misuse, and logging hygiene. The workhorse.
- **`/press`** — go-live readiness. Run before launches, major releases, or environment promotions. Covers security, scalability, operations, compliance, observability, deployment, documentation.
- **`/pound`** — full adversarial assault. Run before critical launches or after major changes. 21 personas hammer from every angle.

**`/preen`** runs parallel to the trifecta — UI/UX design quality, triggered by interface changes rather than intensity escalation. Covers usability, accessibility, platform conventions, cross-surface consistency, typographic voice and landing shape. The design eye.

**`/pitch`** runs orthogonal to the trifecta — synthesis-and-alignment in the founder's voice, invocable at any lifecycle stage. Fuses Opus + Vow + Touchstone into the seven-section Pitch that aligns founder, cofounder, and investor. Run after a Touchstone is forged (before /probe, /preen, /smith); `--critique` adds the VC-partner review pass when external persuasion needs stress-testing.

**`/patch`** closes the loop — takes real-world feedback (users, QA, testing) and routes it through the right arts. Routes UX issues to `/preen`, architecture concerns to `/probe`, code bugs to `/poke`, ops concerns to `/press`. Produces a blueprint delta and a change brief for `/smith`. Run after every feedback cycle.

**`/parse`** is the front step for any raw task (bug report, issue, feedback). It restates what done means, sizes the work with a read-only look at the repo, and picks one tier: not-actionable (draft a reply, change nothing), minor (delegated to a sonnet-tier subagent, then `/poke` scoped to the diff, plus `/preen` for UI), standard (`/patch`, implement its brief, then `/poke` and a scoped `/pound`), substantial (`/smith`, then a final `/poke` and scoped `/pound`). Security, auth, data-loss or money risk raises a minor to at least standard and always includes `/pound`; when torn between two tiers, it takes the higher.

**`/plot`** runs at the two ends of the build — synthesis-of-topology, invocable as a *planned* baseline early (opt-in, from Blueprint/Pattern) and as the *as-built* landscape near go-live (prompted by `/press` and `/smith` convergence). It draws the Atlas: the deployable-unit map of the production landscape, boundaries and all, with the as-built cast surfacing where the build drifted from the plan. Context-sensitive like `/probe`; renders through the Touchstone when one exists but does not require it.

**Cadence**: poke often, preen on UI changes, pitch before building and before shipping, press before milestones, pound before ship, plot for the early baseline and again at go-live, parse first for any raw task, patch after every feedback cycle. `/purge` stands apart — it tends the forge itself, not projects.

## Headless Mode

Headless mode is ON when env `FORGE_HEADLESS=1` is set, or when the art's arguments start with `--headless`. A headless caller is driving the run and no human can answer. The output directory is the `--out <absolute dir>` argument if given, otherwise env `FORGE_OUT`. `$FORGE_OUT` below means "the resolved output directory". The flags come before the task text, for example `/parse --headless --out /abs/dir <task or file>`.

Every art and master follows these rules, which override their interactive behaviour:

1. **Never ask the user.** Where a skill would prompt, take the recommended option and append the decision (what was asked, what was chosen, why) to `$FORGE_OUT/decisions.md`. `/parse` copies these into its result's "Decisions taken without the founder". The run's entry point (usually `/parse`) creates `$FORGE_OUT/decisions.md` at the start with the single line `# Decisions taken without the founder`, so the file always exists, even when no decision was taken; every art appends to it and never overwrites it.
2. **The output directory (from `--out` or `FORGE_OUT`) is required.** It is an absolute directory. If it is missing, write nothing to the repo, print `<art>: an output directory is required in headless mode (--out <abs dir> or FORGE_OUT)`, and stop.
3. **Learnings and memory files go to `$FORGE_OUT/learnings/<art>-learnings.md`**, never into the product repo's `memory/`. Pre-flight still READS the repo's and the global learnings.
4. **No commit, no `/wrap`, no push, no checkpoint or rollback scripts.** Leave changes in the working tree.
5. **No web access is assumed.** Any claim that would need the web is marked "unverified (no web)", and the web cache is neither read nor written.
6. **Skills and forge core may be mounted read-only.** Never try to write to them.
7. **Arguments win over env** when both are given.
8. **Strip the flags** (`--headless`, `--out <dir>`) before reading the rest as the art's normal arguments.
9. **Pass the flags down.** When an art or master invokes another art or `/smith`, put `--headless --out <resolved absolute dir>` at the front of that art's arguments. Also export or pass the env if a shell is involved. Don't rely on env alone, because each shell call may be a fresh shell.
10. **Use a literal path in shell commands.** Write the resolved absolute directory, not `$FORGE_OUT`, since the variable may not exist.

Interactive behaviour is unchanged when headless mode is not on.

## Learning Cycle

```
Art runs → writes to project's memory/<learnings-file>
→ /forge fold phase (3d) promotes Forge-worthy items to <membrane>/learnings/general.md
→ /forge fold phases (3e, 3g) triage, genericize, and absorb into <forge>/learnings/ and <forge>/memory/
→ next art run reads global learnings in pre-flight
```
