# /pound Learnings

> Accumulated learnings from adversarial QA reviews. Absorbed by the `/forge` cycle.

<!-- Add learnings below this line -->

## A Client-Side Once-Per-Session Guard Dedupes Counters; It Neither Stops Gaming Nor Avoids Consent (2026-05-29, revised 2026-10-31)
**Learning**: A visit counter that fires on every page load inflates metrics; a `sessionStorage` flag checked before firing cuts it to once per tab session. That handles accidental double counts only: anyone can clear the flag, so abuse resistance needs a server-side dedupe or rate limit. The flag is a counter's storage on the user's device, so it needs consent unless the narrow first-party analytics exemption below applies (see "Consent Follows Purpose, Not Storage Mechanism" below).
**Apply when**: Reviewing any client-side counter or "once per visit" ping. Check both the dedupe and the consent gate.

## NEXT_PUBLIC_ Env Vars Are Always Public — Use API Routes for Third-Party Endpoints (2026-05-29)
**Learning**: Any `NEXT_PUBLIC_*` environment variable is bundled into client JavaScript and visible in browser DevTools. Third-party service endpoints that should not be public (webhooks, form handlers, non-publishable keys) must route through a Next.js API route reading a server-only env var. This prevents endpoint scraping and abuse.
**Apply when**: Any Next.js project with third-party service integration — audit env var prefix vs. actual need for client access.

## CSP unsafe-inline in script-src Defeats XSS Protection (2026-05-29)
**Learning**: Adding `'unsafe-inline'` to `script-src` nullifies CSP protection against XSS entirely. If inline styles are required (Tailwind, CSS-in-JS), allow `'unsafe-inline'` in `style-src` only — never `script-src`. For dynamic inline scripts in Next.js App Router, use nonce-based CSP set per request in `proxy.ts` (named `middleware.ts` before Next.js 16).
**Apply when**: Any Next.js or web project adding a Content-Security-Policy header — enforce the script-src boundary explicitly.

## Consent Follows Purpose, Not Storage Mechanism (2026-05-29, corrected 2026-10-02)
**Learning**: ePrivacy Art. 5(3) is technology-neutral: cookies, `localStorage`, `sessionStorage` and IndexedDB are all "storing information on the user's terminal equipment" (EDPB Guidelines 2/2023). Moving a value from a cookie to `sessionStorage` changes nothing legally. What decides consent is PURPOSE: storage strictly necessary for a service the user explicitly requested (a language or theme choice they made, a cart, a login session) is exempt in any mechanism; analytics, visit counters and tracking need consent in any mechanism, including a session-only flag, with one UK exception: the Data (Use and Access) Act 2025 (in force 5 Feb 2026) exempts narrow first-party, aggregate-only analytics from consent when users get clear information and an easy way to object. Everything else (advertising, cross-site, identifiable tracking) and EU users under ePrivacy still need consent. Choose the mechanism on functional grounds — must the server read it (cookie), must it outlive the tab (`localStorage`), or is per-tab enough (`sessionStorage`) — and disclose it in the privacy notice either way.
**Apply when**: Any app storing preferences or client-side flags — classify each stored item by purpose before picking a mechanism; never accept "it's only sessionStorage" as a compliance argument.

## Mocks Must Model the Vendor's Real Contract, Not the Code's Assumption (2026-09-19)
**Learning**: Bugs ship green when a test mock encodes the same wrong assumption as the code under test — e.g. a composite identifier modeled as its bare component, or a post-transaction object modeled as carrying the pre-transaction catalog fields. A mock that shares the code's assumption validates the bug instead of catching it. Derive mock shapes from the vendor's actual payloads or published types, not from how the code consumes them.
**Apply when**: Writing or reviewing tests that mock a third-party SDK or API — check each mocked shape against a captured real payload or the vendor's type definitions.

## Reviewer Subagents With Live Data Must Join Threads Before Test Teardown (2026-10-11)
**Learning**: A reviewer told to "attack by executing" can start background threads inside a test whose fixture redirects the data directory to a temp path. If an assertion fails before the stop flag is set, the fixture tears down and restores the real paths while the threads are still running, and they write synthetic data into the live files. Any brief that asks a subagent to run threaded or background probes must require (a) every thread joined in a `finally` before the test returns, and (b) the data path passed explicitly to the code under test or held in an environment that cannot revert while threads live (a subprocess with its own env), never only a fixture-scoped monkeypatch. Stop a live service that shares the data directory before adversarial probing, or run the probes on a copy of the repo.
**Apply when**: Assigning a subagent or adversarial review to run threaded or background tasks against shared data with fixture-based isolation.

