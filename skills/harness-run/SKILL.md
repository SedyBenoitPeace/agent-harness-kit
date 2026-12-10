---
name: harness-run
description: Use when asked to run, work through, or build several features, a whole milestone, or "the rest of the plan" in one conversation on a repo using the long-running-agent harness — orchestrates one fresh subagent per feature (each a full harness-session) so the main context stays small.
---

# Harness Run

Orchestrates many harness sessions from one conversation. The main chat
only picks the next feature, dispatches it, and checks the result; each
feature runs as a normal harness-session inside a fresh built-in
subagent, so the orchestrator's context does not grow per feature.
Sessions already recover everything from the repo, so a fresh context
costs nothing.

**Announce at start:** "Using harness-run to orchestrate feature sessions."

For a run that keeps going past blocked features and ends with a report,
the human invokes the separate `harness-continuous` command; this skill
stays interactive and stops at the first problem.

## Workflow

Once, at the start of a fresh run (not on each loop, not when resuming a run
whose lanes are still busy: `.harness-run/busy` lists ids or `../<repo>-<id>`
worktrees exist; then keep the run as it is): once the first step-1
`context.sh` is clean, run `bash scripts/run-start.sh <target>`. It writes the run
state and prints `BOARD: <path>`, the live run board; put that line in your
first progress line. It empties `busy`, so run it before any lane starts.
It refuses (exit 1, no run state) while `check-entries.sh` finds a problem:
for each `ENTRY:` line, fix that FEATURES.json entry from its plan section
(`depends_on` = ids it cannot build or test without, `[]` for none; `paths` =
the files it changes, never a whole top-level folder), commit FEATURES.json
alone and run it again; on `KIT: stale`, report and STOP (the kit must be
updated first). `ORDER?:` lines are a hint: drop a dependency that is only
order. `SWEEP?:` lines are a hint too: a feature that must go after the ones
it names (a sweep or rename) gets them in `depends_on`, its other parts split
out; commit FEATURES.json alone before the first lane. On a host whose child
tasks run on other providers (Children on other providers), pass
`--providers <the host's list, in its order>` to run-start.sh.

1. Run `bash ../harness-session/scripts/context.sh` (path relative to this
   skill) from the target repo root.
   - Exit 3 / 2, a dirty worktree, `UPGRADE: offer`, or a `PREFLIGHT:`
     line → do not orchestrate; run one normal harness-session so the
     human sees and decides it, then STOP.
   - `NEXT: none` → report "run complete" and STOP.
2. Note the `NEXT:` id and its milestone (`M<n>`). Stop at the milestone
   boundary: when the next id belongs to a different milestone than the
   first one this run dispatched, report and STOP.
   Also stop at the cap (default 10 features per run; the human may name another), or when `.harness-run/STOP` exists (delete it, report "stopped by STOP").
3. Run `bash scripts/dispatch.sh <target> <cli> <id> [retries]` (path relative
   to this skill; `retries` = the feature's `eval_attempts`, 0 for a first
   build). It prints the agent to dispatch (`harness-builder-<size>` when
   that agent exists for the CLI, else `harness-builder`, both generated per
   CLI by `../../scripts/gen-agents.sh`) and appends `<id> <size> <reason>` to `.harness-run/models.log`
   on every CLI but Claude Code, whose hook logs its own. A retry (a feature
   rebuilt after an evaluator NEEDS_WORK) dispatches the next size up.
   Exit 3 (`AGENT: missing`): the repo has no builder agent for this CLI.
   Run `../../scripts/gen-agents.sh <target>`, commit the agent files
   (explicit paths), tell the human to restart the CLI (it reads agents
   only at start) and invoke harness-run again, then STOP. Never brief a
   general-purpose or built-in subagent to act as the builder.
   Dispatch the named agent itself (Copilot CLI: the task tool's
   `agent_type` set to that name) with a brief, never the plan's path.
   A `SPAWN:` line is a spawn argument: on Codex pass `fork_turns: "none"`
   to every `spawn_agent` in this skill (builders, evaluators, lanes);
   omitted, Codex forks the orchestrator's whole history into the subagent,
   so it starts from hundreds of thousands of tokens and your old instructions.
   The brief:
   "Run one harness session for <id>, inline. Start with
   `bash <this skill's folder>/../harness-session/scripts/context.sh --brief`
   and follow its Session protocol; do not cat SKILL.md, AGENTS.md,
   docs/agents/, FEATURES.json or the plan. End with the SESSION line."
   followed by the output of `bash scripts/feature.sh <id> <target>` (path
   relative to this skill: the feature entry and its plan section), pasted
   as is. Own tools only — never load an external workflow skill, and open no
   other skill's SKILL.md.
   When status.sh printed an `effort: <level>` line under `NEXT:`, the
   feature asks for that effort (protocol §1.4): set it as the dispatch
   tool's own effort setting if it has one, otherwise add the line
   "Effort: <level>." to the prompt. No line, no setting.
   When it printed a `paths:` line, add "Start reading from: <paths>." to
   the prompt, so the builder spends no round-trips finding its files.
