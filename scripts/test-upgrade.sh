#!/usr/bin/env bash
# Fixture tests for skills/harness-upgrade-structure/scripts/upgrade.sh. Exit 0 = green.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "UPGRADE TEST FAIL: $*" >&2; exit 1; }

UPGRADE="$PWD/skills/harness-upgrade-structure/scripts/upgrade.sh"
SHIPPED="$PWD/skills/harness-initial-setup/templates/harness-protocol.md"
[ -f "$UPGRADE" ] || fail "upgrade.sh missing"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
g() { git -C "$R" -c user.email=t@t -c user.name=t "$@"; }

# 1. not a harnessed repo: points at harness-initial-setup, exit 3
mkdir "$WORK/bare"
rc=0; out="$(bash "$UPGRADE" "$WORK/bare" 2>&1)" || rc=$?
[ "$rc" -eq 3 ] || fail "bare dir: expected exit 3, got $rc"
echo "$out" | grep -q 'harness-initial-setup' || fail "bare dir: must point at harness-initial-setup"

# an old harnessed repo on its default branch: outdated protocol, no harness-run
# line, an evaluator opt-in without agent files, an unbounded gate
R="$WORK/repo"
mkdir -p "$R/docs/agents" "$R/scripts"
git -C "$R" init -q -b main
cat > "$R/FEATURES.json" <<'JSON'
{
  "milestones": { "1": "Core" },
  "features": [
    { "id": "M1-001", "milestone": 1, "title": "ui", "status": "failing", "verify": "x", "evaluate": "ui", "bar": "looks right" }
  ]
}
JSON
printf '# PROGRESS\n\n## 2026-01-01 -- session 1\n- Setup.\n' > "$R/PROGRESS.md"
printf '# AGENTS.md\n\nSee docs/agents/harness-protocol.md.\n' > "$R/AGENTS.md"
printf 'old protocol\n' > "$R/docs/agents/harness-protocol.md"
printf '#!/usr/bin/env bash\nset -e\ntrue\necho "GATE GREEN"\n' > "$R/scripts/e2e.sh"
g add -A; g commit -qm seed
before="$(g rev-parse HEAD)"

# 2. dirty tree: refuses, changes nothing
echo x > "$R/dirty.txt"
rc=0; out="$(bash "$UPGRADE" "$R" 2>&1)" || rc=$?
[ "$rc" -eq 2 ] || fail "dirty tree: expected exit 2, got $rc"
echo "$out" | grep -qi 'dirty' || fail "dirty tree: must say why"
[ "$(git -C "$R" branch --show-current)" = main ] || fail "dirty tree: branch changed"
rm "$R/dirty.txt"

# 3. upgrade from the default branch: new branch, protocol recopied, AGENTS.md
#    gets the harness-run line, evaluator files generated, gate TODO printed,
#    nothing staged or committed
out="$(bash "$UPGRADE" "$R" 2>&1)" || fail "upgrade: expected exit 0 (got: $out)"
[ "$(git -C "$R" branch --show-current)" = harness-upgrade ] || fail "upgrade: must branch to harness-upgrade off the default branch"
cmp -s "$SHIPPED" "$R/docs/agents/harness-protocol.md" || fail "upgrade: protocol not recopied"
grep -q 'harness-run' "$R/AGENTS.md" || fail "upgrade: AGENTS.md missing the harness-run line"
[ -f "$R/.claude/agents/harness-evaluator.md" ] || fail "upgrade: evaluator agent files not generated"
echo "$out" | grep -q '^CHANGED: docs/agents/harness-protocol.md' || fail "upgrade: protocol change not reported"
for p in planning runs maintenance; do
  cmp -s "$(dirname "$SHIPPED")/harness-protocol-$p.md" "$R/docs/agents/harness-protocol-$p.md" || fail "upgrade: harness-protocol-$p.md not copied (M28-002)"
  echo "$out" | grep -q "^CHANGED: docs/agents/harness-protocol-$p.md (was missing" || fail "upgrade: new protocol part $p not reported"
done
echo "$out" | grep -q '^TODO: .*scripts/e2e.sh' || fail "upgrade: unbounded gate must be a TODO"
echo "$out" | grep -q "^UPGRADE-NOTE: $(jq -r .version .claude-plugin/plugin.json): " || fail "upgrade: no stamp yet, so every release's notes must print"
echo "$out" | grep -q '^TODO: .*harness-audit' || fail "upgrade: depends_on/paths via harness-audit must be a TODO"
grep -qxF -- '- Read rule: Reads use the most tokens in a session. Search first, read only the part you need, and never dump a whole large file or log in one read.' "$R/AGENTS.md" || fail "upgrade: AGENTS.md without Rules must get the read rule appended (M38-003)"
echo "$out" | grep -q '^CHANGED: AGENTS.md (added the read rule' || fail "upgrade: read rule change not reported"
echo "$out" | grep -Eq '^(TODO|OK):.*effort' && fail "upgrade: effort is optional, no TODO or OK line for it (M45-001)"
echo "$out" | grep -q '^TODO: model is now required.*on: M1-001$' || fail "upgrade: an open feature without model must be a TODO naming it (M36-002)"
[ "$(g rev-parse HEAD)" = "$before" ] || fail "upgrade: must not commit"
[ -z "$(g diff --cached --name-only)" ] || fail "upgrade: must not stage anything"

