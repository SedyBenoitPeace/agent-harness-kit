#!/usr/bin/env bash
# harness-upgrade-structure: bring a repo that ALREADY has a harness up to the
# structure the installed plugin ships. Idempotent; stages and commits nothing.
# Usage: upgrade.sh [--ddd] [TARGET_DIR]    (default: current directory)
# --ddd: also opt in to domain-driven design (GLOSSARY.md, docs/adr/), M57-002.
# Prints OK: / CHANGED: / TODO: lines. TODO lines need a human or an agent.
# Exit codes: 0 done; 2 refused (not a git repo, dirty tree, branch taken);
# 3 no harness here (use harness-initial-setup).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SKILLS="$HERE/../.."
TEMPLATES="$SKILLS/harness-initial-setup/templates"
GEN_AGENTS="$SKILLS/../scripts/gen-agents.sh"

ddd=0; args=()
for a in "$@"; do if [ "$a" = --ddd ]; then ddd=1; else args+=("$a"); fi; done
cd "${args[0]:-.}"
if [ ! -f FEATURES.json ] || [ ! -f PROGRESS.md ]; then
  echo "HARNESS NOT INITIALIZED: FEATURES.json and/or PROGRESS.md missing."
  echo "This command is for repos that already have a harness; use the harness-initial-setup skill here."
  exit 3
fi
command -v jq >/dev/null || { echo "ERROR: jq is required" >&2; exit 2; }
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "refusing: not a git repository" >&2; exit 2; }
if [ -n "$(git status --short)" ]; then
  echo "refusing: dirty worktree — commit or stash your changes first" >&2
  exit 2
fi

# never upgrade on the default branch: branch off it
default="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
if [ -z "$default" ]; then
  for b in main master; do
    if git show-ref --verify --quiet "refs/heads/$b"; then default="$b"; break; fi
  done
fi
current="$(git branch --show-current)"
if [ -n "$default" ] && [ "$current" = "$default" ]; then
  git switch -q -c harness-upgrade 2>/dev/null \
    || { echo "refusing: branch harness-upgrade already exists — switch to it or delete it" >&2; exit 2; }
  echo "BRANCH: created harness-upgrade from $default"
else
  echo "BRANCH: ${current:-detached HEAD}"
fi

# protocol copies: the session core plus the parts read only when needed (M28-002)
mkdir -p docs/agents
for f in harness-protocol.md harness-protocol-planning.md harness-protocol-runs.md harness-protocol-maintenance.md; do
  dest="docs/agents/$f"
  if [ ! -f "$dest" ]; then
    cp "$TEMPLATES/$f" "$dest"
    echo "CHANGED: $dest (was missing; copied from the plugin)"
  elif cmp -s "$TEMPLATES/$f" "$dest"; then
    echo "OK: $dest is current"
  else
    cp "$TEMPLATES/$f" "$dest"
    echo "CHANGED: $dest (recopied whole from the plugin; re-add any local notes the old copy had — see git diff)"
  fi
done

# harness-run line in AGENTS.md
if [ ! -f AGENTS.md ]; then
  echo "TODO: AGENTS.md is missing — copy and adapt $TEMPLATES/AGENTS.md.tmpl"
elif grep -q 'harness-run' AGENTS.md; then
  echo "OK: AGENTS.md mentions harness-run"
else
  para="$(awk '/^To work through several features/{p=1} p{print} p&&/§2\.7\)/{exit}' "$TEMPLATES/AGENTS.md.tmpl")"
  [ -n "$para" ] || { echo "upgrade: harness-run paragraph not found in AGENTS.md.tmpl" >&2; exit 2; }
  printf '\n%s\n' "$para" >> AGENTS.md
  echo "CHANGED: AGENTS.md (added the harness-run line)"
  lines="$(wc -l < AGENTS.md | tr -d ' ')"
  [ "$lines" -le 100 ] || echo "TODO: AGENTS.md is now $lines lines (limit 100) — trim it"
