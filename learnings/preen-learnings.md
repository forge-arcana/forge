# Preen Learnings

Accumulated UI/UX design evaluation learnings. Absorbed from project runs via the `/forge` cycle.

<!-- Add learnings below this line -->

## Font Size Bump for Extra Whitespace Causes Wrapping Regression (2026-06-02)
**Learning**: Increasing font size when a secondary content section is hidden (e.g. enlarging the primary text when its annotation is collapsed) seems like elegant use of space but causes wrapping regression for long-line content. Latin transliteration of long phrases at a larger font size wraps 2-3× more per data line, making content taller than before the section was hidden — the opposite of the intent. Compact scripts (Devanagari, CJK) are more tolerant of bumps. Before implementing "more space → larger font," verify that the longest lines in the content don't regress at the target size.
**Apply when**: any "more whitespace available → increase font size" UX pattern in a reading/content app — validate that long-line content doesn't overflow at the larger size.

## 3-Zone Portrait Mobile Cover Layout (2026-06-02)
**Learning**: A portrait mobile cover card with `[image: fixed %][flex-1 justify-center: description + CTA]` creates a dead zone below the CTA button when the description is short — the `flex-1` distributes space evenly leaving large gaps. Fix: three independent zones — image (fixed %), description (flex-1, justify-center), CTA buttons (pinned to bottom with fixed padding). Each zone is self-contained; no single zone can create a dead zone for another.
**Apply when**: any portrait mobile "cover" or intro card with an image, description text, and CTA button stacked vertically.

## Mobile Auth Path Exposure (2026-03-22)
**Learning**: Mobile wrappers must expose ALL auth paths the web app supports. A login-only mobile page with a "create your account" subtitle is a broken signifier — the affordance promises what it can't deliver (gulf of execution). When a web app has both login and register flows, the mobile wrapper must surface both.
**Apply when**: Building mobile wrappers (Capacitor, React Native, Flutter) for web apps with multiple auth flows.

## Visual Mode Differentiation in Multi-Role Apps (2026-03-22)
**Learning**: Identical visual treatment for different app modes (e.g., two role dashboards) is a classic mode error — users can't perceive state changes. Even minimal differentiation (accent color stripe, role icon in header) prevents mode confusion. The fix is cheap; the cost of not fixing is user errors in the wrong role.
**Apply when**: Building any multi-role or multi-mode application where users switch between distinct contexts.

## Onboarding Bridge Before Multi-Step Wizards (2026-03-22)
**Learning**: Registration wizards that start immediately after authentication without explaining WHY create a conceptual model gap. Users think "I already registered" when the system thinks "registration = complete profile." A 3-4 card onboarding sequence bridges this gap and reduces abandonment.
**Apply when**: Designing onboarding flows where authentication is a separate step from profile completion.

## Action Frequency Must Correlate With Visibility (2026-03-22)
**Learning**: A role switcher placed at the bottom of a sidebar (below fold, inside hamburger on mobile) makes a primary action invisible. Dual-role users switch frequently — the affordance should match the frequency. Header placement or a visible badge/toggle is more appropriate for high-frequency actions.
**Apply when**: Placing interactive elements in navigation — audit whether placement matches expected usage frequency.

## Designing for Young Users: They Cannot Carry the Interaction Load an Adult UI Assumes (2026-03-29)

**Learning**: Interfaces for children fail on three predictable axes, all downstream of one premise — a young user cannot supply the typing skill, the initiative, or the tolerance for a faceless system that adult UI silently assumes. (1) **Voice input is a launch requirement, not an enhancement** — typing is a hard gate on participation for pre- and early-literate users, so a text-only first release excludes the audience rather than serving a subset of it. (2) **Open-ended first prompts cause decision paralysis** — a blank "what would you like to do?" stalls young users where an adult would improvise; open with concrete, small, pickable options and let open-endedness arrive after the first success. (3) **An AI character or mascot is load-bearing UX, not decoration** — it carries turn-taking, error recovery, and encouragement that an anonymous system voice cannot, and removing it to "clean up the interface" removes the scaffolding the interaction was resting on.