# 3b. Needs-a-human line (M29-002): the template's old wording is replaced
#     in place; an edited section gets a TODO; the current one is OK
N="$WORK/needs"; mkdir -p "$N"
# shellcheck disable=SC2016 # the backticks are literal markdown
printf '# A\n\n## Needs a human\n\nStop the session as `blocked` with a question in `PROGRESS.md` — never act — before:\ndeploy.\n' > "$N/AGENTS.md"
printf '# B\n\n## Needs a human\n\nAsk Bob before: deploy.\n' > "$N/edited.md"
for c in AGENTS.md edited.md; do
  M="$WORK/needs-$c"; mkdir -p "$M/docs/agents"; git -C "$M" init -q -b main
  printf '{ "milestones": {"1":"C"}, "features": [] }\n' > "$M/FEATURES.json"; printf '# P\n' > "$M/PROGRESS.md"
  cp "$N/$c" "$M/AGENTS.md"; printf 'harness-run\n' >> "$M/AGENTS.md"
  git -C "$M" -c user.email=t@t -c user.name=t add -A; git -C "$M" -c user.email=t@t -c user.name=t commit -qm seed
  out="$(bash "$UPGRADE" "$M" 2>&1)" || fail "needs-a-human $c: expected exit 0"
  # M39-001: no agent files and no evaluation opt-in still gets the builder for every CLI
  for f in .claude/agents/harness-builder.md .github/agents/harness-builder.agent.md .codex/agents/harness-builder.toml; do
    [ -f "$M/$f" ] || fail "upgrade: a repo without agent files must get $f"
  done
  if [ "$c" = AGENTS.md ]; then
    grep -q '^CHANGED: AGENTS.md (Needs a human' <<< "$out" || fail "needs-a-human: old line not replaced"
    # shellcheck disable=SC2016 # literal markdown
    grep -qF 'set your feature to `deferred` with notes `Needs a human: <question>`, before:' "$M/AGENTS.md" || fail "needs-a-human: new line missing"
    grep -qF 'Stop the session as' "$M/AGENTS.md" && fail "needs-a-human: old line still there"
    grep -qx 'deploy.' "$M/AGENTS.md" || fail "needs-a-human: the rest of the section must stay"
    git -C "$M" -c user.email=t@t -c user.name=t add -A; git -C "$M" -c user.email=t@t -c user.name=t commit -qm up
    out="$(bash "$UPGRADE" "$M" 2>&1)"
    grep -q '^OK: AGENTS.md Needs-a-human line is current' <<< "$out" || fail "needs-a-human: second run should be OK"
  else
    grep -q '^TODO: AGENTS.md "Needs a human" section was edited' <<< "$out" || fail "needs-a-human: edited section needs a TODO"
    grep -qx 'Ask Bob before: deploy.' "$M/AGENTS.md" || fail "needs-a-human: an edited section must not be touched"
  fi
done

# 4. idempotent: commit the result, run again on the (non-default) branch
g add -A; g commit -qm "chore: upgrade"
out="$(bash "$UPGRADE" "$R" 2>&1)" || fail "second run: expected exit 0"
if echo "$out" | grep -q '^CHANGED:'; then fail "second run: nothing should change"; fi
echo "$out" | grep -q '^OK: docs/agents/harness-protocol.md' || fail "second run: protocol should be reported current"
echo "$out" | grep -q '^OK: docs/agents/harness-protocol-runs.md' || fail "second run: protocol parts should be reported current"
[ "$(git -C "$R" branch --show-current)" = harness-upgrade ] || fail "second run: must stay on the current branch"
[ -z "$(git -C "$R" status --short)" ] || fail "second run: must leave the tree clean"

# 4a. domain-driven design opt-in (M57-002): off by default, add-ddd.sh adds
#     GLOSSARY.md, docs/adr/0000-template.md and one AGENTS.md pointer line
ADD_DDD="$PWD/skills/harness-initial-setup/scripts/add-ddd.sh"
AGENTS_TMPL="$PWD/skills/harness-initial-setup/templates/AGENTS.md.tmpl"
SETUP="$PWD/skills/harness-initial-setup/SKILL.md"
t() { echo "-- $1"; }
t "M57-002.1 off by default changes nothing @critical"
grep -qF 'Use domain-driven design (glossary + ADRs)?' "$SETUP" || fail "M57-002.1: setup must ask the DDD question"
grep -qiF 'default no' "$SETUP" || fail "M57-002.1: setup must default the DDD question to no"
D0="$WORK/ddd-off"; mkdir -p "$D0"; cp "$AGENTS_TMPL" "$D0/AGENTS.md"
[ ! -e "$D0/GLOSSARY.md" ] && [ ! -e "$D0/docs/adr" ] || fail "M57-002.1: DDD off must add no glossary or ADR folder"
cmp -s "$AGENTS_TMPL" "$D0/AGENTS.md" || fail "M57-002.1: DDD off must leave AGENTS.md as the template"
grep -qiE 'GLOSSARY|docs/adr' "$AGENTS_TMPL" && fail "M57-002.1: the template itself must not mention the glossary or ADRs"

t "M57-002.2 on adds glossary, ADR folder and one pointer @critical"
D1="$WORK/ddd-on"; mkdir -p "$D1"; cp "$AGENTS_TMPL" "$D1/AGENTS.md"
out="$(bash "$ADD_DDD" "$D1")" || fail "M57-002.2: add-ddd.sh failed: $out"
[ -s "$D1/GLOSSARY.md" ] && [ -s "$D1/docs/adr/0000-template.md" ] || fail "M57-002.2: GLOSSARY.md or docs/adr/0000-template.md missing"
grep -qE '^\| *Term *\| *Definition *\| *Avoid *\|' "$D1/GLOSSARY.md" || fail "M57-002.2: GLOSSARY.md needs a term | definition | avoid table"
added="$(diff "$AGENTS_TMPL" "$D1/AGENTS.md" | grep -c '^>' || true)"
removed="$(diff "$AGENTS_TMPL" "$D1/AGENTS.md" | grep -c '^<' || true)"
[ "$added" -eq 1 ] && [ "$removed" -eq 0 ] || fail "M57-002.2: AGENTS.md must gain exactly one line (added $added, removed $removed)"
{ grep -q 'GLOSSARY.md' "$D1/AGENTS.md" && grep -q 'docs/adr/' "$D1/AGENTS.md"; } || fail "M57-002.2: the pointer must name GLOSSARY.md and docs/adr/"
[ "$(wc -l < "$D1/AGENTS.md")" -le 70 ] || fail "M57-002.2: AGENTS.md with the pointer exceeds 70 lines"
out="$(bash "$ADD_DDD" "$D1")"
echo "$out" | grep -q '^CHANGED:' && fail "M57-002.2: a second add-ddd.sh run must change nothing"
[ "$(grep -c 'GLOSSARY.md' "$D1/AGENTS.md")" -eq 1 ] || fail "M57-002.2: second run duplicated the pointer"