fi

# read rule in AGENTS.md (M38-003): the template's Rules line, inserted
# right under "## Rules" (appended when the section was renamed).
# shellcheck disable=SC2016 # the backticks are literal markdown
if [ -f AGENTS.md ]; then
  rule="$(grep -m1 '^- Read rule:' "$TEMPLATES/AGENTS.md.tmpl")"
  [ -n "$rule" ] || { echo "upgrade: read rule not found in AGENTS.md.tmpl" >&2; exit 2; }
  old_rule='- Read rule: `grep -n` first, then `sed -n` ≤80 lines; never `cat` a source file over 200 lines.'
  # Replace only the exact wording shipped in 3.15 and 3.30.
  chained_rule="${old_rule%.}"'; one read per command, never chained (`sed …; sed …; rg …`).'
  if grep -qxF -- "$rule" AGENTS.md; then
    echo "OK: AGENTS.md has the read rule"
  elif grep -qxF -e "$old_rule" -e "$chained_rule" AGENTS.md; then
    tmp="$(mktemp)"
    awk -v o="$old_rule" -v c="$chained_rule" -v r="$rule" '$0 == o || $0 == c { print r; next } { print }' AGENTS.md > "$tmp"
    cat "$tmp" > AGENTS.md; rm -f "$tmp"
    echo "CHANGED: AGENTS.md (updated the read rule)"
  elif grep -qE '^[[:space:]]*-[[:space:]]+Read rule:' AGENTS.md || grep -qF 'never `cat` a source file over 200 lines' AGENTS.md; then
    echo "OK: AGENTS.md kept the custom read rule"
  else
    tmp="$(mktemp)"
    if grep -qx '## Rules' AGENTS.md; then
      awk -v r="$rule" '$0 == "## Rules" { print; if ((getline l) > 0) { if (l == "") print l; print r; if (l != "") print l } else print r; next } { print }' AGENTS.md > "$tmp"
    else
      cat AGENTS.md > "$tmp"; printf '\n%s\n' "$rule" >> "$tmp"
    fi
    cat "$tmp" > AGENTS.md; rm -f "$tmp"
    echo "CHANGED: AGENTS.md (added the read rule)"
    lines="$(wc -l < AGENTS.md | tr -d ' ')"
    [ "$lines" -le 100 ] || echo "TODO: AGENTS.md is now $lines lines (limit 100) — trim it"
  fi
fi

# "Needs a human" line in AGENTS.md (M29-002): a blocked session defers its
# own feature. Replaced only when it is still the template's old wording.
# shellcheck disable=SC2016 # the backticks are literal markdown
if [ -f AGENTS.md ]; then
  new_line="$(grep -m1 '^Never act; stop as `blocked`' "$TEMPLATES/AGENTS.md.tmpl")"
  old_line='Stop the session as `blocked` with a question in `PROGRESS.md` — never act — before:'
  if grep -qF 'Needs a human: <question>' AGENTS.md; then
    echo "OK: AGENTS.md Needs-a-human line is current"
  elif grep -qxF "$old_line" AGENTS.md; then
    tmp="$(mktemp)"
    awk -v old="$old_line" -v new="$new_line" '$0 == old { print new; next } { print }' AGENTS.md > "$tmp" && cat "$tmp" > AGENTS.md
    rm -f "$tmp"
    echo "CHANGED: AGENTS.md (Needs a human: a blocked session now defers its feature with a Needs a human: note)"
  elif grep -q '^## Needs a human' AGENTS.md; then
    echo "TODO: AGENTS.md \"Needs a human\" section was edited — make its first line say: $new_line"
  fi
fi