**Apply when**: Designing or reviewing any interface whose primary users are children — scope voice input into the launch cut, replace open first prompts with concrete choices, and treat character presence as a functional requirement in the spec rather than an art decision.

## Color Is Information Architecture When Each Hue Owns One Action Class (2026-05-29)
**Learning**: A color system earns its keep when every hue is bound to a single semantic role and every element of that role uses it — one hue for primary action, one for elevated/secondary, one for depth/hover. Consistency is the mechanism: when the same color always means the same action class, users stop reading the palette and the system becomes invisible, which is the goal. Color as semantic system is information architecture, not decoration.
**Apply when**: Defining a color system for any product — assign one action class per hue before picking values, and audit that no element of a class uses an off-role color.

## Quiet Ink on Warm/Tinted Surfaces Fails WCAG AA — Batch-Compute Every Pair (2026-05-29 → 2026-07-04)
**Learning**: Warm, desaturated palettes (parchment backgrounds, muted browns, tinted surfaces) fail WCAG AA (4.5:1) for body/nav text systematically, and the failure hides in the quietest tokens: a warm-neutral "faint" ink step can measure ~2.2:1, and gold tones (#D4A017 range) land around 2.4–2.6:1 on cream — both feel legible to normal-vision users but fail at low vision. On tinted surfaces the quietest legal text step tends to land around 6:1; any step that can't clear that floor survives only as strokes/borders/disabled decoration, and the design contract must say so explicitly rather than leaving the faint or gold step available for content labels. Never spot-check suspicious pairs — compute contrast for EVERY text/surface token pair in one scripted batch (a node one-liner is enough); a failing token typically hides in several components and only the batch catches them all, including reused-token spots like 9px chart axis labels, empty-state copy, and footnotes. Two adjacent defects surface in the same review pass: styled spans posing as headings give screen readers zero structure (headings are semantics wearing tokens, not a font-weight choice), and dense-register controls drift under the 24px WCAG 2.2 target floor — density is a look, not a hit-area.
**Apply when**: Reviewing any muted, warm, or gold-accented text ramp on non-white/tinted surfaces. Batch-compute all text/surface token pairs before shipping, demote failing steps to decoration-only in the design contract, and check semantic headings and target sizes in the same pass.

## Emoji Identity Anchors Break Cross-Platform (2026-05-29)
**Learning**: Emoji used as primary brand identity (logo, favicon) render inconsistently across iOS, Android, Windows, macOS. SVG alternatives render identically and can be animated.
**Apply when**: Any app using emoji as logo or primary icon — switch to SVG.

## Accessibility Features Must Be Accessible Themselves (2026-05-29)
**Learning**: Accessibility features (font scaler, contrast toggle, language switch) with undersized touch targets (~24×18px) fail the iOS 44pt minimum. An a11y feature with inaccessible affordances is worse than not having it — creates false confidence. Every a11y feature must itself meet a11y standards.
**Apply when**: Any accessibility feature implementation — validate touch targets, focus order, and ARIA before shipping.

## Toast Positioning and iOS Safe Areas (2026-05-29)
**Learning**: Fixed `bottom-X` positioning for toasts/snackbars conflicts with iOS Safari's bottom browser chrome. `max(1.5rem, env(safe-area-inset-bottom))` ensures the toast clears the browser bar on all iOS devices without JS. Applies to any bottom-fixed UI: cookie banners, chat bubbles, floating action buttons.
**Apply when**: Any fixed-bottom UI element on a web app with mobile support.

## Support Asks: Framing as Participation Outperforms Transactional Copy (2026-05-29)
**Learning**: In a nonprofit or community-supported product, a donation ask framed as taking part in what the community is doing lands better than one framed as a payment. Copy that honours the intention over the amount does more than any button design; the best support flow does not read as a pitch.
**Apply when**: Any nonprofit or community-supported product with a donation or support flow.

## Engagement-Based Triggers Feel Respectful; Time-Based Feel Arbitrary (2026-05-29)
**Learning**: Prompts triggered after N seconds feel like pop-ups because they are. The same prompt triggered after a user completes an article, scrolls 70% of a page, or navigates 5+ views feels like an acknowledgment. Engagement-based triggers produce dramatically better emotional reception — the user thinks "the app noticed I engaged," not "the timer fired."
**Apply when**: Any engagement prompt (donation, signup, review request, upsell) — tie to engagement events, not time.

## Content Visibility Toggles Belong at Point of Use (2026-05-29)
**Learning**: A toggle that shows or hides annotations belongs in the reading area near the content it controls, not inside a font-size settings panel. High-impact display toggles need their own affordance where the user is already looking. Group controls by context of use, not by implementation proximity — two features sharing state don't need to share a UI surface.
**Apply when**: Any reading or study app with content visibility modes (show/hide explanations, show/hide answers, etc.).

## Modal Dialogs Need Focus Management Even for Soft Prompts (2026-05-29)
**Learning**: Toasts and soft prompts with `role="dialog"` (donation, cookie notice, review request) are routinely shipped without focus management. WCAG SC 2.4.3 applies regardless of visual blocking behavior. Focus must move to first interactive element on appearance, Tab must be trapped within, and focus must be restored on dismiss. Without this, soft prompts are effectively invisible to screen reader users.
**Apply when**: Any toast, soft prompt, or non-modal dialog with interactive content — apply focus management unconditionally.

## Diacritic-Heavy Scripts Require Dedicated Line-Height (2026-05-29)
**Learning**: Devanagari script requires ~1.9 line-height minimum (vs ~1.5 for Latin). Without explicit override, standard Tailwind `leading-relaxed` (1.625) causes diacriticals (mātrā, anusvāra, virāma) to overlap on adjacent lines, especially at larger font scale. Always define separate `leading` values for Devanagari/Arabic text blocks; never rely on global line-height.
**Apply when**: Any app with Devanagari, Arabic, or other diacritic-heavy script support.

## An Ellipsis That Expands Is a Lying Signifier — Expose Frequent Actions (2026-08-12)

**Learning**: A "⋯" button carries one universal promise: a menu of more actions. Wiring it to an inline disclosure (expanding the card/row) breaks the conceptual model twice — the click yields layout shift instead of a menu, and the actions it hides may be the surface's daily verbs (send now / reschedule / delete on a scheduler row). Frequency must correlate with visibility (see "Action Frequency Must Correlate With Visibility", 2026-03-22 — this is that rule's overflow-menu case): two to four secondary actions fit as exposed quiet/ghost buttons beside one filled primary, wrapping to 44px targets on phone. Reserve "⋯" for a true popover menu, or don't use it at all. Companion trap in the same card: a media badge (▶ play glyph) on a non-clickable thumbnail is a false affordance — whatever element wears the badge must be the trigger (thumbnail → lightbox), and it must be a real `button` so keyboard reaches it. And the CSS defect that makes inline disclosures "fugly": a flex reveal row holding a tall media preview next to small buttons inherits `align-items: stretch`, inflating every button to the media's height — either set align-items or never co-locate preview and actions in one flex line.

