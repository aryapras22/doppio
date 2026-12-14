---
name: agy-dispatch
description: Use for any coding, debugging, refactor, analysis, research or doc-drafting task that is not one of Claude's exceptions. Gemini 4 Neon only thinks (plans, diagnoses, reviews), Gemini 4 Hydrogen builds routine packets, the Neon Orchestrator builds complex ones, Carbon takes the hardest cases, and Claude only briefs and gates.
---

# agy-dispatch

Claude's usage runs out first, so Gemini does the volume and Claude spends tokens only where a wrong call is expensive. Neon is expensive, so it only thinks: planning, diagnosis, review and research. It never builds on its own. Hydrogen builds routine packets, and the Neon Orchestrator builds the ones that need reasoning, with Neon planning and Hydrogen executing. Claude writes a short brief, checks the tests that define pass and fail, reruns the acceptance command, and reads Neon's review verdict. Claude does not read full diffs, explore the codebase, or write packets by hand.

## Who does what

    Claude
      → brief: goal, constraints, acceptance in words (under 15 lines)
      → gate: reads the test diff, reruns acceptance, reads Neon's verdict, merges, commits
    Neon (gemini-4-neon-high, cc-agy ask only)
      → reads the code, writes packets, diagnoses bugs, reviews builds, researches
    Orchestrator (gemini-pro-orchestrator-neon)
      → Neon plans and reviews inside the run, Hydrogen searches, edits, builds and tests
      → writes failing tests, builds packets that match an Orchestrator case
    Hydrogen (gemini-4-hydrogen-high)
      → builds routine packets: one module, narrow scope, clear test
      → doc drafts and quick lookups
    Codex (codex or codex/<model>, optional)
      → builds packets via cc-agy in the packet's worktree when chosen on purpose or as quota fallback

Claude still writes it directly when the whole task is under ~20 lines in one file, or touches auth, secrets, permissions or crypto.

## Orchestrator build cases

A packet builds on `gemini-pro-orchestrator-neon`, not Hydrogen, when any of these holds:

- Multi-file debugging: the cause is unknown, or the symptom and the likely cause sit in different modules.
- Complex refactor: scope spans 3 or more files or 2 or more modules, or it changes a shared type, protocol or interface that has call sites.
- Agentic workflow: the acceptance command needs many build and test iterations, such as an SDK upgrade, an API migration, a suite with many failures, a flaky test hunt, or performance work against a benchmark.
- A Hydrogen packet failed once.

Everything else builds on Hydrogen. No packet uses a `gemini-4-neon` or `gemini-4-carbon` model.

## Carbon cases

Carbon (`gemini-4-carbon-high`) is the strongest Gemini 4 model. It reads more of the codebase and spends more thinking tokens than Neon, and it draws on the same Gemini quota pool, so it is a rung above Neon and never the default for interactive work. Like Neon it only thinks; a build that needs it uses `gemini-pro-orchestrator`, where Carbon plans and Hydrogen executes. Use it only when one of these holds:

- Deep diagnosis: a long-running root-cause investigation, such as a cause spread across modules, an intermittent failure, or one that needs many hypotheses tested. Start it on Carbon instead of Neon.
- Neon got stuck: its root cause did not survive the repro test, or it keeps circling the same hypotheses.
- Adversarial review: the diff touches concurrency, a persisted format or a shared protocol, and a second opinion is worth the quota.
- Architecture: a brief that changes a shared type or persisted shape, planned before any packet is written.

## Loop

1. Brief. Claude writes `.plans/brief.md`. No codebase exploration first; Neon does that.
2. Plan. Neon reads the brief and the code and writes the packets:
   ```
   cc-agy ask --title "plan: <short topic>" --model gemini-4-neon-high --mode accept-edits "Read .plans/brief.md and the code it touches. Write task packets .plans/T1.md, .plans/T2.md in the format of .plans/FORMAT.md. Packets must not share files. Pick model per the Orchestrator build cases in .plans/FORMAT.md. Write nothing outside .plans/. Reply with one line per packet: id, model, scope, acceptance."
   ```
   Claude reads only that reply and runs `git status --short` to confirm nothing outside `.plans/` changed.
3. Tests. When the acceptance test does not exist yet, the first run of each packet is a test run: `cc-agy start` with `model: gemini-pro-orchestrator-neon`, goal "write tests that fail on the current code", acceptance a build-only command (`swift build --build-tests`). Claude reads the test diff, which is short, and runs it to see it fail. This is the one diff Claude always reads, because the tests set the bar.
4. Build. Edit the packet's model back to its build model and `cc-agy start .plans/T1.md --handoff handoff.md` in the same worktree. Up to 3 packets at once, then `cc-agy wait --all --timeout 540`, repeating while it prints "still running".
5. Review. Neon reviews each passing build. Headless agy cannot run commands without skipping permissions, so the diff goes into the prompt:
   ```
   cd <worktree>; cc-agy ask --title "review T1" --model gemini-4-neon-high --mode plan "Review this diff against the packet. Read repo files for context, do not edit or run commands. Check correctness <plus the risky cases you name>, and scope creep. Reply PASS, or at most 10 issues as file:line plus one sentence.
   PACKET:
   $(cat .plans/T1.md)
   DIFF:
   $(git diff <test-commit>..HEAD)"
   ```
   Claude checks test immutability itself: `git diff <test-commit>..HEAD --name-only -- <test dirs>` must be empty.
6. Gate. Claude reruns the acceptance command, runs `git diff --stat <base>..HEAD`, and reads Neon's verdict. Issues go back through `cc-agy continue T1 "<verdict>"`, one round.
7. Escalate after that round: Hydrogen packets go to the Neon Orchestrator, then the Carbon Orchestrator (`gemini-pro-orchestrator`), then Claude. Neon Orchestrator packets go to the Carbon Orchestrator, then Claude.
8. Merge passing branches (`agy/T1`) one at a time and run the full suite after each merge.