# feature-work scope in AGENTS.md (M40-001): the session loop is for feature
# work only; small tasks (move a file, edit a doc) do the task, check it, stop.
# The paragraph goes right under the "## Session loop" heading; the template's
# two "every session" lines are reworded only when still unedited.
if [ -f AGENTS.md ]; then
  para="$(awk '/^Feature work only:/{p=1} p{print} p&&/always apply\.$/{exit}' "$TEMPLATES/AGENTS.md.tmpl")"
  [ -n "$para" ] || { echo "upgrade: feature-work paragraph not found in AGENTS.md.tmpl" >&2; exit 2; }
  if grep -q '^Feature work only:' AGENTS.md; then
    echo "OK: AGENTS.md scopes the session loop to feature work"
  elif grep -q '^## Session loop' AGENTS.md; then
    tmp="$(mktemp)"
    # ENVIRON, not -v: the paragraph spans lines (BSD awk rejects that in -v)
    PARA="$para" awk '/^## Session loop/ { p = ENVIRON["PARA"]; print; if ((getline l) > 0) { if (l == "") print l; print p; if (l != "") print l } else print p; next } { print }' AGENTS.md > "$tmp"
    cat "$tmp" > AGENTS.md; rm -f "$tmp"
    echo "CHANGED: AGENTS.md (session loop scoped to feature work; small tasks skip it)"
    lines="$(wc -l < AGENTS.md | tr -d ' ')"
    [ "$lines" -le 100 ] || echo "TODO: AGENTS.md is now $lines lines (limit 100) — trim it"
  else
    echo "TODO: AGENTS.md has no \"## Session loop\" section — add this above your session steps: $para"
  fi
  # shellcheck disable=SC2016 # the backticks are literal markdown
  for pair in 'first session. This file is only the map.|first feature session. This file is only the map.' \
              '- Every session starts and ends green (`scripts/e2e.sh`).|- Every feature session starts and ends green (`scripts/e2e.sh`).'; do
    old="${pair%%|*}"; new="${pair#*|}"
    if grep -qxF -- "$old" AGENTS.md; then
      tmp="$(mktemp)"
      awk -v old="$old" -v new="$new" '$0 == old { print new; next } { print }' AGENTS.md > "$tmp" && cat "$tmp" > AGENTS.md
      rm -f "$tmp"
      echo "CHANGED: AGENTS.md (\"$old\" now says feature session)"
    fi
  done
fi

# plugin-less agents (M41-001): the repo declares the harness on its own, so an
# agent with no kit plugin (an ADE built on Claude Code, Gemini CLI) still sees it.
# CLAUDE.md/GEMINI.md import AGENTS.md with @AGENTS.md: a link in words is not
# loaded, and a CLAUDE.md stops Claude Code reading AGENTS.md by itself.
# AGENTS.md says the harness applies plugin or not, and how to skip it.
# blk_replace FILE: replace the first exact $OLD block with $NEW (multi-line)
blk_replace() {
  local tmp; tmp="$(mktemp)"
  awk '{ s = s $0 "\n" } END { o = ENVIRON["OLD"]; i = index(s, o); if (i) s = substr(s, 1, i - 1) ENVIRON["NEW"] substr(s, i + length(o)); printf "%s", s }' "$1" > "$tmp"
  cat "$tmp" > "$1"; rm -f "$tmp"
}
old_pointer='See [AGENTS.md](AGENTS.md) — the single agent entry point for this repository.'
for f in CLAUDE.md GEMINI.md; do
  if [ ! -e "$f" ]; then
    if [ "$f" = CLAUDE.md ]; then cp "$TEMPLATES/pointer.md.tmpl" "$f"; echo "CHANGED: $f (was missing; imports AGENTS.md)"; fi
  elif [ -L "$f" ] || grep -qE '^@(\./)?AGENTS\.md[[:space:]]*$' "$f"; then
    echo "OK: $f imports AGENTS.md"
  elif [ "$(cat "$f")" = "$old_pointer" ]; then
    cp "$TEMPLATES/pointer.md.tmpl" "$f"
    echo "CHANGED: $f (imports AGENTS.md with @AGENTS.md instead of linking it)"
  else
    tmp="$(mktemp)"; { printf '@AGENTS.md\n\n'; cat "$f"; } > "$tmp"; cat "$tmp" > "$f"; rm -f "$tmp"
    echo "CHANGED: $f (added @AGENTS.md at the top; your text is kept below it)"
  fi