**Apply when**: Reviewing any list/queue/table row with an overflow control — ask "is it a menu?" and "how often are the hidden actions used?"; and any thumbnail wearing a play/zoom badge — ask "does clicking it honour the badge?"

## A Shared CSS Class Is a Shared Contract — and `grid-area` Is Its Sharpest Edge (2026-08-15)
**Learning**: Restyling a class that more than one component renders is an API change, not a local edit — and the loudest failure is a named `grid-area` (e.g. `grid-area: media`) applied to a shared class: any OTHER grid that renders that class without defining that template area silently mints IMPLICIT tracks, so the borrowing rows grow, elements float to unintended corners, and sibling cells crush their text ("video" → "vide"). A single such declaration can widen rows, float elements to a corner, and squeeze cells in a table the author never opened. Two rules: (1) before restyling any class, grep every consumer of it — the port checklist item is literally "grep the class name"; (2) scope layout-participation properties (`grid-area`, `grid-column`, `position`, `float`) to the component that owns the template (`.card .when`, never bare `.when`), leaving the bare class carrying only intrinsic looks (type, colour, alignment).
**Apply when**: Any restyle of an existing class in a shared stylesheet, especially in a codebase where several components deliberately reuse a visual idiom.

## Grade Findings by Impact, and Flag the Severe Ones Inline (2026-08-30)
**Learning**: An evaluative sweep that returns findings in discovery order buries the one that matters. Rank by impact, and treat two classes as escalations rather than report rows: a data leak (including tenancy leaks from unscoped queries feeding "system status" surfaces) and silent data loss. Those get flagged to the user the moment they are found, not held for the write-up — a report delivered an hour later is the wrong latency for a live leak. Everything cosmetic ranks below them regardless of how many instances it has.
**Apply when**: Any evaluative art run (preen, poke, press, pound) — the moment a sweep turns up a leak or a silent-loss path, interrupt and surface it; rank the remainder by impact.

