---
name: harness-continuous
description: Starts a continuous run when invoked by name (harness-continuous), never from a keyword — builds feature after feature with one fresh subagent each, skips what it cannot finish instead of stopping, and ends with a script-built run report. Never asks the human anything mid-run. Optional start instruction, a cap ("cap 20") or a milestone range ("through M21"). For an interactive run that stops at the first problem, use harness-run.
---

# Harness Continuous

The human invokes this command and walks away. It keeps going past
features it cannot finish, then leaves a report: what got done, what was
skipped and the question each skip needs answered, what was not started
and why. It reuses harness-run's dispatch and verify steps **by
reference** and adds only the rules below. It needs the CLI's normal
permissions only — never a skip-all-permissions flag.

**Announce at start:** "Using harness-continuous for an unattended run."

## Rules

- Never asks the human anything during the run. An unclear start
  instruction means the defaults: cap 10, stop at the milestone boundary.
- Never push. Never discard work: leftover changes are stashed, not reset.
- Own tools only — never load an external workflow skill.
- Run state lives in `.harness-run/` at the repo root, a plain folder any
  agent can write (never committed, kept out of git by `.gitignore`):
  `.harness-run/start` (the start commit), `.harness-run/skip` (one id per
  line), `.harness-run/STOP` (the human creates it to end the run after the
  current feature).

## Start

1. Run `bash ../harness-session/scripts/context.sh` (path relative to this
   skill) from the target repo root. Any **baseline problem** → write the
   report (see End) with that reason and STOP: exit 2 or 3, a dirty
   worktree, `UPGRADE: offer`, a `PREFLIGHT:` line, or a red baseline gate
   (`bash ../harness-session/scripts/run-gate.sh baseline <target>`).
2. Run `bash ../harness-run/scripts/run-start.sh <target>`. If `git check-ignore`
   fails it ignores `.harness-run/` (committing `.gitignore` alone), writes `start`, empties
   `skip`, deletes a `STOP` left over from an earlier run, and archives the
   previous run's logs under `.harness-run/previous/<its start commit>/`.
   It refuses (exit 1) on `ENTRY:` or `KIT: stale` lines: fix each `ENTRY:`
   entry from its plan section as harness-run's Workflow says, commit
   FEATURES.json alone and run it again; `KIT: stale` is a baseline problem.
   `SWEEP?:` lines and `--providers` work as in harness-run's Workflow.
   Invoking the command is the signal to start. It prints `BOARD: <path>`
   (the live run board): put that line in your first progress line to the human.

## Loop

1. Run `bash ../harness-session/scripts/context.sh --skip .harness-run/skip
   --unattended` (plus `--through <last milestone>` for a range). A
   `  not a lane: <id> — <reason>` line says why a feature waits; never
   overrule it by hand, report it instead.
   Stop (then End) when: `NEXT: none` · the feature cap is reached
   (default 10, the human may name another; every dispatched feature
   counts, skips included) · `.harness-run/STOP` exists (delete it,
   then stop).
2. **Milestone boundary:** when `NEXT` belongs to a different milestone
   than the current one, stop there by default. If the start instruction
   named a range ("through M21") and the next milestone is within it,
   create that milestone's branch from the current one (stacked branches,
   no push) and continue; beyond the range, stop.
3. Dispatch and verify exactly as harness-run Workflow steps 3–5 (the agent
   harness-run's `scripts/dispatch.sh` names, `harness-builder-<size>` or `harness-builder`,
   with the retry step-up and models.log line, its single wait for the `SESSION:` line
   (one blocking wait per builder, never short polls, never send a message to steer a running builder,
   script output only, a fresh conversation on resume), then `status.sh --skip
   .harness-run/skip` and `git status --short` as proof), including its
   Evaluator step and rolling Parallel lanes. A lane harness-run would stop
   for (blocked, red gate, second NEEDS_WORK) becomes a skip instead (a red gate after its merge: undo that merge
   first, `git reset --hard ORIG_HEAD`): the other lanes keep rolling and
   its slot is refilled (refill with `context.sh --skip .harness-run/skip
   --busy .harness-run/busy --unattended`, plus `--through <last milestone>`
   when the start instruction named a range). Lanes cross milestones
   (M61): a later milestone's lane builds early and merges, without asking,
   once its milestone branch exists. `--unattended` lets a feature build on
   a dependency that is `deferred` with `Needs a human: verify` (built,
   merged, green, only a human check left); a note asking the human to
   approve before dependents start still holds them.
   `dispatch.sh` exit 3 (`AGENT: missing`) is not a skip: generate and
   commit the agent files as harness-run says, then End with the reason
   "restart the CLI to load the builder agents" (never a stand-in subagent).
4. Verified (`NEXT` no longer names the id, tree clean) → print
   `<id> passing · <commit>`, loop.
5. When the builder reports `blocked` with reason `session budget` after a real
   resource limit, retry once in a fresh session at the same size from its resume
   point. A second `session budget` is a skip (below).
   **Skip, don't stop,** when the session is `blocked`, its gate is red,
   the evaluator returned NEEDS_WORK twice, or `second-opinion.sh` exited 2
   or printed `VERDICT: REJECTED` (where harness-run would STOP and relay):
   1. leftover changes → `git stash push -u -m "harness-run skip <id>"`;
   2. append to the feature's `notes`: "Unattended <date>: skipped —
      <reason>. Question for the human: <one question>";
   3. commit FEATURES.json only ("harness-run: skip <id>");
   4. add the id to `.harness-run/skip`; loop.
6. A dispatch that produced neither a commit nor a recorded skip (no
   SESSION line, id still next, dirty tree) → stop, leaving the tree as it
   is, and End.

**No subagent tool:** run one harness-session inline for `NEXT:`, then End.

## End

First, for the CLI running this session, run
`bash ../harness-run/scripts/usage-<cli>.sh <start-commit>` when that script
exists (it appends token counts to `.harness-run/usage.log`); no script, no
tokens, and the report is unchanged. Then run
`bash ../harness-run/scripts/run-report.sh <start-commit> --skip
.harness-run/skip --stop-reason "<why the run stopped>"`. After the
report, run `bash ../harness-status/scripts/archive-features.sh`: it moves
milestones whose features are all passing or superseded out of
`FEATURES.json` into `docs/features-archive.json`, so later sessions read
less. Commit the report file it printed, plus `FEATURES.json` and
`docs/features-archive.json` when the archive printed milestones (explicit
paths), and print the report path as the last line. If
the report script cannot run (exit 2, e.g. no `FEATURES.json`), skip the
file and print the stop reason as the last line instead. Skips
and stashes are recoverable from the report and `git stash list`.

## Red flags

| Thought | Reality |
|---|---|
| "I'll ask the human how to proceed" | Never asks. Skip with a question in the notes. |
| "Blocked — stop the run" | That is harness-run. Here a blocker is a skip. |
| "Discard the half-done changes" | Stash them; nothing is ever thrown away. |
| "Next milestone is ready, keep going" | Only when the start instruction named a range. |
| "Push the branch when done" | Never push; the owner decides. |