done
if [ -f AGENTS.md ]; then
  decl="$(awk '/^This repository is operated with the long-running-agent harness, plugin or$/{p=1} p{print} p&&/only the map\.$/{exit}' "$TEMPLATES/AGENTS.md.tmpl")"
  skip="$(awk '/^If the human says to skip the harness/{p=1} p{print} p&&/commit\.$/{exit}' "$TEMPLATES/AGENTS.md.tmpl")"
  steps="$(awk '/^These steps are the protocol, plugin or not\./{p=1} p{print} p&&/another workflow\.$/{exit}' "$TEMPLATES/AGENTS.md.tmpl")"
  { [ -n "$decl" ] && [ -n "$skip" ] && [ -n "$steps" ]; } || { echo "upgrade: plugin-less lines not found in AGENTS.md.tmpl" >&2; exit 2; }
  # shellcheck disable=SC2016 # the backticks are literal markdown
  old_decl='This repository is operated with the long-running-agent harness. The full
operating manual is `docs/agents/harness-protocol.md` — read it before your
first feature session. This file is only the map.'
  if grep -qF 'long-running-agent harness, plugin or' AGENTS.md; then
    echo "OK: AGENTS.md declares the harness, plugin or not"
  elif grep -qF "$(printf '%s' "$old_decl" | head -1)" AGENTS.md && OLD="$old_decl" NEW="$decl" blk_replace AGENTS.md && grep -qF 'long-running-agent harness, plugin or' AGENTS.md; then
    echo "CHANGED: AGENTS.md (the harness applies with or without the kit plugin)"
  else
    tmp="$(mktemp)"
    # after the H1 title (or at the top), without the "only the map" sentence
    DECL="${decl% This file is only the map.}" awk 'BEGIN { d = ENVIRON["DECL"] } !done && /^# / { print; print ""; print d; done = 1; next } { print } END { if (!done) print d }' AGENTS.md > "$tmp"
    if ! grep -q '^# ' AGENTS.md; then { printf '%s\n\n' "${decl% This file is only the map.}"; cat AGENTS.md; } > "$tmp"; fi
    cat "$tmp" > AGENTS.md; rm -f "$tmp"
    echo "CHANGED: AGENTS.md (added the harness declaration under the title: the harness applies with or without the kit plugin)"
  fi
  if grep -qF 'just build it' AGENTS.md; then
    echo "OK: AGENTS.md says how to skip the harness"
  elif grep -q 'always apply\.$' AGENTS.md; then
    tmp="$(mktemp)"
    SKIP="$skip" awk '{ print } !done && /always apply\.$/ { print ENVIRON["SKIP"]; done = 1 }' AGENTS.md > "$tmp"
    cat "$tmp" > AGENTS.md; rm -f "$tmp"
    echo "CHANGED: AGENTS.md (skipping the harness: no brief or plan, FEATURES.json still updated)"
  else
    echo "TODO: AGENTS.md has no feature-work paragraph — add this under it: $skip"
  fi
  # shellcheck disable=SC2016 # the backticks are literal markdown
  old_steps='If the harness-session plugin skill is installed, **use it** — it is the