t "M57-002.3 existing repos opt in explicitly"
[ ! -e "$R/GLOSSARY.md" ] && [ ! -e "$R/docs/adr" ] || fail "M57-002.3: upgrade without --ddd must add no DDD files"
grep -q 'GLOSSARY.md' "$R/AGENTS.md" && fail "M57-002.3: upgrade without --ddd must not add the pointer"
out="$(bash "$UPGRADE" --ddd "$R" 2>&1)" || fail "M57-002.3: upgrade --ddd failed: $out"
[ -s "$R/GLOSSARY.md" ] && [ -s "$R/docs/adr/0000-template.md" ] || fail "M57-002.3: upgrade --ddd must add the same files as setup"
{ cmp -s "$D1/GLOSSARY.md" "$R/GLOSSARY.md" && cmp -s "$D1/docs/adr/0000-template.md" "$R/docs/adr/0000-template.md"; } || fail "M57-002.3: upgrade --ddd files differ from setup's"
[ "$(grep -c 'GLOSSARY.md' "$R/AGENTS.md")" -eq 1 ] || fail "M57-002.3: upgrade --ddd must add the pointer once"
g checkout -q -- . && g clean -qfd

# 4b. stale generated agents (M27-001): any harness agent file present →
#     every role is regenerated for each CLI the repo already has, nothing
#     for the others; a second run changes no agent file
S="$WORK/stale"
mkdir -p "$S/docs/agents" "$S/.claude/agents"
git -C "$S" init -q -b main
printf '{ "milestones": {"1":"C"}, "features": [ { "id": "M1-001", "milestone": 1, "title": "t", "status": "passing", "verify": "x", "depends_on": [] } ] }\n' > "$S/FEATURES.json"
printf '# PROGRESS\n' > "$S/PROGRESS.md"
printf '# AGENTS.md\nharness-run\n' > "$S/AGENTS.md"
cp "$SHIPPED" "$S/docs/agents/harness-protocol.md"
printf -- '---\nname: harness-builder\n---\nold builder\n' > "$S/.claude/agents/harness-builder.md"
git -C "$S" -c user.email=t@t -c user.name=t add -A; git -C "$S" -c user.email=t@t -c user.name=t commit -qm seed
out="$(bash "$UPGRADE" "$S" 2>&1)" || fail "stale agents: expected exit 0"
for r in harness-builder harness-evaluator harness-brief-reviewer; do
  grep -q 'Decisions:\|READY\|PASS' "$S/.claude/agents/$r.md" || fail "stale agents: $r not regenerated"
done
echo "$out" | grep -q '^CHANGED: .claude/agents/harness-builder.md' || fail "stale agents: builder change not reported"
if [ -d "$S/.codex" ] || [ -d "$S/.github" ]; then fail "stale agents: must not add CLIs the repo does not use"; fi
echo "$out" | grep -q '^OK: open features declare model' || fail "upgrade: a passing feature without model needs no TODO (M36-002)"
git -C "$S" -c user.email=t@t -c user.name=t add -A; git -C "$S" -c user.email=t@t -c user.name=t commit -qm up
out="$(bash "$UPGRADE" "$S" 2>&1)" || fail "stale agents second run: expected exit 0"
if echo "$out" | grep -q '^CHANGED: .claude/agents'; then fail "stale agents second run: nothing should change"; fi

# 4b2. open plans re-checked for lanes (M51-001): a failing feature missing
#      depends_on or paths is named; a chain where each open feature depends
#      only on the previous one is named as possibly order-only
L="$WORK/lanes"
mkdir -p "$L/docs/agents"
git -C "$L" init -q -b main
printf '%s\n' '{ "milestones": {"1":"C"}, "features": [' \
  '{ "id": "M1-000", "milestone": 1, "title": "t", "status": "passing", "verify": "x", "model": "small" },' \
  '{ "id": "M1-001", "milestone": 1, "title": "t", "status": "failing", "verify": "x", "model": "small", "depends_on": [], "paths": ["a/"] },' \
  '{ "id": "M1-002", "milestone": 1, "title": "t", "status": "failing", "verify": "x", "model": "small", "depends_on": ["M1-001"] },' \
  '{ "id": "M1-003", "milestone": 1, "title": "t", "status": "failing", "verify": "x", "model": "small", "depends_on": ["M1-002"], "paths": ["c/"] },' \
  '{ "id": "M1-004", "milestone": 1, "title": "t", "status": "failing", "verify": "x", "model": "small", "depends_on": ["M1-003"], "paths": ["d/"] } ] }' > "$L/FEATURES.json"
printf '# PROGRESS\n' > "$L/PROGRESS.md"
printf '# AGENTS.md\nharness-run\n' > "$L/AGENTS.md"
cp "$SHIPPED" "$L/docs/agents/harness-protocol.md"
git -C "$L" -c user.email=t@t -c user.name=t add -A; git -C "$L" -c user.email=t@t -c user.name=t commit -qm seed
out="$(bash "$UPGRADE" "$L" 2>&1)" || fail "lanes: expected exit 0"
echo "$out" | grep -q '^TODO: .*harness-audit.* on: M1-002$' || fail "lanes: open feature without paths must be a TODO naming it (M51-001)"
echo "$out" | grep -q '^TODO: depends_on may be order only .*: M1-002 M1-003 M1-004$' || fail "lanes: a chain of open features must be named (M51-001)"
echo "$out" | grep -q 'M1-000' && fail "lanes: a passing feature must not be named"
echo "$out" | grep -q 'No such file' && fail "lanes: a first upgrade (no version stamp yet) must not print a shell error"

