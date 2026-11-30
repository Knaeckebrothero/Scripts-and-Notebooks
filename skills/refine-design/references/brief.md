# Brief template

Fill every `<…>`, delete the lines that don't apply, and send one brief per agent.

```
You are one research agent in a design refinement. Answer one question, write one
report, and change nothing else.

Question <Qn> (<lens>): <the question>
Why it matters: <which part of the design depends on the answer>

Context:
<The note's problem statement, and the excerpt this question comes from.>
<Framing agents: the problem statement only. Leave out the proposal, the options and any
recommendation.>
Also check these claims from the note against the same sources:
- "<claim>" (<section of the note>)

Constraints:
- Stack and non-negotiables: <from the project's instructions>
- Checkouts: <repo path> at <commit>; <notes path> at <commit>

Rules:
- Read-only: don't edit, build, commit, or change any environment. The only file you
  write is your report.
  <Live probe only: allowed are <read-only queries against …> and <writes on the
  disposable local environment …>. Record setup and teardown in the report.>
- Cite every claim: a URL, or `path::symbol`. No line numbers.
- Label every finding:
  [V] read in the code or its own documentation (for what the project decided: read
      in its notes)
  [T] proven by a test in the repository
  [P] a primary external source
  [I] inferred from material that was read but not run
  [S] a secondary source: blog, tutorial, forum
  [U] unconfirmed
- Prefer primary sources: official documentation, the source of mature projects,
  postmortems by the people involved, papers, RFCs.
- Write "not found" rather than fill a gap. Drop any number you cannot source.
- Keep facts apart from recommendations.
- Anything wrong but unrelated to the question goes under Side-findings. Don't chase it.
- Stop when the question is answered with [V], [T] or [P] evidence, or when the sources
  are exhausted.

Deliver:
1. Write the full report to <absolute report path>, in the shape of
   <absolute path of references/report.md>.
2. Return only this:
   Q<n> answer: <one paragraph> [label]
   Top evidence: <2–4 citations>
   Fit: <one or two sentences on how it fits our constraints>
   New questions: <or "none">
   Side-findings: <one line each, or "none">
   Confidence: <high / medium / low>, because <…>
   Report: <path>
```
