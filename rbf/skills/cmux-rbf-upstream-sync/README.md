---
name: Read Me
rules: |
  - Use skill: `docs-to-changelog session-context README.md` for `Changelog`
---

# 🔵⋯ Feature Ship Plan
# 🟠⋯ Done
- [x] Created from the `cm-142` sync's procedure and tools (`cm-97.2`, 2026-11-26)

# 🟠⋯ Next
- [x] Improve with manage-skills-improve skill (simple, 2026-11-26)
- [x] Retired `rbf/scripts/upstream-sync.sh`, which rebased with `--ignore-immutable` and expected a force-push (Tom: "Retire it (Recommended)", 2026-11-26)
- [x] Moved the sync notes in from `rbf/SYNC-NOTES.md` (Tom: "Doesn't it belong in the skill? Isn't that the whole point of creating the skill?", then "yes", 2026-11-28), and renamed them `references/what-to-keep.md`, "What a sync must keep" (Tom: "agree")
- [ ] Codex finds skills through `.agents/skills`, which points at upstream's `skills/`, so it can't see this one. Claude finds it through `.claude/skills/cmux-rbf-upstream-sync`

---

# 🔵⋯ Changelog
## 🟠⋯ Added for Builders
- 2026-11-26 - feat | take upstream's newer code into the fork by one merge commit, from one written procedure and the last sync's tools, instead of rebuilding both by hand each sync