# 4c. version stamp + release notes (M27-004): the first upgrade records the
#     kit version and prints every release's Upgrade notes; a repo stamped
#     with an older version gets only the newer ones; a current one none
KIT_V="$(jq -r .version .claude-plugin/plugin.json)"
[ "$(cat "$S/docs/agents/harness-kit-version")" = "$KIT_V" ] || fail "stamp: harness-kit-version must hold $KIT_V"
oldest="$(sed -n 's/^## \([0-9][0-9.]*\) .*/\1/p' CHANGELOG.md | tail -1)"
second="$(sed -n 's/^## \([0-9][0-9.]*\) .*/\1/p' CHANGELOG.md | grep -A1 -xF "$KIT_V" | sed -n 2p)"
printf '%s\n' "$oldest" > "$S/docs/agents/harness-kit-version"
git -C "$S" -c user.email=t@t -c user.name=t commit -qam "old stamp"
out="$(bash "$UPGRADE" "$S" 2>&1)" || fail "stamp: expected exit 0"
echo "$out" | grep -q "^UPGRADE-NOTE: $KIT_V: " || fail "stamp: notes for $KIT_V missing"
echo "$out" | grep -q "^UPGRADE-NOTE: $second: " || fail "stamp: notes for $second missing"
echo "$out" | grep -q "^UPGRADE-NOTE: $oldest: " && fail "stamp: notes for the recorded $oldest must not print"
echo "$out" | grep -q '^CHANGED: docs/agents/harness-kit-version' || fail "stamp: version change not reported"
git -C "$S" -c user.email=t@t -c user.name=t commit -qam "new stamp"
out="$(bash "$UPGRADE" "$S" 2>&1)" || fail "stamp current: expected exit 0"
echo "$out" | grep -q '^UPGRADE-NOTE:' && fail "stamp current: no notes when current"
echo "$out" | grep -q "^OK: docs/agents/harness-kit-version" || fail "stamp current: OK line missing"
grep -q 'UPGRADE-NOTE' skills/harness-upgrade-structure/SKILL.md || fail "SKILL.md: must relay UPGRADE-NOTE lines"

# 5. SKILL.md contract: for repos that already have a harness, runs upgrade.sh,
#    own commit, offers the audit; harness-session points at it
md="skills/harness-upgrade-structure/SKILL.md"
[ -f "$md" ] || fail "harness-upgrade-structure SKILL.md missing"
[ "$(head -1 "$md")" = "---" ] || fail "SKILL.md: missing frontmatter"
grep -q '^name: harness-upgrade-structure$' "$md" || fail "SKILL.md: frontmatter name wrong"
grep -q '^description: Use when' "$md" || fail "SKILL.md: description must start with 'Use when'"
grep -q '^description: .*already has a harness' "$md" || fail "SKILL.md: description must say it is for repos that already have a harness"
grep -q '^description: .*harness-initial-setup' "$md" || fail "SKILL.md: description must point harness-less repos at harness-initial-setup"
! grep -qi 'claude' "$md" || fail "SKILL.md must be agent-neutral"
grep -q 'scripts/upgrade.sh' "$md" || fail "SKILL.md: does not run upgrade.sh"
grep -q 'harness-audit' "$md" || fail "SKILL.md: must offer harness-audit for depends_on/paths"
grep -qi 'own commit' "$md" || fail "SKILL.md: upgrade must be committed as its own commit"
grep -q 'harness-run line' "$md" || fail "SKILL.md: must mention the harness-run line in AGENTS.md"
grep -qi 'never push' "$md" || fail "SKILL.md: never-push rule missing"
# 4c. read rule (M38-003): inserted right under "## Rules", once
RR="$WORK/readrule"; mkdir -p "$RR"
git -C "$RR" init -q -b main
printf '{ "milestones": {"1":"C"}, "features": [] }\n' > "$RR/FEATURES.json"
printf '# PROGRESS\n' > "$RR/PROGRESS.md"
# shellcheck disable=SC2016 # literal backticks
printf '# A\nharness-run\n\n## Rules\n\n- FIRST rule.\n\n## Needs a human\n\nNever act; stop as `blocked`, set your feature to `deferred` with notes `Needs a human: <question>`, before:\n' > "$RR/AGENTS.md"
git -C "$RR" -c user.email=t@t -c user.name=t add -A; git -C "$RR" -c user.email=t@t -c user.name=t commit -qm seed
bash "$UPGRADE" "$RR" >/dev/null 2>&1 || fail "read rule: expected exit 0"
[ "$(sed -n '/^## Rules$/{n;n;p;}' "$RR/AGENTS.md")" = "$(grep -m1 '^- Read rule:' skills/harness-initial-setup/templates/AGENTS.md.tmpl)" ] \
  || fail "read rule: must be the first bullet under ## Rules"
grep -qx -- '- FIRST rule.' "$RR/AGENTS.md" || fail "read rule: existing rules must stay"
git -C "$RR" -c user.email=t@t -c user.name=t add -A; git -C "$RR" -c user.email=t@t -c user.name=t commit -qm up
out="$(bash "$UPGRADE" "$RR" 2>&1)" || fail "read rule second run: expected exit 0"
echo "$out" | grep -q '^OK: AGENTS.md has the read rule' || fail "read rule: second run should be OK"
[ "$(grep -c 'Read rule:' "$RR/AGENTS.md")" -eq 1 ] || fail "read rule: inserted twice"
# Both shipped read rules upgrade to the template. An edited line stays as-is.
# shellcheck disable=SC2016 # literal backticks
rule_315='- Read rule: `grep -n` first, then `sed -n` ≤80 lines; never `cat` a source file over 200 lines.'
# shellcheck disable=SC2016 # literal backticks
rule_330="${rule_315%.}"'; one read per command, never chained (`sed …; sed …; rg …`).'
new_rule="$(grep -m1 '^- Read rule:' skills/harness-initial-setup/templates/AGENTS.md.tmpl)"
for old_rule in "$rule_315" "$rule_330"; do
  awk -v o="$old_rule" -v r="$new_rule" '$0 == r { print o; next } { print }' "$RR/AGENTS.md" > "$WORK/rr.tmp"
  cat "$WORK/rr.tmp" > "$RR/AGENTS.md"
  grep -qxF -- "$old_rule" "$RR/AGENTS.md" || fail "read rule: fixture should hold the shipped wording"
  git -C "$RR" -c user.email=t@t -c user.name=t commit -qam old-rule
  out="$(bash "$UPGRADE" "$RR" 2>&1)" || fail "read rule upgrade: expected exit 0"
  echo "$out" | grep -q '^CHANGED: AGENTS.md (updated the read rule)' || fail "read rule: shipped wording must be upgraded (M70-001)"
  grep -qxF -- "$new_rule" "$RR/AGENTS.md" || fail "read rule: shipped line must become the template's"
  [ "$(grep -c 'Read rule:' "$RR/AGENTS.md")" -eq 1 ] || fail "read rule: upgrade duplicated the line"
  git -C "$RR" -c user.email=t@t -c user.name=t commit -qam new-rule
