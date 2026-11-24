---
name: agy-dispatch
description: Use for any coding, debugging, refactor, analysis, research or doc-drafting task that is not one of Claude's exceptions. Gemini 4 Neon plans, diagnoses and reviews, Gemini 4 Hydrogen builds routine packets, Gemini 4 Carbon takes the hardest diagnosis and review, and Claude only briefs and gates.
---

# agy-dispatch

Claude's usage runs out first, so Gemini does the volume and Claude spends tokens only where a wrong call is expensive. Neon is the planner, diagnostician and reviewer. Hydrogen is the builder for routine packets. Claude writes a short brief, checks the tests that define pass and fail, reruns the acceptance command, and reads Neon's review verdict. Claude does not read full diffs, explore the codebase, or write packets by hand.

## Who does what

    Claude
      → brief: goal, constraints, acceptance in words (under 15 lines)
      → gate: reads the test diff, reruns acceptance, reads Neon's verdict, merges, commits
    Neon (gemini-4-neon-high)
      → reads the code, writes packets, writes failing tests, diagnoses bugs, reviews builds
      → builds packets that match a Neon-first case
    Hydrogen (gemini-4-hydrogen-high)
      → builds routine packets: one module, narrow scope, clear test
      → quick lookups inside one module

Claude still writes it directly when the whole task is under ~20 lines in one file, or touches auth, secrets, permissions or crypto.

## Neon-first build cases

A packet builds on Neon, not Hydrogen, when any of these holds:

- Multi-file debugging: the cause is unknown, or the symptom and the likely cause sit in different modules.
- Complex refactor: scope spans 3 or more files or 2 or more modules, or it changes a shared type, protocol or interface that has call sites.
- Agentic workflow: the acceptance command needs many build and test iterations, such as an SDK upgrade, an API migration, a suite with many failures, a flaky test hunt, or performance work against a benchmark.
- A Hydrogen packet failed once.

Everything else builds on Hydrogen.

## Carbon cases

Carbon (`gemini-4-carbon-high`) is the strongest Gemini 4 model. It reads more of the codebase and spends more thinking tokens than Neon, and it draws on the same Gemini quota pool, so it is a rung above Neon and never the default. Use it only when one of these holds:

- Diagnosis: Neon's root cause did not survive the repro test, or the cause spans modules and Neon was already wrong once.
- Adversarial review: the diff touches concurrency, a persisted format or a shared protocol, and a second opinion is worth the quota.
- Architecture: a brief that changes a shared type or persisted shape, planned before any packet is written.

## Loop

1. Brief. Claude writes `.plans/brief.md`. No codebase exploration first; Neon does that.
2. Plan. Neon reads the brief and the code and writes the packets:
   ```
   cc-agy ask --title "plan: <short topic>" --model gemini-4-neon-high --mode accept-edits "Read .plans/brief.md and the code it touches. Write task packets .plans/T1.md, .plans/T2.md in the format of .plans/FORMAT.md. Packets must not share files. Pick model per the Neon-first cases in .plans/FORMAT.md. Write nothing outside .plans/. Reply with one line per packet: id, model, scope, acceptance."
   ```
   Claude reads only that reply and runs `git status --short` to confirm nothing outside `.plans/` changed.
3. Tests. When the acceptance test does not exist yet, the first run of each packet is a Neon test run: `cc-agy start` with `model: gemini-4-neon`, goal "write tests that fail on the current code", acceptance a build-only command (`swift build --build-tests`). Claude reads the test diff, which is short, and runs it to see it fail. This is the one diff Claude always reads, because the tests set the bar.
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
7. Escalate after that round: Hydrogen packets go to Neon `high`, then Neon `xhigh`, then Claude. Neon packets go to Neon `xhigh`, then Carbon `high`, then Claude.
8. Merge passing branches (`agy/T1`) one at a time and run the full suite after each merge.

## Bugs

    bug report
      → Neon test run: write a test that reproduces it, report root cause as file:line
        → Claude runs the test, sees it fail, reads the cause (profiling or bisecting a live bug stays with Claude)
          → build on Neon, acceptance is that test
    Neon's cause is wrong or the repro test does not fail → repeat the diagnosis run on Carbon high

## Docs and research

    spec, backlog, design → Neon read-only gathers facts → Claude writes the doc
    learning note, README, API reference → Neon medium drafts from the diff → Claude edits for humanizer rules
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

- `gemini-4-neon-high`: planner, test writer, reviewer, diagnostician, Neon-first builds, research. Context is 512K in Antigravity.
- `gemini-4-neon-xhigh`: last step before Claude, about 1.7 times the cost of `high`.
- `gemini-4-neon-medium`: doc drafts.
- `gemini-4-carbon-high`: hard diagnosis, adversarial review, architecture planning (see Carbon cases). Effort is low, medium or high only; there is no `xhigh`, so a packet with a Carbon model and `effort: xhigh` fails. Shared Gemini pool, no published speed or cost figure against Neon, so check `/usage` after the first runs. Its context window is unconfirmed; the notch percentage assumes 1M.
- `gemini-4-hydrogen-high`: routine builds and one-module lookups.
- `gemini-4-argon-high`: quota overflow only (own weekly limit), or code written against docs where a guessed API is costly.
- `gemini-3.8-flash-*`: mechanical packets or quota overflow.
- Orchestrator (including the Carbon-planned `gemini-pro-orchestrator`): skip. It ignores `--effort` and does its own planner and executor hand-offs, which `cc-agy` packets already do.

## Quota

Check with `agy -p "/usage"`. When the Gemini pool is low, fall back in order: Argon, then 3.8 Flash, then `claude-sonnet-5-5-high` inside agy, which draws on agy's Claude and GPT pool and not on the Claude plan.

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

Copy this block to `.plans/FORMAT.md` before the plan step, together with the Neon-first cases. `cc-agy` joins model and effort into the slug `agy models` lists (`gemini-4-hydrogen-high`). The working tree must be clean before `start`; packets under `.plans/` are ignored for that check.

## Rollover

Every packet starts a new agy conversation. The result block ends with a context line.

- Context below 50% and no checkpoints: follow up with `cc-agy continue`. It refuses otherwise.
- 50% or more, or any checkpoint: write a handoff file (files changed, what still fails, decisions) from the result and `git diff --stat`, then `cc-agy start .plans/T3.md --handoff handoff.md`. The new run continues in the same worktree with the packet plus the handoff.

## Rules

- Never pass `-c` to agy; `cc-agy` always resumes by conversation id.
- Builders run unattended with permissions skipped, inside their worktree only.
- Open the run log only when a run fails; the result block names its path.
- `cc-agy cancel T3` stops a run.