4. Wait once: one blocking wait per builder — the CLI's own blocking
   wait with its longest timeout, or `bash scripts/wait-result.sh <id>`
   (prints `.harness-run/results/<id>.txt`, the builder's last act).
   Never poll: never short polls,
   never send a message to steer a running builder.
   Read script output only (`context.sh`, `status.sh`, results files), never
   SKILL.md, PROGRESS.md, FEATURES.json or a plan whole. A run resumed
   later starts in a fresh conversation. The result file's first line is
   the builder's final line:
   `SESSION: <id> · <passing|review|blocked> · gate <green|red> · <commit|reason>`
   A `review` line means the feature opted in (`evaluate` set): do the
   evaluator step below before step 5.
5. Verify from the repo, not from the subagent's word: run
   `bash ../harness-status/scripts/status.sh` and `git status --short`.
   The run continues only when `NEXT:` no longer names <id> and the
   worktree is clean.
   A `review` feature is not "next" (status.sh never selects it) but is not
   done either: it must leave `review` through the evaluator step.
6. When the builder reports `blocked` with reason `session budget` after a real
   resource limit, dispatch the same feature once in a fresh session at the same size.
   The builder resumes from its note. A second `session budget` stops like any `blocked`.
   Anything else — `blocked`, `gate red`, a missing SESSION line, <id>
   still next, or a dirty tree → relay the subagent's reason to the human
   in one or two lines and STOP. Do not retry or fix it yourself.
7. Print one progress line per feature (`<id> passing · <commit>`), then
   loop to step 1.

## Evaluator step

For a `review` session (only features with `evaluate` or `second_opinion`
set; absent means no evaluation and today's flow):

1. Record `git rev-parse HEAD`. Dispatch the named agent
   `harness-evaluator` (the evaluator at high or above: its effort setting
   if the dispatch tool has one, otherwise "Effort: high." in the prompt)
   with only: the feature entry, the commit range, its
   `bar`, whether `evaluate` is `ui` (QA mode), and — when any `paths`
   entry touches auth, payments, personal data or migrations — the
   security checklist. Never pass the builder's transcript (Codex:
   `fork_turns: "none"`). With children on 2+ providers (Children on other
   providers), the evaluator is a child on a provider other than the
   builder's, its task text `bash scripts/feature.sh <id> <target> --prompt
   evaluator --range <base>..<head>` plus the extras above; one provider
   or none → the named agent as here (M66-003). If the agent
   is missing, run `../../scripts/gen-agents.sh <target>`, commit the agent
   files, tell the human to restart the CLI, and STOP; never a stand-in subagent.
2. Integrity check: `git status --short` must be empty and HEAD unchanged.
   Anything else rejects the verdict (the evaluator is read-only, but a
   parent's elevated permissions can reach child agents): discard its
   changes, relay to the human, STOP.
3. **Second opinion** (only when the feature has `second_opinion`): run
   `bash scripts/second-opinion.sh <cli> <id> <base-commit> <target>` (path
   relative to this skill; base = the commit before the feature's first).
   It runs that vendor's agent read-only with the same evaluator
   instructions and prints `VERDICT: PASS|NEEDS_WORK|REJECTED`. The feature
   passes only when both verdicts are `PASS` (a feature with only
   `second_opinion` and no `evaluate` skips step 1's dispatch: the second
   opinion is the evaluation). `REJECTED` (it changed the repo) or exit 2
   (CLI missing) → relay to the human and STOP. `NEEDS_WORK` → step 5 with
   its findings, prefixed with the CLI's name.
4. Both `PASS` → write `docs/verification/<id>.md` (verdict,
   findings and date, and each CLI that judged it), set the feature `passing`, one `PROGRESS.md`
   line, commit explicit paths.
5. Either verdict `NEEDS_WORK` → put the findings in the feature's `notes`,
   set it back to `failing`, add 1 to `eval_attempts`, commit explicit
   paths; the next session starts from those notes.
6. `eval_attempts` reaching 2 → relay the findings to the human and STOP.
   Any other first line counts as `NEEDS_WORK`.

## Wizard for Needs a human

When a builder ends `blocked` with a `Needs a human:` note, or a plan's
`Before the run` lists a step only the human can do, write the human a
wizard before you relay or stop: `bash scripts/wizard.sh <target> <id>
[--check <cmd>] [step...]` (path relative to this skill) writes
`scripts/wizard-<id>.sh`: one prompt per step (no steps: the note itself),
then a check (default: the gate). Name a check that proves the step, such
as `test -n "${STRIPE_KEY:-}"`. Steps name a secret and where it goes,
never its value; the script refuses one that looks like a secret. Tell the
human to run it; do not commit it unless they ask.

## Parallel lanes

When `context.sh` prints `PARALLEL: <id> <id> …` (instead of
`PARALLEL: none`), those features declared `depends_on` / `paths` that
the script proved ready — never infer lanes yourself. Shared files do not
keep lanes apart (M69-001, a merge queue): only `exclusive_paths` and
`exclusive` do, and a conflict is resolved at merge as step 2 says. Lanes roll
(M46-001): a free slot is refilled as soon as any lane agent finishes,
never held for a whole batch. `.harness-run/busy` lists the ids whose lane
is running, one per line; empty it (`: > .harness-run/busy`) before a
run's first lane. Instead of Workflow steps 3–5:

1. **Start lanes.** For each id `PARALLEL:` lists: create its lane from the
   current branch (`git worktree add ../<repo>-<id> -b lane/<id>`), append
   the id to `.harness-run/busy`, and dispatch its builder in the
   background with the Workflow step 3 brief, its first sentence ending
   "inline, as a parallel lane in ../<repo>-<id>." (`context.sh --brief`
   runs in that worktree). Lanes implement, run their own verify, commit,
   and never touch FEATURES.json or PROGRESS.md; each puts its
   `Decisions:` line in its commit message body.
2. **Wait for the next finisher**, once per agent as in Workflow step 4
   (the CLI's completion notice, or `wait-result.sh` for each id), and
   handle only that lane:
   - `review` → run the Evaluator step inside the lane: the evaluator and
     the integrity check (clean tree, lane HEAD unchanged) use
     `../<repo>-<id>`, so merges on the current branch never disturb it.
     `NEEDS_WORK` → record the findings as step 5 says (on the current
     branch) and dispatch the rework builder into the same lane, with
     `retries` = `eval_attempts` and `feature.sh` run against the current
     branch, so it carries the notes. Its slot stays busy.
   - `passing` (or evaluator `PASS`) from a later milestone than the
     current branch's → mark it `<id> ready` in `.harness-run/busy` (it
     keeps its files, frees its slot) and merge it once the run reaches
     that milestone's branch.
   - `passing` (or evaluator `PASS`) → merge it with `bash
     scripts/merge-lane.sh <target> <id>` (conflicts only in
     `shared_paths` keep both sides); exit 1 (`CONFLICT:`) → the merge is
     aborted; run `merge-lane.sh <target> <id> --into-lane` (M69-002).
     `SYNCED:` → merge again. `RESOLVE:` → dispatch the lane's builder
     (same provider) into its lane with the lane brief plus the `BRIEF:`
     line; its slot stays busy; when it ends `passing` with gate green,
     merge again. A second `CONFLICT:`, or the resolve ending otherwise →
     keep its id in `.harness-run/busy` (so refills skip it), and
     redo it sequentially once it is the only id left. Run the full gate
     (`bash ../harness-session/scripts/run-gate.sh final <target>`).
     Green → flip the id to `passing` (with `docs/verification/<id>.md`
     when evaluated), add its `PROGRESS.md` entry (its `Decisions:` line
     from the commit message), commit explicit paths. Red → dispatch
     nothing new, let running lanes finish without merging them, then STOP
     and report.
   - `blocked` → relay it like Workflow step 6, start nothing new, let
     running lanes finish, then STOP; its worktree stays for inspection.
   Once its flip is committed, remove the id from `.harness-run/busy`, its
   worktree and its branch.
3. **Refill.** Run `context.sh --busy .harness-run/busy` (from the repo
   root; a run over a range adds `--through <last milestone>`). It lists only lanes that can start beside the running ones:
   their files, `exclusive` value and the `max_lanes` cap (default 5) are already taken, and a
   feature waiting on a running one appears once that one is merged and
   `passing`. Any ids → step 1. `PARALLEL: none` with lanes still busy →
   step 2. Nothing busy → Workflow step 1 (status.sh + clean tree, then the
   next feature or batch).

Every lane counts toward the cap. A feature runs outside a lane (Workflow
steps 3–5) only when no lane is busy, so the current branch has one writer
at a time.

**No subagent tool** (the agent cannot dispatch subagents): run one
normal harness-session for `NEXT:` in this conversation and STOP — tell
the human to clear the context and invoke harness-run again.

The orchestrator never reads diffs or gate logs itself; a feature's
details stay in its subagent, its commit, and `PROGRESS.md`.

## Children on other providers

When the host can start child tasks on providers other than its own (T3
Code: `orchestrator_capabilities` lists the providers that can run a
cross-provider child, `delegate_task` starts one), builders go there instead
of Workflow step 3's named agent (M66-002):

- run-start.sh got `--providers` (Workflow); `dispatch.sh` then prints
  `VIA: <provider>` (M69-004): send that builder to that provider, never
  another by judgement. Only if it fails to start, use the next listed one
  and pass `--via <it>` to a second `dispatch.sh` call.
- Name the provider only, never a model: the host runs that provider's
  default model, which is the human's setting. Effort comes from the size
  `dispatch.sh` printed (small low, medium medium, large high) through the
  option name the host reports for that provider.
- The task text is the output of `bash scripts/feature.sh <id> <target>
  --prompt builder [--lane ../<repo>-<id>]`, pasted as is: it carries the
  builder role, so this is the one case a child that is not the named agent
  builds. Never type or edit a brief.
- The board shows the provider `dispatch.sh` logged; a provider that fails
  to start a child is dropped for the rest of the run.

Waiting, verifying, merging and the Evaluator step are unchanged. No such
host (or only its own provider) → Workflow step 3, unchanged.

## Red flags

| Thought | Reality |
|---|---|
| "The subagent said passing, next one" | Verify with status.sh + clean tree first. |
| "Let me look at the diff to be sure" | Never. The commit and the gate are the proof. |
| "I'll pass the plan path, the builder can read it" | Paste `feature.sh <id>`; the builder never reads the plan. |
| "Blocked — I'll just fix it here" | Relay the blocker and stop; the human decides. |
| "Next milestone is ready too, keep going" | Stop at the milestone boundary. |
| "No subagents here, I'll run them all in this chat" | One session, then stop. That is the whole point. |
| "No builder agent, a general-purpose one can act as it" | `AGENT: missing`: generate the agents, commit, restart, re-invoke. |
| "I'll pick the best model for this feature" | Provider only, host order; the host picks the model. |
