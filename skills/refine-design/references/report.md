# Report template

Write the report in this shape. Keep facts and recommendations apart, and cite every
finding.

```markdown
# <topic>: <lens> report <n> (Q<n>)

- **Question:** <Qn, as given in the brief>
- **Lens:** <lens>
- **Date:** <YYYY-MM-DD> · **Checkouts:** <repo @ commit>, <notes @ commit>
- **Searched:** <code paths, notes, queries, sites>

## Answer

<One paragraph that answers the question, with its label. "Not found" is an answer.>

## Evidence

| # | Finding | Label | Source |
|---|---|---|---|
| E1 | … | [V] | `path/to/file.py::Symbol` |
| E2 | … | [P] | https://… |

## Claims checked

| Claim (note section) | Holds? | Label | Source |
|---|---|---|---|

## Fit to our constraints

<How the answer fits the stack and the non-negotiables named in the brief.>

## Not found

<What was looked for and not found, and where.>

## Recommendation

<Separate from the facts: what the design should do, and why.>

## New questions

<Questions this research raised, or "none".>

## Side-findings

| Finding | Label | Source |
|---|---|---|

## Confidence

<High, medium or low, and why.>
```

Leave out "Claims checked" when the brief named no claims.

A live probe's report adds a **Probe log** section after Evidence: the environment, every
command or query with its result, and the setup and teardown.

Labels: [V] code or its own docs (for project decisions: the notes) · [T] a test in the
repository · [P] primary external source · [I] inferred, not run · [S] secondary source ·
[U] unconfirmed.