## Prototype the "After" Before Touching Code (2026-08-30)
**Learning**: For work whose deliverable is *how something feels* rather than whether it functions — a flow rehaul, a "make this feel finished" pass — a ranked findings list is not an approvable artifact: the user cannot tell from prose whether they'll like the result. Produce paired before/after prototypes rendered through the project's existing design tokens, one per reworked flow, and get approval on the "after" before any implementation. The prototype is then the spec: downstream implementation matches it exactly rather than reinterpreting it, which is what stops the built result from drifting into a third thing that resembles neither the before nor the approved after. This extends the "Visual Decisions Are Shown, Then Built" HARD RULE — which binds typeface, colour-token, brand-mark and page-architecture changes — to interaction flows, which that rule does not name.
**Apply when**: Any UX rehaul or flow rework the HARD RULE does not already cover — never open the implementation before the after-state is approved.

## Identity-Audit Residuals: Base Rules First, Marks on Chips, SVGs That Don't Shrink (2026-09-05)
**Learning**: The one-interface-face and landing-shape rules from this cluster now live in /preen Dimensions 7-8 (`surface-checks.md`). Three implementation details did not make it there. (1) Check the shared stylesheet's base rules before auditing components: two base rules (a heading selector and a figures utility class) can feed a second face to every heading and every number, so a fix there covers surfaces no class-name grep would list. (2) A multicolour third-party brand mark sitting on a coloured button goes on a white chip. (3) Inline SVG marks inside flex buttons need `flex-shrink: 0` or narrow buttons collapse them to nothing.
**Apply when**: Fixing Dimension 7/8 findings on a consumer app's identity or landing surface — verify each at narrow (~375px) and wide (~1440px) widths in both themes.

## h-full vs min-h-full in Scroll-Container Chains (2026-06-02)
**Learning**: In a flex-column scroll container chain, `min-height: 100%` does NOT establish a height reference for children's `justify-center` — only `height: 100%` does. For cards that must both center short content AND allow expansion for dense content: chain is `overflow-y-auto (fixed height)` → `h-full` wrapper → `min-h-full` content div. The `min-h-full` expands for dense content (overflow handled by scroll container), while `justify-center` still works for short content because the div fills to its min-height.
**Apply when**: any scrollable card with vertically centered content that can also overflow.

