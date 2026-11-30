---
name: refine-design
description: Refine a feature or issue note until it is ready to implement. Writes a question list, fans out 4–15 read-only research agents over the code, the project's notes and the web, verifies what the design rests on, and rewrites the note with answers, corrections and the decisions left for the owner. Use when a note exists and the user asks to flesh it out, refine it, make it implementation-ready, or run subagents on the codebase and the web for implementation details, best practices or how others solved the problem, before implementing. Not for implementing, not for small edits or rewording of a note, not for writing a note's first draft, not for a question one search answers, and not for weighing a single decision (use brainstorming for that).
argument-hint: <path to the note>
---

# refine-design

Note to refine: $ARGUMENTS

If that is empty, use the note under discussion in this conversation. If there is none, ask
for the path and stop.

## What the run must produce

The note, rewritten so that someone can implement it without re-deriving the design and
without deciding a hard question in haste. At exit:

- Every open question the draft raised, stated or implied, is answered with cited evidence
  or turned into a decision row with options and a recommendation.
- The change lands on a named seam of the existing system. What is reused and what is new
  are named. A redundant reimplementation of something that already exists has been ruled
  out by reading, not by memory.
- The chosen approach names at least one rejected alternative and why it lost.
- Claims carry evidence labels, numbers carry sources, and corrections to the previous
  version are listed.

The run does not implement, does not edit source, and does not decide product, cost or
irreversible questions for the owner. Thoroughness matters more than cost or length: a
longer note that answers everything is the point. That is no reason to run the agents on
the most expensive model (Rules → Agent model).

## 1. Intake

1. Read the note, every note it links to, and the project's instructions (`CLAUDE.md`,
   `AGENTS.md`): where notes and research live, the stack, the non-negotiables.
2. Record the "before" version: the note's last commit. If the note has uncommitted
   changes, commit them by path first, so the rewrite can be diffed against them.
3. Record the commit each checkout is at (code, notes).
4. Pick a tier and say why in one line:

   | Tier | Scope | First wave | Second round |
   |---|---|---|---|
   | S | A bounded fix or feature inside one component, on a known seam | 4–5 agents | ≤ 2 |
   | M | Crosses two components, or touches a contract: API, schema, config, prompt | 6–9 | ≤ 3 |
   | L | Architecture, a new subsystem, a lifecycle change, or anything with a rollout | 10–15 | ≤ 5 |

5. Skip when the note already passes the exit checklist, when the change is trivial, or
   when the note has no open question. Say so and stop.

## 2. Questions first

Before launching any agent, write the question list. It decides the quality of the run.

- the open questions the note states;
- the assumptions it makes without stating them: a mechanism it presumes exists, a
  behaviour it presumes, a limit it presumes holds;
- the decisions it implies but does not name;
- its claims about the past: "we rejected X", "Y was built for this", "Z has no callers".

Number them Q1, Q2, … and give each a lens (§3). Each question gets its own agent, except:

- At tier S, two questions may share an agent. At tier M, only when they read the same
  code or sources. At tier L, never.
- Claims about the past are not questions of their own. Fold each into the brief of the
  question that reads the same sources. Only claims that fit nowhere go to one shared
  claims-check agent (Trail lens).
- A question that no lens fits is usually a decision for the owner. It goes straight to
  the decisions, without an agent.

Write the list into the conversation, then launch without waiting.

## 3. Lenses

A lens is the kind of evidence an agent is sent for.

| Lens | Question it answers | Where it looks | Agents |
|---|---|---|---|
| **Seams** | What exists, which layer the change lands on, which conventions apply, what gets reused, which tests exist, what would be redundant | The repository or material, read-only | 1 per seam the change lands on, at most 3 |
| **Trail** | What was decided or rejected before and why; which open issues touch this | The project's notes, archive and backlog; git history searched by message | S 0 · M 1 · L 1 |
| **Reference** | Given the proposed mechanism, how it is done well: the canonical implementation, known pitfalls, the numbers that bound it | Web, primary sources only | 1 per mechanism |
| **Framing** | Given only the problem, how others solved this class of problem; the alternatives, including the simplest one and doing nothing; when each would be the better choice | Web, and any comparable systems the owner named | S 1 · M 1 · L 2 |
| **Adversary** | Why the current proposal fails: failure modes, hidden costs, second-order effects, what an experienced reviewer would reject | The note, the code, the web | 1 at every tier |
| **Verification** | How the result is proven: tests, live check, gate, rollout and rollback | The test tree, CI, past gate records | L 1 |
| **Live probe** (optional) | Turns an [I] answer into [V] by observing the running system | Read-only queries; writes only on a disposable local environment | When an [I] answer could be settled cheaply |

Rules the lenses carry:

- Framing agents get the problem statement only: no proposal, no options, no
  recommendation. Everything else they may have.
- Seams and Trail read the checkouts as they are, at the recorded commits, and cite
  symbols, not line numbers.
- A live probe never writes to a shared environment. It writes to a disposable local
  environment only where the project's instructions allow it, and records setup and
  teardown in its report. When in doubt, it is read-only.

## 4. Briefs

Every agent gets the brief in `references/brief.md`, filled in, including the absolute
path of `references/report.md` in this skill's base directory, so it can read the report
template.

Reports go where the project keeps research. Its instructions say where; in a knowledge
vault that is usually `knowledge/research/<topic>/reports/`. A project without such a
place gets `research/<topic>/` next to the note. File name:
`<topic>_research_<lens>[_<n>].md`, where `<topic>` is a short slug of the note's name.

## 5. Fan out

