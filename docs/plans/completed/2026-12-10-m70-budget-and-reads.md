# M70 · Session limits and focused reads

## M70-001 · Stop for real limits and keep reads focused

Builders continue until the feature is done or a real limit requires a stop.
They leave a resume point and report `session budget` on a resource stop.
Each orchestrator retries once at the same size in a fresh session. The
Claude edition still surfaces its measured context notice.

Use one read rule in the protocol, builder agents, and scaffolds. Search
first and read the parts that matter. Update the two exact shipped rules
in existing AGENTS.md files during a kit upgrade. Preserve custom rules.

## Verify

Run `bash scripts/e2e.sh`. Check both upgrade inputs, custom and missing
rules, generated builder formats, real budget recovery, and template sync.
Record the baseline from the checked-in run reports in the PR body.
Measure after the change with a real run later.