done
mine='- Read rule: Search the index first and read just the relevant section.'
awk -v m="$mine" '/^- Read rule:/ { print m; next } { print }' "$RR/AGENTS.md" > "$WORK/rr.tmp" && cat "$WORK/rr.tmp" > "$RR/AGENTS.md"
edited="$(grep '^- Read rule:' "$RR/AGENTS.md")"
git -C "$RR" -c user.email=t@t -c user.name=t commit -qam edited-rule
bash "$UPGRADE" "$RR" >/dev/null 2>&1 || fail "read rule edited: expected exit 0"
[ "$(grep '^- Read rule:' "$RR/AGENTS.md")" = "$edited" ] || fail "read rule: an edited line must be kept"

# 4d. feature-work scope (M40-001): paragraph right under "## Session loop",
#     the two unedited "every session" lines reworded, once; no heading → TODO
FW="$WORK/featurework"; mkdir -p "$FW"
git -C "$FW" init -q -b main
printf '{ "milestones": {"1":"C"}, "features": [] }\n' > "$FW/FEATURES.json"
printf '# PROGRESS\n' > "$FW/PROGRESS.md"
# shellcheck disable=SC2016 # literal backticks
printf '# A\n\nManual: read it before your\nfirst session. This file is only the map.\n\n## Session loop (summary — full version in the protocol doc)\n\n1. Read `git log -20`.\n\nharness-run\n\n## Rules\n\n- Every session starts and ends green (`scripts/e2e.sh`).\n' > "$FW/AGENTS.md"
git -C "$FW" -c user.email=t@t -c user.name=t add -A; git -C "$FW" -c user.email=t@t -c user.name=t commit -qm seed
out="$(bash "$UPGRADE" "$FW" 2>&1)" || fail "feature work: expected exit 0 (got: $out)"
echo "$out" | grep -q '^CHANGED: AGENTS.md (session loop scoped to feature work' || fail "feature work: change not reported"
[ "$(sed -n '/^## Session loop/{n;n;p;}' "$FW/AGENTS.md")" = "$(grep -m1 '^Feature work only:' skills/harness-initial-setup/templates/AGENTS.md.tmpl)" ] \
  || fail "feature work: paragraph must sit right under the ## Session loop heading"
# shellcheck disable=SC2016 # literal backticks
# (the M41-001 skip line, 3 lines, and the M43-001 outline line, 2, now sit between them)
[ "$(grep -A6 'always apply\.$' "$FW/AGENTS.md" | tail -1)" = '1. Read `git log -20`.' ] || fail "feature work: session steps must follow the paragraph"
grep -qxF 'first feature session. This file is only the map.' "$FW/AGENTS.md" || fail "feature work: 'first session' line not reworded"
# shellcheck disable=SC2016 # literal backticks
grep -qxF -- '- Every feature session starts and ends green (`scripts/e2e.sh`).' "$FW/AGENTS.md" || fail "feature work: gate rule not reworded"
git -C "$FW" -c user.email=t@t -c user.name=t add -A; git -C "$FW" -c user.email=t@t -c user.name=t commit -qm up
out="$(bash "$UPGRADE" "$FW" 2>&1)" || fail "feature work second run: expected exit 0"
echo "$out" | grep -q '^OK: AGENTS.md scopes the session loop to feature work' || fail "feature work: second run should be OK"
[ "$(grep -c '^Feature work only:' "$FW/AGENTS.md")" -eq 1 ] || fail "feature work: inserted twice"
NH="$WORK/noloop"; mkdir -p "$NH"
git -C "$NH" init -q -b main
printf '{ "milestones": {"1":"C"}, "features": [] }\n' > "$NH/FEATURES.json"
printf '# PROGRESS\n' > "$NH/PROGRESS.md"
printf '# A\nharness-run\n' > "$NH/AGENTS.md"
git -C "$NH" -c user.email=t@t -c user.name=t add -A; git -C "$NH" -c user.email=t@t -c user.name=t commit -qm seed
out="$(bash "$UPGRADE" "$NH" 2>&1)" || fail "feature work no loop: expected exit 0"
echo "$out" | grep -q '^TODO: AGENTS.md has no "## Session loop" section' || fail "feature work: missing heading needs a TODO"
! grep -q '^Feature work only:' "$NH/AGENTS.md" || fail "feature work: must not guess where to insert without a heading"