## Scroll Content Inside Decorated/Framed Backgrounds — Structural Inset, Not Percentage Padding (2026-06-02)
**Learning**: When a scroll area's background image has decorative zones (borders, corner ornaments, framing), CSS padding-based safe zones fail — scrolled content flows freely through those zones regardless of padding. The reliable solution is a **structural inset**: outer div (`overflow-hidden` + background image), inner div (`position: absolute; top: X%; bottom: Y%; overflow-y-auto`), so content is physically bounded within the safe zone. CSS padding, `mask-image`, and gradient overlays are incomplete substitutes. Part of *why* padding fails for vertical clearance: **CSS percentage padding is width-based, not height-based** — `padding-top: 8%` (Tailwind `pt-[8%]`) computes to 8% of the containing block's *width*, not its height. On a tall portrait card (e.g. 360×640), `pt-[8%]` = 29px, far less than 8% of the 640px height (51px). If you must use percentage padding for vertical clearance, verify the absolute pixel equivalent and prefer `vh`-based or fixed-pixel values for height-sensitive clearances. Scroll-direction fade overlays belong at the inset boundary, not at the card edges: position them at the same `top: X%` / `bottom: Y%` as the inset so they mask content approaching the boundary while the decorative zones stay visually clean, and round the fade's corners (`border-radius`) to match the card's so the fade reads as intentional design rather than an overlay artifact.
**Apply when**: any scrollable UI panel with a decorated/framed background image where content must not enter the decoration zone; any scroll-overflow indicator fade on a structurally inset panel; and any vertical safe-zone or clearance calculation using percentage padding on portrait/mobile layouts.

## Distinguish Loading (null) From Loaded-Empty ([]) in UI State (2026-09-19)
**Learning**: Initialising list state to `[]` collapses "not loaded yet" into "loaded, nothing there", so the empty/error message renders during load. It stays invisible while loading is effectively instant and surfaces as a flash the moment an upstream await is added. Model loading as a distinct state (null or an explicit status) and render the empty message only for a loaded-empty result.
**Apply when**: Reviewing any UI that fetches a list and shows an empty or error state.

## A "Waiting" Label Promises a Re-Drive That Must Exist (2026-09-20)
**Learning**: A "waiting"/"queued" UI state tells the user the item will be processed. If no code path re-drives that queue when the blocking condition clears (quota resets, entitlement gained, connectivity returns), the label overpromises and items sit forever. Either wire the re-drive to the unblocking event, or make the copy state the manual step required.
**Apply when**: Designing or reviewing any queued/pending/waiting status shown to a user.