Launch the whole first wave in one message, so it runs concurrently. The mechanics are in
"Fan out here" at the end. Wait until every agent has finished before synthesising.

## 6. Synthesis

Do this yourself; never delegate it. The conflicts between reports are where the value
is, and only the agent that holds the whole picture, including the conversation that led
to the note, can see them.

1. Run `git status` on every checkout the agents could reach. Nothing may have changed
   except the new report files. If something did, stop and tell the owner.
2. Read every report in full, one lens at a time, not only the short returns.
3. Build the question table: Q → answer → evidence → status (*answered*, *decision*, or
   *unresolved*).
4. Name the conflicts between reports and resolve them by evidence rank. A conflict the
   rank cannot settle becomes a decision row or a second-round question.
5. Before a claim that a decision or work package rests on goes into the note, verify it
   yourself: open the file, open the source. Never relay it on an agent's word.
6. Drop every number that has no source.
7. Record side-findings as unverified, with the report that raised them. Don't fix them.

## 7. Second round

At most one, within the tier's cap, aimed only at questions the first wave raised or
left unresolved. If a third would be needed, the question list was wrong: stop and say
so.

## 8. Rewrite

Rewrite the note; don't append to it. Keep its facts (reproductions, measurements,
counts) unless the research corrected them. The result must pass
`references/exit_checklist.md`: a small issue note covers each item in a few lines, an
architecture note covers them in full. End with the refinement record described there.

Then:

- If a backlog or index row points at the note, update it when its title, priority or
  summary no longer matches the rewritten note.
- If the note lives in a git repository, commit the note, the reports and any backlog
  change by path, as one commit, unless the project's instructions say otherwise. Never
  push.

## 9. Handback

Reply with:

- what changed in the note, the most important correction first;
- the decisions for the owner, each with its recommendation;
- the side-findings, one line each, with an offer to file them as backlog rows;
- the commit, and any checklist item that is still not met, with the reason.

Don't restate the note.

## Rules

### Read-only

No agent edits source, notes or configuration, or changes an environment (live-probe
exception in §3). The synthesiser edits the note and, if needed, its backlog row. Report
files are new files.

### Evidence

| Label | Meaning | Rank |
|---|---|---|
| [V] | Read in the code, or in the tool's or vendor's own documentation. For what the project decided or recorded: read in its notes. A note's claim about how the system behaves is not [V] until it is read in the code. | 1 |
| [T] | Proven by a test that runs in the repository | 1 |
| [P] | A primary external source: official documentation, the source of the project cited, a paper, an RFC, a postmortem by the people involved | 2 |
| [I] | Inferred from code or material that was read but not run | 3 |
| [S] | A secondary external source: a blog, a tutorial, a forum answer | 4 |
| [U] | Unconfirmed: stated without a source | 5 |

- A load-bearing claim, one that a decision or work package rests on, enters the note only
  at rank 1 or 2.
- Failure modes may be [I]; label them. A decision or work package may not rest on an [I]
  alone.
- Two [S] sources that agree do not make a [P].
- A number without a source does not appear.

### Anchoring

The draft's proposal is a hypothesis, not the frame. Framing agents never see it, and the
Adversary argues against it. For the chosen approach, the note names the closest
alternative and why it lost. If no alternative was found, the note says so.

### Deciding versus escalating

Decide a question yourself when the evidence is rank 1 or 2 and the choice is technical,
reversible, or cheap to change. Escalate it when it is a product question, a cost
question, irreversible (a schema, a public contract, a deployment default), or when the
evidence is split. An escalation is a decision row: the options, a recommendation, the
reason, and what evidence would settle it. A run that returns more decision rows than
answered questions has failed; say so in the handback.

### Agent model

Every research agent runs on a tier-3 model, whatever model runs the session: never
above it, never below it.

| Tier | Models |
|---|---|
| T1 | Haiku, Luna, 8B-class models |
| T2 | Sonnet, Terra, Gemini Argon, DeepSeek Flash, Kimi K3.1 Pro |
| T3 | Opus, Sol, Gemini Carbon |
| T4 | Fable, Astra |

Placed by the Artificial Analysis Intelligence Index v5.0.2, checked 2026-11-30. No
open-weights model reached T3 on it. In a harness with only open models, use the
strongest one available and check its reports more closely in the synthesis.

- A session on T4 sends its agents to T3. Reading code, notes and the web is well within
  T3, and a wave of 10–15 agents on T4 can use up a week's plan limit in one run (it did,
  2026-11-29).
- A session on T3 keeps T3 for its agents.
- Don't drop to T2 or T1 to save money. Design is where a weak answer costs more than the
  tokens it saved.
- The synthesis (§6) and the rewrite (§8) stay with the session model. That is where the
  session's own tier pays off.

## Fan out here (Claude Code)

- One Agent tool call per agent, all first-wave calls in a single message. Use
  `subagent_type: general-purpose` for every lens: it can search the web and write its
  report file. `Explore` cannot write files.
- Pass `model: "opus"` on every Agent call (Rules → Agent model). Left out, the agent
  inherits the session model, which may be Fable. A fork always runs on the session model
  and ignores the override, so never fork a research agent.
- The brief forbids every write except the report (and a live probe's recorded setup).
  Synthesis step 1 checks that it held.
- Agents run in the background and notify when they finish. Don't start the synthesis,
  and don't guess at a report, before every agent has finished.
- Concurrency defaults to 20, above the tier-L cap, so the tier's cap is the binding one.
- Record the tokens each agent reports. Your own are not visible to you, so the record
  counts subagent tokens only.