session entry point: it bundles steps 1 and 3 into one non-mutating call
and compresses the gate output while retaining the full log. The six
manual steps above are the fallback when it is not installed. Executing
a plan means running its tasks as one harness coding session each; a
plan is never a reason to load a different workflow.'
  if grep -qF 'These steps are the protocol, plugin or not.' AGENTS.md; then
    echo "OK: AGENTS.md treats the plugin as an accelerator"
  elif grep -qxF 'If the harness-session plugin skill is installed, **use it** — it is the' AGENTS.md; then
    OLD="$old_steps" NEW="$steps" blk_replace AGENTS.md
    if grep -qF 'These steps are the protocol, plugin or not.' AGENTS.md; then
      echo "CHANGED: AGENTS.md (the manual steps are the protocol; the plugin only speeds them up)"
    else
      echo "TODO: AGENTS.md plugin paragraph was edited — replace it with: $steps"
    fi
  fi
  lines="$(wc -l < AGENTS.md | tr -d ' ')"
  [ "$lines" -le 100 ] || echo "TODO: AGENTS.md is now $lines lines (limit 100) — trim it"
fi

# approved outline (M43-001): a task that points to a plan or outline approved
# in another workflow skips harness-brief and goes to FEATURES.json + a plan
# section, then harness-run. The line goes under the "just build it" line (or
# the feature-work paragraph). Two unedited template lines are shortened to
# keep AGENTS.md.tmpl within its 70-line limit.
if [ -f AGENTS.md ]; then
  outline="$(awk '/^An approved plan or outline/{p=1} p{print} p&&/harness-run\.$/{exit}' "$TEMPLATES/AGENTS.md.tmpl")"
  [ -n "$outline" ] || { echo "upgrade: approved-outline line not found in AGENTS.md.tmpl" >&2; exit 2; }
  if grep -qF 'approved plan or outline' AGENTS.md; then
    echo "OK: AGENTS.md says an approved outline skips the brief"
  else
    after=''
    # shellcheck disable=SC2016 # the backticks are literal markdown
    if grep -q 'flip it to `passing`, commit\.$' AGENTS.md; then after='flip it to `passing`, commit\.$'
    elif grep -q 'always apply\.$' AGENTS.md; then after='always apply\.$'; fi
    if [ -n "$after" ]; then
      tmp="$(mktemp)"
      OUT="$outline" awk -v re="$after" '{ print } !done && $0 ~ re { print ENVIRON["OUT"]; done = 1 }' AGENTS.md > "$tmp"
      cat "$tmp" > AGENTS.md; rm -f "$tmp"
      echo "CHANGED: AGENTS.md (an approved plan or outline skips harness-brief)"
    else
      echo "TODO: AGENTS.md has no session-loop paragraph to extend — add this to it: $outline"
    fi
  fi
  # shellcheck disable=SC2016 # the backticks are literal markdown
  OLD='4. Implement that ONE feature, test-first — inline, or delegated to your
   own built-in subagents when it has independent parts (protocol §2.4).
   Own tools only; never load an external workflow plugin.' \
  NEW="$(grep -A1 '^4\. Implement that ONE feature' "$TEMPLATES/AGENTS.md.tmpl")" blk_replace AGENTS.md
  OLD="- The repo is the only interface: if it's not committed here, it doesn't
  exist for the next session." \
  NEW="$(grep '^- The repo is the only interface' "$TEMPLATES/AGENTS.md.tmpl")" blk_replace AGENTS.md
  # M57-002: rewrapped to free the line the optional DDD pointer takes
  # shellcheck disable=SC2016 # the backticks are literal markdown
  OLD='- Add a rule here only for a failure seen more than once. End it with
  `(added <YYYY-MM-DD>)`, plus `; model: <name>` when it fixes one model'"'"'s
  failure; maintenance re-tests old ones and deletes what is no longer needed.' \
  NEW="$(grep -A1 '^- Add a rule here only' "$TEMPLATES/AGENTS.md.tmpl")" blk_replace AGENTS.md
fi