## Bugs

Neon handles most interactive debugging. Carbon takes deep, long-running investigations from the start, and any bug where Neon gets stuck.

    bug report
      → Neon read-only (Carbon for a deep investigation): root cause as file:line and the test that should reproduce it
        → Neon Orchestrator test run writes that test
          → Claude runs the test, sees it fail (profiling or bisecting a live bug stays with Claude)
            → build on the Neon Orchestrator, acceptance is that test
    Neon's cause is wrong, the repro test does not fail, or Neon is stuck → repeat the diagnosis run on Carbon high

## Docs and research

    spec, backlog, design → Neon read-only gathers facts → Claude writes the doc
    learning note, README, API reference → Hydrogen drafts from the diff → Claude edits for humanizer rules
    commit messages → Claude
    codebase question → Neon read-only (Hydrogen for one module)
    one web fact → Claude WebSearch standard
    multi-source web research → Neon read-only with search_web, links included → Claude checks the claims a decision rests on
    SEO or security audit → Claude runs the skill → each finding becomes a brief

## Read-only agy

```
cc-agy ask --title "<short topic>" --model gemini-4-neon-high --mode plan "<question>. Answer in under 30 lines, file:line plus one sentence each."
```

Plan mode cannot edit files. Always name an output cap, since Claude pays to read whatever comes back. Neon hallucinates more than Hydrogen (13.9% vs 8.7%), so every claim about code cites file:line and Claude spot-checks one before acting on it. agy has `search_web` but no URL fetch tool.

## Models

`agy models` is the source of truth for slugs.

| Slug | Efforts | Use |
|---|---|---|
| `gemini-4-hydrogen-*` | low, medium, high, xhigh | Default builder (`high`); `medium` for doc drafts and one-module lookups |
| `gemini-4-neon-*` | low, medium, high, xhigh | Thinking only: plan, interactive debugging, review, research (`high`) |
| `gemini-4-carbon-*` | low, medium, high | Deep root-cause investigations and bugs Neon got stuck on, see Carbon cases |
| `gemini-4-argon-*` | low, medium, high | Quota overflow (own weekly limit), or code written against docs where a guessed API is costly |
| `gemini-pro-orchestrator-neon` | none | Test runs and complex builds |
| `gemini-pro-orchestrator` | none | Carbon planner, last build rung before Claude |
| `gemini-pro-orchestrator-argon` | none | Complex builds when the Gemini pool is low |
| `gemini-3.8-flash-*` | low, medium, high | Mechanical packets or quota overflow |
| `claude-sonnet-5-5-*` | low, medium, high | Overflow builds on agy's Claude and GPT pool |
| `claude-opus-5-5-*` | low, medium, high | Overflow thinking on the same pool |
| `gpt-oss-120b-medium` | medium | Last resort, mechanical packets only |
| `codex` | none | Codex CLI default model, optional builder or first fallback after agy pools |
| `codex/<model>`, `*-codex` | none | Specific Codex model via `codex exec --json`, without drawing on agy quota pools |

Orchestrator slugs take no effort suffix; agy rejects one, and `cc-agy` leaves it off whatever the packet's `effort` says. Codex slugs (`codex`, `codex/<model>`, `*-codex`) also take no effort suffix and run through `codex exec --json` without drawing on agy quota pools. The executor is Hydrogen unless agy's settings change it. Neon's context is 512K in Antigravity; Carbon's is unconfirmed.

## Quota

Check with `agy -p "/usage"`. When the Gemini pool is low, thinking falls back to Argon, then `claude-opus-5-5-high`. Building falls back to the Argon Orchestrator, then 3.8 Flash, then `claude-sonnet-5-5-high`, then GPT-OSS. The Claude models run inside agy and draw on its Claude and GPT pool, not on the Claude plan. When agy's Gemini, Argon, Flash, and Claude/GPT pools are out, fall back to Codex (`codex` or `codex/<model>`) first. When Codex is out or unavailable too, follow Claude-only mode in the Roles section of CLAUDE.md: ask the user, and they turn it on with `touch ~/.claude/solo`.

## Packet

```markdown
---
id: T3
title: coupon rules
model: gemini-4-hydrogen
effort: high
acceptance: npm test -- cart
scope: [src/cart/**, src/api/cart.ts]
---
# Goal
<what to build>
# Constraints
<rules, interfaces to keep>
```

Copy this block to `.plans/FORMAT.md` before the plan step, together with the Orchestrator build cases, replacing any older copy. `cc-agy` joins model and effort into the slug `agy models` lists (`gemini-4-hydrogen-high`), except for Orchestrator and Codex models. A packet can set `model: codex` or `model: codex/<model>` either on purpose or as quota fallback. The working tree must be clean before `start`; packets under `.plans/` are ignored for that check.

## Rollover

Every packet starts a new agy conversation. The result block ends with a context line.

Orchestrator runs report no context percentage, so only a checkpoint triggers a rollover for them.

- Context below 50% and no checkpoints: follow up with `cc-agy continue`. It refuses otherwise.
- 50% or more, or any checkpoint: write a handoff file (files changed, what still fails, decisions) from the result and `git diff --stat`, then `cc-agy start .plans/T3.md --handoff handoff.md`. The new run continues in the same worktree with the packet plus the handoff.

## Rules

- Never pass `-c` to agy; `cc-agy` always resumes by conversation id.
- Builders run unattended with permissions skipped, inside their worktree only.
- Open the run log only when a run fails; the result block names its path.
- `cc-agy cancel T3` stops a run.