## A Delete by Substring Match Must Be Anchored to Its Field and Its Tenant (2026-10-11)
**Learning**: A fix that removes records by raw byte or bare quoted-string match deletes more than it names: a value that also occurs as a field name, or inside another tenant's record, matches too, so the cleanup becomes a cross-tenant deletion. Anchor any pattern-based delete or filter to the field it claims to match and to the caller's tenant, and test it against a second tenant's data that contains the same string. Fixes written in response to a gate finding are where this appears, so the next gate pass aims at what the fix added (see `smith-learnings.md`, "Convergence Re-Evaluates the Fix: Its Reach, and What It Added").
**Apply when**: Writing or reviewing any fix that deletes or filters data by pattern match, especially one made in response to a gate finding.

## Hardening Each Failure Path Does Not Produce Cross-Row Invariants (2026-10-11)
**Learning**: Review rounds that each harden one failure path of a queue-driven worker can all be sound and still leave the serious defects, because those sit between rows and across time: a later item processed around an earlier undecided one, an in-flight item re-aimed when its configuration changes, an external operation created but never recorded. No single path is wrong, so per-path review cannot find them. State the invariants of the whole queue first (ordering key, head-of-line blocking, one live operation per item, plan identity, operation identity) and review every path against them.
**Apply when**: Reviewing any worker that processes rows in order against an external system — write the cross-row invariants down before reading a single failure path.

## Two Parsers of One File Are Tested With the Same Bytes (2026-10-11)
**Learning**: A shell wrapper and an application reader both parsed the same key=value file, each with its own tests, and disagreed on empty values, a byte-order mark, non-ASCII whitespace and NUL bytes — so one accepted what the other called missing. Separate test suites for each parser encode each parser's own assumption. One table of raw byte inputs fed to both, asserting the same verdict per row, is the only test that catches the disagreement.
**Apply when**: Any file or wire format read by more than one implementation (shell and application, client and server, two languages) — share one fixture table across both.

## Check the Shipped Commit Before Stating Exposure (2026-10-11)
**Learning**: A review scoped to an uncommitted diff found serious defects, and it was natural to describe them as risks of the new work. A reviewer who ran the same reproductions against the already-deployed commit showed every one of them was present there too. The exposure statement that matters is about what is running, not about what is being reviewed.
**Apply when**: Reporting any finding from a diff-scoped review — reproduce it against the deployed version before saying whether it is a regression or a standing defect.

## E2E Port Isolation from Dev Server (2026-03-15)
<!-- relocated from global-patterns.md by /purge, 2026-10-11 — sharpens one art, not cross-cutting -->
**Learning**: E2E test configs should use a dedicated test port constant or env var (e.g., `E2E_PORT`), never fall through to the dev server's `PORT`. With `reuseExistingServer: true`, tests silently connect to the running dev server instead of starting a fresh test server — causing mysterious failures from unrelated state.
**Apply when**: Configuring Playwright or similar E2E test runners in a project that also runs a dev server.

## A Deterministic Guard That Only Speaks One Language Silently Stops Guarding (2026-08-15)
<!-- relocated from global-patterns.md by /purge, 2026-10-11 — sharpens one art, not cross-cutting -->
**Learning**: A regex/keyword safety net over user-generated text (force-review triggers, abuse filters, escalation nets) written in English-only stops guarding the moment a real audience arrives — and it fails silent: the guarded system keeps running, the net keeps passing everything, and the miss surfaces as a public incident, not an error. The failure compounds with an LLM judge in the same lane: a polite factual correction ("Eso no es correcto") reads as neither complaint nor question to the model, so BOTH nets pass it. Fixes: (1) name the semantic category explicitly in the LLM's instructions ("claims the post is wrong/mislabeled/AI-generated/fake, in any language") — the model handles languages the regex will never list; (2) extend the deterministic net with the audiences' actual languages, accepting over-match (cost: one human glance) over miss (cost: an automated reply defending a wrong statement); (3) mind JS \b: it is ASCII-word-based, so accented phrases ("não é") need substring matching, not word boundaries. Test both directions: claims force review AND plain compliments in the same languages does not.
**Apply when**: Any deterministic text-trigger list over user content in a product with a non-English (or even potentially non-English) audience; any auto-send/auto-action lane gated by keyword nets.

## Normalising a Measured Value Hides the Raw One From Every Rule That Needed It (2026-11-23)
**Learning**: When a layout change normalises a measurement (e.g. mirroring one-sided safe-area insets so content centres), every consumer that used the old value to locate something the platform draws itself (system buttons, toolbars) silently shifts. Pound such a diff by (1) grepping every consumer of the normalised field and of rects derived from it, (2) checking caches keyed on the normalised fields (a key that no longer changes when the raw value flips, e.g. a 180-degree rotation, must not hide a raw-dependent field), and (3) a throwaway sweep spec that computes the layout with the raw and the normalised value across devices and sizes and prints only the differences; delete it if it proves nothing.
**Apply when**: Any diff that clamps, mirrors, rounds or otherwise normalises an input that other rules read.