# 4e. plugin-less agents (M41-001): the kit's one-line CLAUDE.md pointer becomes
#     the @AGENTS.md import; a custom CLAUDE.md keeps its text under the import;
#     AGENTS.md gets the declaration, the skip line and the plugin rewording, once
TPL="skills/harness-initial-setup/templates"
PL="$WORK/pluginless"; mkdir -p "$PL"
git -C "$PL" init -q -b main
printf '{ "milestones": {"1":"C"}, "features": [] }\n' > "$PL/FEATURES.json"
printf '# PROGRESS\n' > "$PL/PROGRESS.md"
printf 'See [AGENTS.md](AGENTS.md) — the single agent entry point for this repository.\n' > "$PL/CLAUDE.md"
printf '# GEMINI.md\n\nSee AGENTS.md for everything.\n' > "$PL/GEMINI.md"
# a 3.16.0 AGENTS.md: the template with the old declaration and plugin paragraph
cp scripts/fixtures/agents-3.16.0.md "$PL/AGENTS.md"
git -C "$PL" -c user.email=t@t -c user.name=t add -A; git -C "$PL" -c user.email=t@t -c user.name=t commit -qm seed
out="$(bash "$UPGRADE" "$PL" 2>&1)" || fail "plugin-less: expected exit 0 (got: $out)"
cmp -s "$TPL/pointer.md.tmpl" "$PL/CLAUDE.md" || fail "plugin-less: kit pointer CLAUDE.md must become the template import"
# run state (M52-001): .harness-run/ joins .gitignore once, kept after other entries
echo "$out" | grep -qF 'CHANGED: .gitignore (ignores .harness-run/' || fail "gitignore: CHANGED line missing"
grep -qxF '.harness-run/' "$PL/.gitignore" || fail "gitignore: .harness-run/ not added"
[ "$(head -1 "$PL/GEMINI.md")" = '@AGENTS.md' ] || fail "plugin-less: custom GEMINI.md must start with @AGENTS.md"
grep -qxF 'See AGENTS.md for everything.' "$PL/GEMINI.md" || fail "plugin-less: custom GEMINI.md text must be kept"
grep -qF 'long-running-agent harness, plugin or' "$PL/AGENTS.md" || fail "plugin-less: declaration not reworded"
! grep -qxF 'This repository is operated with the long-running-agent harness. The full' "$PL/AGENTS.md" || fail "plugin-less: old declaration left behind"
grep -qF 'just build it' "$PL/AGENTS.md" || fail "plugin-less: skip line missing"
[ "$(grep -A1 'always apply\.$' "$PL/AGENTS.md" | tail -1)" = "$(grep '^If the human says to skip the harness' "$TPL/AGENTS.md.tmpl")" ] || fail "plugin-less: skip line must follow the feature-work paragraph"
grep -qF 'These steps are the protocol, plugin or not.' "$PL/AGENTS.md" || fail "plugin-less: plugin paragraph not reworded"
! grep -qF 'fallback when it is not installed' "$PL/AGENTS.md" || fail "plugin-less: old fallback wording left behind"
# an upgraded template-shaped AGENTS.md matches the new template
sed -e 's/{{[A-Z_]*}}//g' "$TPL/AGENTS.md.tmpl" > "$WORK/want.md"; sed -e 's/{{[A-Z_]*}}//g' "$PL/AGENTS.md" > "$WORK/got.md"
cmp -s "$WORK/want.md" "$WORK/got.md" || fail "plugin-less: upgraded 3.16.0 AGENTS.md must equal the current template ($(diff "$WORK/want.md" "$WORK/got.md" | head -5))"
# approved outline (M43-001): the outline line follows the skip line, once
# shellcheck disable=SC2016 # literal backticks
[ "$(grep -A1 'flip it to `passing`, commit\.$' "$PL/AGENTS.md" | tail -1)" = "$(grep '^An approved plan or outline' "$TPL/AGENTS.md.tmpl")" ] || fail "outline: line must follow the skip line"
echo "$out" | grep -qF 'CHANGED: AGENTS.md (an approved plan or outline skips harness-brief)' || fail "outline: CHANGED line missing"
git -C "$PL" -c user.email=t@t -c user.name=t add -A; git -C "$PL" -c user.email=t@t -c user.name=t commit -qm up
out="$(bash "$UPGRADE" "$PL" 2>&1)" || fail "plugin-less second run: expected exit 0"
[ "$(grep -c '^An approved plan or outline' "$PL/AGENTS.md")" -eq 1 ] || fail "outline: inserted twice"
for w in 'OK: .harness-run/ is git-ignored' 'OK: CLAUDE.md imports AGENTS.md' 'OK: GEMINI.md imports AGENTS.md' 'OK: AGENTS.md declares the harness, plugin or not' 'OK: AGENTS.md says how to skip the harness' 'OK: AGENTS.md treats the plugin as an accelerator' 'OK: AGENTS.md says an approved outline skips the brief'; do
  echo "$out" | grep -qF "$w" || fail "plugin-less second run: '$w' missing"
done
[ -z "$(git -C "$PL" status --short)" ] || fail "plugin-less: second run must change nothing"
# a hand-written AGENTS.md (no declaration, no template lines): declaration under the title
HW="$WORK/handwritten"; mkdir -p "$HW"
git -C "$HW" init -q -b main
printf '{ "milestones": {"1":"C"}, "features": [] }\n' > "$HW/FEATURES.json"
printf '# PROGRESS\n' > "$HW/PROGRESS.md"
printf '# AGENTS.md — App\n\nContext for agents.\n\n## Session loop\nFeature work only: x. Rules and Needs a human always apply.\n**Start:**\n\nharness-run\n' > "$HW/AGENTS.md"
git -C "$HW" -c user.email=t@t -c user.name=t add -A; git -C "$HW" -c user.email=t@t -c user.name=t commit -qm seed
out="$(bash "$UPGRADE" "$HW" 2>&1)" || fail "hand-written: expected exit 0 (got: $out)"
[ "$(sed -n 3p "$HW/AGENTS.md")" = "$(grep -m1 'long-running-agent harness, plugin or' "$TPL/AGENTS.md.tmpl")" ] || fail "hand-written: declaration must sit under the title"
! grep -qF 'only the map' "$HW/AGENTS.md" || fail "hand-written: a custom AGENTS.md is not 'only the map'"
grep -qF 'Context for agents.' "$HW/AGENTS.md" || fail "hand-written: text must be kept"
grep -qF 'just build it' "$HW/AGENTS.md" || fail "hand-written: skip line missing"
grep -qF 'approved plan or outline' "$HW/AGENTS.md" || fail "hand-written: outline line missing"
[ "$(head -1 "$HW/CLAUDE.md")" = '@AGENTS.md' ] || fail "hand-written: missing CLAUDE.md must be created as the import"
[ ! -e "$HW/GEMINI.md" ] || fail "hand-written: GEMINI.md must not be created"

