# Skill distribution

A global receipt identifies one shared original (stored or linked) and zero or more per-agent versions. Keep three facts separate: the configured switches, the physical entries that actually exist, and the agents that can read each entry. An agent may read another agent's entry. A matching hash never proves ownership. Project copies retain their own scope.

## Transitions and invariants

- Change readers only through one strict toggle plan. Recheck the installation, affected paths, other readers and project copies under the writer lock before the first change. If the target has another reader or an unmanaged copy could become visible, refuse exclusive use. Do not rewrite another app's preferences. This evaluates configured loaders, not OS file access.
- Consolidate only matching, verified global copies. Keep explicit variants separate. Record old directories and shortcuts for Activity undo. Preview differing files before choosing a version.
- Fork from the shared original to an independent version. Record a fingerprint of the common ancestor and keep its immutable contents in the store. Agent-specific adaptations continue to follow updates. Independent versions do not.
- Merge from the saved ancestor, current shared original and current independent version. A conflict blocks publication. A successful merge updates the shared original, keeps the separate version and advances its merge base. Returning to shared is a separate choice. Never overwrite a linked external checkout.
- All changes go through a Plan. A stale preview fails before publication. The existing step journal owns recovery; resume reuses staged inputs rather than regenerating them from changed files.

## Verification in a stand-in home

Use an isolated verification directory and the standard seed. All snapshot runs here use
`-snapshotHeadless YES -selectSkill alpha-skill -welcomeSeen YES`. Add
`-snapshotWindow versionPlan` for a read-only distribution preview, or `-autoConfirm 0.2`
to apply a test change in the fixture. Never combine those two flags.

1. Adopt with `-proposeAdopt alpha-skill`. Inspect `cli -- status alpha-skill --json`.
   Compare `distribution.configured` with each entrance's readers, indirect readers and candidates.
2. In the skill's More menu, open 使用範圍與版本. Preview `-proposeDistribution only@claude-code`.
   With overlapping reader rules the plan must name the other reader and leave all links alone.
3. Fork with `-proposeDistribution fork@claude-code`. Edit the fixture's Claude version.
   Verify the shared file is unchanged. Preview and then apply `-proposeDistribution merge@claude-code`.
   Verify the shared edit, then `-proposeDistribution reset@claude-code` to return to one original.
4. Copy the shared folder into a free global writable entrance. Preview and apply
   `-proposeDistribution consolidate`. Check that both links lead to one original.
   Content differences, project copies and explicit variants must be preserved.
5. Run `swift test --filter SkillDistributionTests` for stale previews, conflicts and undo.