# generated agent files (M27-001): a repo that has any harness agent file
# gets every role regenerated for each CLI folder it already uses, so new
# instructions (Decisions:, untrusted text, effort) reach builder, evaluator
# and brief reviewer alike. A repo with none gets every role for every CLI:
# harness-run dispatches the builder by name (M39-001; was evaluation only).
gen="$(mktemp -d)"
bash "$GEN_AGENTS" "$gen" >/dev/null
agents_changed=0; copilot_changed=0
for pair in ".claude/agents:.md" ".github/agents:.agent.md" ".codex/agents:.toml"; do
  dir="${pair%%:*}"; ext="${pair#*:}"
  ls "$dir"/harness-*"$ext" >/dev/null 2>&1 || continue
  for src in "$gen/$dir"/harness-*"$ext"; do
    dst="$dir/$(basename "$src")"
    if ! cmp -s "$src" "$dst"; then
      cp "$src" "$dst"
      echo "CHANGED: $dst (regenerated from the plugin's agent roles)"
      agents_changed=1
      [ "$dir" = .github/agents ] && copilot_changed=1
    fi
  done
done
have=0
for f in .claude/agents/harness-*.md .github/agents/harness-*.agent.md .codex/agents/harness-*.toml; do
  if [ -f "$f" ]; then have=1; fi
done
if [ "$have" -eq 0 ]; then
  bash "$GEN_AGENTS" "$PWD" >/dev/null
  echo "CHANGED: .claude/agents/ .github/agents/ .codex/agents/ (builder and evaluator agent files generated; restart Copilot CLI to see them)"
elif [ "$agents_changed" -eq 0 ]; then
  echo "OK: generated agent files are current (or not needed)"
fi
if [ "$copilot_changed" -eq 1 ]; then
  echo "TODO: restart Copilot CLI if it is running, so it reads the regenerated agents"
fi

# kit version stamp + release notes (M27-004): print the Upgrade: block of
# every CHANGELOG release newer than the version this repo was last upgraded
# to (all of them when none is recorded), then record the current version.
KIT="$SKILLS/.."
kit_v="$(jq -r '.version // empty' "$KIT/.claude-plugin/plugin.json" 2>/dev/null || true)"
stamp=docs/agents/harness-kit-version
have_v="$( { tr -d '[:space:]' < "$stamp"; } 2>/dev/null || true)"  # braces: a missing stamp is silent
if [ -n "$kit_v" ] && [ -f "$KIT/CHANGELOG.md" ]; then
  # one line per note, its wrapped continuation lines joined (M63-001)
  awk '
    function flush() { if (n != "") print v "\t" n; n = "" }
    /^## [0-9]+\.[0-9]+\.[0-9]+ / { flush(); v = $2; up = 0; next }
    /^Upgrade:/ { up = 1; next }
    up && /^- / { flush(); sub(/^- /, ""); n = $0; next }
    up && /^ +[^ ]/ && n != "" { sub(/^ +/, ""); n = n " " $0; next }
    up && /^[^ ]/ { flush(); up = 0 }
    END { flush() }
  ' "$KIT/CHANGELOG.md" > "$gen.notes" 2>/dev/null || true
  # vlt A B: version A < B, numerically per field (portable: no sort -V)
  vlt() {
    local a1 a2 a3 b1 b2 b3
    IFS=. read -r a1 a2 a3 <<< "$1"; IFS=. read -r b1 b2 b3 <<< "$2"
    [ "${a1:-0}" -lt "${b1:-0}" ] && return 0; [ "${a1:-0}" -gt "${b1:-0}" ] && return 1
    [ "${a2:-0}" -lt "${b2:-0}" ] && return 0; [ "${a2:-0}" -gt "${b2:-0}" ] && return 1
    [ "${a3:-0}" -lt "${b3:-0}" ]
  }
  # releases after the recorded one, up to the installed kit, oldest first
  awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }' "$gen.notes" | while IFS=$'\t' read -r v note; do
    vlt "$kit_v" "$v" && continue
    if [ -z "$have_v" ] || vlt "$have_v" "$v"; then echo "UPGRADE-NOTE: $v: $note"; fi
  done
  rm -f "$gen.notes"
  if [ "$have_v" = "$kit_v" ]; then
    echo "OK: $stamp is $kit_v"
  else
    mkdir -p docs/agents
    printf '%s\n' "$kit_v" > "$stamp"
    echo "CHANGED: $stamp (${have_v:-none} -> $kit_v)"
  fi