# .gitignore without a trailing newline: the existing last entry stays whole
GI="$WORK/gitignore"; mkdir -p "$GI"; git -C "$GI" init -q -b main
printf '{ "milestones": {"1":"C"}, "features": [] }\n' > "$GI/FEATURES.json"
printf '# PROGRESS\n' > "$GI/PROGRESS.md"; printf 'node_modules' > "$GI/.gitignore"
git -C "$GI" -c user.email=t@t -c user.name=t add -A; git -C "$GI" -c user.email=t@t -c user.name=t commit -qm seed
bash "$UPGRADE" "$GI" >/dev/null 2>&1 || fail "gitignore no-newline: expected exit 0"
[ "$(cat "$GI/.gitignore")" = "$(printf 'node_modules\n.harness-run/')" ] || fail "gitignore no-newline: got $(cat "$GI/.gitignore")"

sess="skills/harness-session/SKILL.md"
grep -q 'harness-upgrade-structure' "$sess" || fail "harness-session SKILL.md: UPGRADE: offer must point at harness-upgrade-structure"
! grep -q 'recopy the shipped' "$sess" || fail "harness-session SKILL.md: upgrade steps must not be duplicated inline"

# 6. acceptance checks reach upgraded repos (M63-001): the coverage scripts are
#    installed, the gate step is added only when it is green, nothing manual left
KITS="$PWD/skills/harness-session/scripts"
# ck_repo DIR GATE_STYLE: a bounded pre-3.23 gate (cd | root), test folders, a
# passing feature with one check and its test, the repo's own QA tooling, and
# the stale kit acceptance-verdict.sh 3.23.0 told people to copy
ck_repo() {
  local d="$1" style="$2"
  mkdir -p "$d/docs/agents" "$d/docs/qa" "$d/scripts" "$d/tests" "$d/web/src/owner" "$d/node_modules/x/test" "$d/build/test"
  git -C "$d" init -q -b main
  printf '{ "milestones": {"1":"C"}, "features": [ { "id": "M1-001", "milestone": 1, "title": "t", "status": "passing", "verify": "x", "model": "small", "depends_on": [], "paths": ["tests/"], "checks": [ { "id": "M1-001.1", "title": "c", "critical": true, "steps": ["s"], "pass_if": "p", "evidence": "test" } ] } ] }\n' > "$d/FEATURES.json"
  printf '# P\n' > "$d/PROGRESS.md"; printf '# A\nharness-run\n' > "$d/AGENTS.md"
  cp "$SHIPPED" "$d/docs/agents/harness-protocol.md"
  printf 'test("M1-001.1 c @critical", () => {})\n' > "$d/tests/a.test.js"
  printf 'test("renders", () => {})\n' > "$d/web/src/owner/b.test.ts"
  printf 'test("M9-009.1 vendored", () => {})\n' > "$d/node_modules/x/test/v.test.js"
  printf 'print("own qa")\n' > "$d/scripts/qa-coverage.py"; printf '# own checklist\n' > "$d/docs/qa/checklist.md"
  cp "$KITS/acceptance-verdict.sh" "$d/scripts/acceptance-verdict.sh"
  # shellcheck disable=SC2016 # the fixture gate is written literally
  { echo '#!/usr/bin/env bash'; echo 'set -euo pipefail'
    if [ "$style" = cd ]; then echo 'cd "$(dirname "$0")/.."'; else echo 'ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"'; fi
    echo 'LOG="$(mktemp)"'
    echo 'step() { local name="$1" cmd="$2"; bash -c "$cmd" >> "$LOG" 2>&1 || { echo "FAIL  $name"; tail -n 20 "$LOG"; exit 1; }; echo "OK    $name"; }'
    echo 'step tests "true"'
    echo 'echo "GATE GREEN"'; echo 'echo "FULL_LOG: $LOG"'; } > "$d/scripts/e2e.sh"
  git -C "$d" -c user.email=t@t -c user.name=t add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm seed
}

t "M63-001.1 upgrade installs the coverage scripts and is idempotent @critical"
C="$WORK/checks-cd"; ck_repo "$C" cd
out="$(bash "$UPGRADE" "$C" 2>&1)" || fail "M63-001.1: upgrade failed: $out"
for f in check-coverage.sh read-checks.sh; do
  cmp -s "$KITS/$f" "$C/scripts/$f" || fail "M63-001.1: scripts/$f not installed from the kit"
  grep -q "^CHANGED: scripts/$f" <<< "$out" || fail "M63-001.1: installing scripts/$f not reported"
done
[ ! -e "$C/scripts/acceptance-verdict.sh" ] || fail "M63-001.1: the stale kit acceptance-verdict.sh must be removed"
grep -q '^CHANGED: scripts/acceptance-verdict.sh' <<< "$out" || fail "M63-001.1: removing acceptance-verdict.sh not reported"
[ "$(cat "$C/scripts/qa-coverage.py")" = 'print("own qa")' ] && [ "$(cat "$C/docs/qa/checklist.md")" = '# own checklist' ] || fail "M63-001.1: the repo's own QA tooling must be untouched"
git -C "$C" -c user.email=t@t -c user.name=t add -A; git -C "$C" -c user.email=t@t -c user.name=t commit -qm up
out="$(bash "$UPGRADE" "$C" 2>&1)" || fail "M63-001.1: second run failed"
grep -q '^CHANGED:' <<< "$out" && fail "M63-001.1: a second run must change nothing: $(grep '^CHANGED:' <<< "$out")"
grep -q '^OK: scripts/check-coverage.sh and scripts/read-checks.sh' <<< "$out" || fail "M63-001.1: second run must report the scripts current"
[ -z "$(git -C "$C" status --short)" ] || fail "M63-001.1: second run must leave the tree clean"
# a repo's own acceptance-verdict.sh (not the kit's) stays
O="$WORK/checks-own"; ck_repo "$O" cd; printf '#!/bin/sh\n# mine\n' > "$O/scripts/acceptance-verdict.sh"
git -C "$O" -c user.email=t@t -c user.name=t commit -qam own
bash "$UPGRADE" "$O" >/dev/null 2>&1 || fail "M63-001.1: upgrade on own verdict script failed"
grep -q mine "$O/scripts/acceptance-verdict.sh" || fail "M63-001.1: a repo's own acceptance-verdict.sh must be kept"

