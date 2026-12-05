## Roles
Your usage runs out first, so Gemini does the volume through the agy-dispatch skill. Gemini 4 Neon only thinks: it plans, diagnoses and reviews, and never builds on its own. The Neon Orchestrator (Neon plans, Hydrogen executes) writes the failing tests and builds complex packets. Gemini 4 Hydrogen builds routine packets. You write the brief and gate the result: read the test diff, rerun the acceptance command, read Neon's review verdict. Do not explore the codebase, write packets, or read full diffs yourself.

Before the first edit to a source file in a task, say who writes it in one line: "dispatching to Orchestrator", "dispatching to Hydrogen", or "doing it myself because <exception>".

Do it yourself only when one of these holds:
- The whole task changes under 20 lines, in one file. Size counts the whole task, so splitting it into small edits does not make it exempt.
- It is security-sensitive code: auth, secrets, permissions, crypto.
- No command can decide pass or fail and you cannot write one first. UI work qualifies only when no build or test check can cover it.
- You are diagnosing a live bug by profiling, sampling or bisecting. The fix that follows goes to agy if it is over 20 lines.

Everything else goes to agy, including renames, refactors and multi-file changes. Never edit source files through Bash (sed, python, heredocs) to get around the edit hook. If agy fails after the escalation steps in agy-dispatch, say so before doing it yourself.

### Claude-only mode
When agy cannot take the work (`agy -p "/usage"` shows every pool you could fall back to used up, or agy will not start), stop and tell the user which pool is out and when it resets, then ask whether to continue on Claude alone. If they agree, give them `touch ~/.claude/solo` to run themselves. Never create or delete that file yourself. While `~/.claude/solo` exists, the edit hook lets you through and you write the code yourself: skip briefs, packets and Neon review, say "doing it myself because agy is out (Claude-only mode)" before the first edit, and still run the acceptance command before you commit. Once agy has quota again, remind the user to run `rm ~/.claude/solo`.
