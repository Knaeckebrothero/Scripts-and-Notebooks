# Skills

Agent skills I wrote, kept here so they have a history. Each folder is one skill in the
standard layout: a `SKILL.md` with frontmatter, plus optional `references/`.

| Skill | What it does |
|---|---|
| [refine-design](refine-design/SKILL.md) | Refines a feature or issue note until it is ready to implement: a question list, a fan-out of read-only research agents over the code, the notes and the web, then a rewrite with answers, corrections and the decisions left for the owner. |

## Install

Claude Code loads personal skills from `~/.claude/skills/<name>/`:

```bash
cp -r skills/refine-design ~/.claude/skills/
```

The copy in `~/.claude/skills/` is the one that runs. After changing it, copy it back here
and commit.