t "M63-001.2 the gate step is added only when green, else one exact TODO @critical"
grep -qx 'step check-coverage "bash scripts/check-coverage.sh tests web/src/owner"' "$C/scripts/e2e.sh" || fail "M63-001.2: cd-style gate must gain the step with the detected folders: $(grep check-coverage "$C/scripts/e2e.sh")"
[ "$(grep -n 'check-coverage' "$C/scripts/e2e.sh" | cut -d: -f1)" -lt "$(grep -n 'GATE GREEN' "$C/scripts/e2e.sh" | cut -d: -f1)" ] || fail "M63-001.2: the step must come before GATE GREEN"
grep -q "GATE GREEN" <<< "$(cd "$WORK" && bash "$C/scripts/e2e.sh")" || fail "M63-001.2: the gate must stay green"
[ "$(grep -c check-coverage "$C/scripts/e2e.sh")" -eq 1 ] || fail "M63-001.2: the second run must not add the step twice"
Q="$WORK/checks-root"; ck_repo "$Q" root
bash "$UPGRADE" "$Q" >/dev/null 2>&1 || fail "M63-001.2: root-style upgrade failed"
grep -qxF "step check-coverage \"cd '\$ROOT' && bash scripts/check-coverage.sh tests web/src/owner\"" "$Q/scripts/e2e.sh" || fail "M63-001.2: ROOT-style gate must cd to \$ROOT: $(grep check-coverage "$Q/scripts/e2e.sh")"
grep -q "GATE GREEN" <<< "$(cd "$WORK" && bash "$Q/scripts/e2e.sh")" || fail "M63-001.2: the ROOT-style gate must stay green from any folder"
# a repo with tests but no checks yet (no id-titled test anywhere) stays green
P="$WORK/checks-plain"; ck_repo "$P" cd; printf 'test("adds", () => {})\n' > "$P/tests/a.test.js"
jq '.features[0] |= del(.checks)' "$P/FEATURES.json" > "$P/F" && mv "$P/F" "$P/FEATURES.json"; git -C "$P" -c user.email=t@t -c user.name=t commit -qam plain
bash "$UPGRADE" "$P" >/dev/null 2>&1 || fail "M63-001.2: plain upgrade failed"
grep -q '^step check-coverage' "$P/scripts/e2e.sh" || fail "M63-001.2: a repo without checks must still get the step"
grep -q "GATE GREEN" <<< "$(cd "$WORK" && bash "$P/scripts/e2e.sh")" || fail "M63-001.2: a repo without checks must stay green"
# a check with no test would turn the gate red: one TODO with the exact line, gate untouched
X="$WORK/checks-red"; ck_repo "$X" cd; rm "$X/tests/a.test.js"; git -C "$X" -c user.email=t@t -c user.name=t commit -qam red
out="$(bash "$UPGRADE" "$X" 2>&1)" || fail "M63-001.2: red-coverage upgrade failed"
grep -q check-coverage "$X/scripts/e2e.sh" && fail "M63-001.2: a step that would be red must not be added"
[ "$(grep -c '^TODO: .*check-coverage' <<< "$out")" -eq 1 ] || fail "M63-001.2: want exactly one check-coverage TODO: $out"
grep -qF 'step check-coverage "bash scripts/check-coverage.sh tests web/src/owner"' <<< "$out" || fail "M63-001.2: the TODO must name the exact line"
grep -q 'M1-001.1' <<< "$out" || fail "M63-001.2: the TODO must say which check has no test"
# no test folder at all: one TODO, never a guessed folder
N0="$WORK/checks-none"; ck_repo "$N0" cd; git -C "$N0" rm -rq tests web; rm -rf "$N0/tests" "$N0/web"
jq '.features[0] |= del(.checks)' "$N0/FEATURES.json" > "$N0/F" && mv "$N0/F" "$N0/FEATURES.json"; git -C "$N0" -c user.email=t@t -c user.name=t commit -qam none
out="$(bash "$UPGRADE" "$N0" 2>&1)" || fail "M63-001.2: no-folder upgrade failed"
grep -q check-coverage "$N0/scripts/e2e.sh" && fail "M63-001.2: no detectable test folder must not add a step"
grep -q '^TODO: .*check-coverage.sh <your test folders>' <<< "$out" || fail "M63-001.2: no test folder needs a TODO with a placeholder: $out"
# an unbounded gate (no step function): TODO, gate untouched
grep -q check-coverage "$R/scripts/e2e.sh" && fail "M63-001.2: an unbounded gate must not be edited"

t "M63-001.3 no manual step left in the release notes"
v323="$(sed -n '/^## 3.23.0/,/^## 3.22.2/p' CHANGELOG.md)"
grep -qiE 'copy .*check-coverage|add .step check-coverage' <<< "$v323" && fail "M63-001.3: 3.23.0 Upgrade still tells a person to copy scripts or edit e2e.sh"
v325="$(sed -n '/^## 3.25.0/,/^## 3.24.0/p' CHANGELOG.md)"
grep -qi 'Delete .scripts/acceptance-verdict.sh' <<< "$v325" && fail "M63-001.3: 3.25.0 Upgrade still asks a person to delete acceptance-verdict.sh"
W3="$WORK/notes"; ck_repo "$W3" cd; out="$(bash "$UPGRADE" "$W3" 2>&1)"
grep -q '^UPGRADE-NOTE: 3.25.0: .*QA scripts is NEEDS_WORK' <<< "$out" || fail "M63-001.3: an UPGRADE-NOTE must carry its whole note, wrapped lines joined: $(grep '^UPGRADE-NOTE: 3.25.0' <<< "$out")"
grep -qF 'check-coverage' README.md || fail "M63-001.3: README must say the upgrade installs the coverage check"

echo "UPGRADE TESTS GREEN"