fi

# run state and quiet.sh logs are never committed (protocol 2.7, M52-001)
if git check-ignore -q .harness-run/x 2>/dev/null; then
  echo "OK: .harness-run/ is git-ignored"
else
  [ ! -s .gitignore ] || [ -z "$(tail -c1 .gitignore)" ] || echo >> .gitignore
  echo ".harness-run/" >> .gitignore
  echo "CHANGED: .gitignore (ignores .harness-run/: run state and quiet.sh logs)"
fi

# things only a human or an agent can do
if [ ! -f scripts/e2e.sh ]; then
  echo "TODO: scripts/e2e.sh is missing — adapt $TEMPLATES/e2e.sh.tmpl"
elif grep -q 'FULL_LOG' scripts/e2e.sh; then
  echo "OK: scripts/e2e.sh output is bounded"
else
  echo "TODO: scripts/e2e.sh output is unbounded — wrap each command with the step function from $TEMPLATES/e2e.sh.tmpl and add echo \"FULL_LOG: \$LOG\" after GATE GREEN"
fi
# acceptance checks (M63-001): the coverage scripts live in the repo (CI runs
# them on a clean clone); the evaluator's verdict script stays in the kit, so a
# kit copy 3.23.0 told people to add is removed (a repo's own file is kept).
KS="$SKILLS/harness-session/scripts"
ck_new=0
for f in check-coverage.sh read-checks.sh; do
  if ! cmp -s "$KS/$f" "scripts/$f"; then
    mkdir -p scripts; [ -e "scripts/$f" ] && w=refreshed || w="was missing"
    cp "$KS/$f" "scripts/$f"; chmod +x "scripts/$f"
    echo "CHANGED: scripts/$f ($w; copied from the plugin)"; ck_new=1
  fi
done
[ "$ck_new" -eq 1 ] || echo "OK: scripts/check-coverage.sh and scripts/read-checks.sh are current"
if grep -qF 'acceptance-verdict.sh — the script, not the model, decides' scripts/acceptance-verdict.sh 2>/dev/null; then
  rm scripts/acceptance-verdict.sh
  echo "CHANGED: scripts/acceptance-verdict.sh (removed: the evaluator runs the kit's own copy, so a PR cannot rewrite its verdict)"