## Landing-Page Polish: Written Bars, a Design Lint in the Build, One Motion Token Set (2026-11-14)
**Learning**: A reference landing page built with AI assistance stays polished because the AI is steered by artifacts, not taste prompts. Five practices; adopt them as checks, not as a house look.
1. **A bars file and a rejected-options list per landing page, kept in the repo.** One short file per page holds the written quality bars (testable sentences) and the options tried and rejected, each with a reason. Agents read it before editing the page, so a rejected option is not re-proposed. Target: a new landing-page check in the preen surface checks, and the wedge Touchstone (its Do and Don't lists hold the rejected options).
2. **Design lint that fails the build on banned patterns.** Make the greppable half of the preen scan a build step, with the banned list derived from the Touchstone's Don'ts. Candidate bans, all testable: tracked-caps eyebrows (small uppercase letter-spaced labels above headings); centred three-line stacks (eyebrow + heading + subline all centred); spring or overshoot easing; decorative gradients and glows (gradient only as a functional fade); a second accent colour; default bordered buttons. Target: preen-surface-scan.sh, the Touchstone scaffold's Do's and Don'ts section, and /smith's build gate.
3. **One motion token set in the Touchstone.** Tokens, not per-component values: one ease-out curve, press about 120 ms, state change about 220 ms, enter about 450 ms, a 6 px rise, a 50 ms stagger; no springs or overshoot; crossfades may carry a slight blur; reduced motion honoured. Target: touchstone-md-scaffold.md (a `motion:` token block; the HTML token legend lists "motion timing" with no schema) and preen's motion check.
4. **Web-perf budgets on landing pages.** Mobile LCP target and a per-image weight cap, checked at the landing page's screenshot pass (the /web-perf skill exists; preen section 2 does not call it). Target: preen surface-checks.md section 2.
5. **Hero depth from optimised raster layers, not CSS effects.** Base plus overlay layers with desktop and mobile variants, preloaded, in modern formats, instead of gradient or blur effects. Target: preen landing checks (pairs with the effects ban in item 2) and the wedge hero-surface heat.

Already covered, no change needed: one accent colour, one interface face, screenshots at phone and desktop in light and dark, prototype before any visual decision, Touchstone as single token source, dark mode, and glassmorphism and generic gradients as banned defaults.

Conflicts for the founder to rule on at /forge (flagged, not overridden):
- Stack: a framework-specific image component vs the stack guide's default framework; rule whether a marketing-site exception exists, and whether to list a motion library as the default.
- No component library vs the guide's component library.
- Monospace for labels and a handwritten accent face vs the one-face rule, where mono is only a declared code face. Keep the forge rule unless ruled otherwise.
- "No decorative gradients or glows" as a universal ban vs wedge's tone tiers, which allow gradient mesh for atmospheric and maximalist directions. Suggest: a ban only where the Touchstone's tier is minimal or the Don'ts say so.
- One fixed motion token set vs wedge's "never converge on a house style". Suggest: a shared token schema, per-project values; any reference curve is a reference value, not a default.
- Layered raster hero vs preen's "product above the fold" check. Suggest: layers are allowed as the hero's depth around the product mock, not instead of it.
**Apply when**: Building or reviewing any landing or marketing page, or writing the Touchstone's Do's and Don'ts and the build gate for one.

## Landing Pages: the Method That Worked (2026-11-15)
**Learning**:
- One photographic hero object carries the product's thesis and brand colours with real light and depth. It is a picture, not product UI. Grade it to the page ground and mask its inner edge so no frame shows; run it full-bleed from the hero centre line to the viewport edge, behind the nav; dim it in dark mode; collapse it to a band between lede and product capture on small screens. Generate the master wide enough for the largest viewport (2400px or more); a 900px master looks soft at 1680.
- Overlap the object with one large, full, real app capture (about 720px tall at 1680) showing a state with content all the way down. A blank or one-row screen adds nothing, and many small unaligned captures read as messy.
- Every piece of product UI is a real capture from the real app, taken in a gitignored dogfood rig (dev server, mocked API, seeded data, no external requests), or a faithful copy of a real component cited by file and line. Invented UI is rejected on sight. Keep a truth file mapping each capture and each sentence to its source, and list what is not fully real.
- Interaction is real or absent: an actual app state change, or a real screen recording of the real flow looping with an end hold, a pause control and a still frame under prefers-reduced-motion. No fake cursor, no motion the app does not have.
- Words match the captures: use the app's own labels, never claim a feature the capture does not show.
- First screen: wordmark, short nav, two-line headline, one-line lede, store badges and one text link. Each product wears its own app theme so siblings do not read as one template.
- Process: the design director advises, the founder picks. Show variants side by side (current, move 1, moves 1+2) at desktop and phone sizes, light and dark, tested at the founder's actual viewport, with fonts embedded because the page viewer blocks external ones. Add one move at a time; type tweaks alone are not felt.
- Known failures: wireframes ("no taste"), invented UI, pale pages with no picture or brand colour, and grids of unaligned captures.
**Apply when**: Building or reviewing any product landing page, or briefing a design or build agent for one.

## A Utility Control Styled Like Its Neighbour Joins the Neighbour's Group (2026-11-21)
**Learning**: Restyling a theme toggle to match the account control (uppercase spaced text) read correctly on desktop, where it sits beside the sign-out control, but on a 375px bar where the account control had moved to the footer, the toggle sat flush after the nav tabs in near-identical type and read as one more tab. Check a restyled control at every breakpoint for what it sits next to, not only what it matches; group by function (utility controls together), or separate with a hairline.
**Apply when**: Reviewing any control restyled to "match" another, especially in a responsive top bar.