fi
# The gate step needs the repo's test folders: conventional test folders and
# folders holding *.test.* / *.spec.* / *_test.* files, outside dependencies
# and build output, at most 4 levels deep, nested ones folded into their parent.
# ponytail: name heuristics; a repo with tests elsewhere gets the TODO instead.
if [ -f scripts/e2e.sh ] && ! grep -q 'check-coverage' scripts/e2e.sh; then
  dirs="$(find . -maxdepth 4 \( -name node_modules -o -name .git -o -name build -o -name dist -o -name Pods \
      -o -name .dart_tool -o -name vendor -o -name .venv -o -name venv -o -name target -o -name bin -o -name obj \
      -o -name .harness-run -o -name coverage -o -name .next -o -name '* *' \) -prune \
    -o -type d \( -name test -o -name tests -o -name __tests__ -o -name spec -o -name e2e -o -name integration_test \) -print \
    -o -type f \( -name '*.test.*' -o -name '*.spec.*' -o -name '*_test.*' \) -print \
    | while IFS= read -r p; do if [ -f "$p" ]; then dirname "$p"; else echo "$p"; fi; done \
    | sed 's|^\./||' | { grep -v '^\.$' || true; } | sort -u \
    | awk '{ for (i = 1; i <= n; i++) if (index($0, k[i] "/") == 1) next; k[++n] = $0; print }' | tr '\n' ' ' | sed 's/ $//')"
  # the step runs from the gate's own folder: the repo root after a top-level
  # cd, else the gate's ROOT variable; any other gate shape gets the TODO
  pre=""; form=1
  if grep -qE '^cd .*dirname' scripts/e2e.sh; then :
  elif grep -q '^ROOT=' scripts/e2e.sh; then pre="cd '\$ROOT' && "
  else form=0; fi
  grep -q '^step()' scripts/e2e.sh && grep -q '^echo "GATE GREEN"' scripts/e2e.sh || form=0
  # shellcheck disable=SC2086 # dirs is a space-separated folder list
  if [ -z "$dirs" ]; then
    echo "TODO: add the acceptance-check step to scripts/e2e.sh before GATE GREEN, naming your test folders: step check-coverage \"bash scripts/check-coverage.sh <your test folders>\""
  else
    line="step check-coverage \"${pre}bash scripts/check-coverage.sh $dirs\""
    if [ "$form" -eq 0 ]; then
      echo "TODO: add this line to scripts/e2e.sh before GATE GREEN (acceptance checks; the gate is not in the kit's step form): $line"
    elif ! cov="$(bash scripts/check-coverage.sh $dirs 2>&1)"; then
      echo "TODO: add this line to scripts/e2e.sh before GATE GREEN once these checks have tests (it would turn the gate red now: $(tr '\n' ';' <<< "$cov" | sed 's/;$//')): $line"
    else
      awk -v l="$line" '!d && /^echo "GATE GREEN"/ { print "# Acceptance checks: one test per check in FEATURES.json, titled with its id"; print l; d = 1 } { print }' scripts/e2e.sh > "$gen.e2e"
      cat "$gen.e2e" > scripts/e2e.sh; rm -f "$gen.e2e"
      echo "CHANGED: scripts/e2e.sh (added the acceptance-check step: $line)"
    fi
  fi
elif [ -f scripts/e2e.sh ]; then
  echo "OK: scripts/e2e.sh runs the acceptance-check step"
fi
# Open plans are re-checked against the current protocol 1.4 (M51-001): a
# plan written under an older copy may lack lane fields or chain by order.
nolane="$(jq -r '[.features[] | select(.status == "failing" and (((.depends_on | type) == "array" and (.paths | type) == "array" and (.paths | length) > 0) | not)) | .id] | join(" ")' FEATURES.json)"
if [ -n "$nolane" ]; then
  echo "TODO: run harness-audit and approve its depends_on/paths proposals (protocol 1.4; without them a feature never runs as a parallel lane, and a skipped one stops a continuous run) on: $nolane"
else
  echo "OK: failing features declare depends_on and paths"
fi
# a chain: each open feature depends only on the open feature just before it
chain="$(jq -r '[.features[] | select(.status == "failing")] | sort_by(.milestone, .id) as $f
  | [range(1; $f | length) | select($f[.].depends_on == [$f[. - 1].id]) | $f[.].id]
  | if length >= 2 then join(" ") else "" end' FEATURES.json)"
[ -z "$chain" ] || echo "TODO: depends_on may be order only (each needs just the previous feature; protocol 1.4 says order is not a dependency) — confirm or relax: $chain"
# model is required too (M36-002), proposed from the protocol 1.4 size table
no_model="$(jq -r '[.features[] | select((.status // "") | IN("failing","review","deferred")) | select(has("model") | not) | .id] | join(" ")' FEATURES.json)"
if [ -n "$no_model" ]; then
  echo "TODO: model is now required — set model (small|medium|large, protocol 1.4) on: $no_model"
else
  echo "OK: open features declare model"
fi
[ "$ddd" -eq 0 ] || bash "$SKILLS/harness-initial-setup/scripts/add-ddd.sh" .
rm -rf "$gen"
echo "NEXT: review git diff and every UPGRADE-NOTE line above, then commit the upgrade as its own commit."
