---
name: scope-audit
description: Score whether a change solves one problem, how much of it is signal, and how its functions are composed, with Jev, then plan the split or the restructure and list the evidence a reviewer needs. Use before opening a pull request, and when reviewing one.
---

# Scope audit

A change earns review when it solves **one problem**. Code earns trust when its
**evidence** lives in names, types and seams rather than in prose. The opposite is a pull
request a reviewer cannot accept in part, and functions whose rules only a comment or the
caller's memory keeps. This skill measures a diff for both. It also measures the **signal**:
the share of the change that the stated goal needs. It turns each verdict into a concrete
edit: a split plan with an order, a hunk to move or drop, or a restructure small enough to
suggest inline.

Jev scores; you decide. Every signal is evidence about one change or one function, and the
diff settles the question.

## What good looks like

These carry the standard. Reach for them when you write the fix.

- **One sentence of problem.** Every hunk serves it. A large change can still be one problem
  if its lines carry one invariant through many call sites. An example is composing a
  service's configuration once and handing it down.
- **A constructor that rejects bad input**, so the type carries the invariant: a range type
  whose `new` returns `None` for `start > end`.
- **A decision forced at the type**: an error that can only be built as `client` or
  `server`, so every call site states which.
- **A guard whose destructor runs the second step**, so a pair such as reserve and release
  cannot drift. The caller holds a value, and dropping it settles.
- **A trait seam around I/O**, with one implementation per backend and one for tests, so
  tests drive real code instead of mocking modules.
- **Names with the unit last** (`retry_delay_ms_max`) and functions named by their verb,
  short enough to read whole.
- **An enum where a flag would be**, so each call site says what it means.
- **Logic that takes its input as a value.** A parser takes a lookup or a struct. `main` or
  an adapter reads the environment once. A test passes a value and reads a value, and it
  mutates no process state.
- **A decision returned as a value**, such as an enum of what to do. A thin caller performs
  it. A test then checks the decision without the effect.

Generated and mechanical lines do not count against scope. They are lockfiles and generated
files, a rename or lint fix carried across the repository, and a move with no edits. A reviewer reads
them through their generator or as one repeated edit. The scorer separates them.

## 1. Measure

```
node ~/.claude/skills/scope-audit/scripts/scope-score.ts --text --body <description> [--base <ref>]
node ~/.claude/skills/scope-audit/scripts/scope-score.ts --text --body <Digest>/pr.md --diff <Digest>/diff.patch --repo <Local checkout>
```

The first form audits your own branch against the merge base with `<ref>`, working tree
included. `<ref>` defaults to `origin/HEAD`. `<description>` is the PR body you are about
to open, as a file. The second form audits a pull request from the review digest. Both read
`TYPESAFE_API_KEY`. If the key is missing or Jev fails, do steps 2 to 4 by reading the diff.
Then say in your report that the scorer did not run.

The first lines split the changed lines into generated, mechanical and hand-written, and give
a verdict:

| Verdict | Means |
| --- | --- |
| `one-problem` | The hand-written change is small, or every substantial concern is one. Go to step 4. |
| `propose-concerns` | Large enough that only the files can tell. Do step 2. |
| `split` | Two or more concerns each carry a substantial share. Do step 3. |

### Signal and noise

With `--body`, the scorer judges every hand-written hunk against the goal the description
states. A hunk the goal needs is signal, and its action is `keep`. Every other hunk gets
one of these actions:

| Action | Means | The edit |
| --- | --- | --- |
| `split` | A useful change that serves another goal. | Move it to its own pull request, as step 3 says. |
| `revert` | Churn that changes no behaviour. | Drop it from the branch. |
| `hardcode` | An option that nothing sets to a second value. | Replace it with a constant. |
| `inline` | A type-level layer with one use in the repository. | Put its code at that use. |
| `reuse` | A second copy of an item the repository defines. | Use the existing item. |

A hunk alone cannot show one use or an existing definition. The scorer offers `inline` and
`reuse` only when `git grep` over `--repo` shows that evidence.

The scorer also counts the **moving parts** each hunk adds. A moving part is a dependency,
an option, an abstraction, shared or persistent state, or an external call. A part on a
kept hunk is one the goal needs. A part on any other hunk is avoidable. The `Signal` line
gives the tier:

| Tier | Means |
| --- | --- |
| `focused` | At least 85% of the lines are signal, and at most one part is avoidable. |
| `mixed` | 60% to 85% of the lines are signal, or two parts are avoidable. |
| `noisy` | Less than 60% of the lines are signal, or three or more parts are avoidable. |

`Worth a look` lists each hunk whose action has a confidence below 0.6. Read the hunk and
decide. It counts toward no tier.

Noise is judged against the description. If the description states no goal, such as "misc
fixes", write the goal first and measure again. Never widen a description to make a hunk
pass. A second goal in the description is a second pull request.

Apply `revert`, `hardcode`, `inline` and `reuse` on the branch. A `split` hunk goes to
step 3 with any verdict.

## 2. Name the concerns, then score again

Write 2 to 5 concerns to a JSON file, `[{"id": "<slug>", "statement": "<one sentence>"}]`,
from the description and your own reading of the diff, and run the same command with
`--concerns <file>`.

A concern is a **problem a reviewer could accept or reject on its own**, stated as what
changes and why, naming the symbols it touches. A helper, test or config value that only one
concern needs belongs to that concern. The same fix carried into two crates is one concern.
Jev assigns every hand-written file, or every hunk of a file over 120 hand-written lines, to
one concern, to `wiring` (plumbing between concerns) or to `unrelated`.

The output lists the lines per concern with each piece and its confidence, and an **order**:
`A before B` when B uses an item A defines, and `entangled` when two concerns use each
other's items. Place a piece below 0.5 confidence yourself by reading it.

A large `unrelated` group usually means a concern you did not name. Read its pieces, name
the concern, and score again before planning anything.

## 3. Plan the split as a stack

If the verdict is `split`, plan a **stack** of pull requests, one layer per concern, built
with the `gh-stack` skill. The bottom layer merges first. Each layer is reviewed and merged
on its own while the ones above it wait. A reviewer then reads one problem at a time, and
the author keeps working on top. Each layer carries:

- a branch name, a conventional title and the one-sentence problem it solves,
- its files and hunks, as `path:line` from the pieces,
- what it needs from the layers below it,
- how it is verified on its own: the evidence from step 5 that shows it works before the
  next layer exists.

Layers follow the `before` edges, the owner below its user. An `entangled` pair resolves by
moving the shared items, usually a trait method or a type, into the lower layer. `wiring`
travels with the layer that needs it. `unrelated` lines become their own layer or leave the
branch. A concern with no edge to the others is no layer at all. It becomes its own pull
request off the trunk, so it never waits on the stack.

### Noise leaves the change

A `split` hunk from step 1 never travels with the signal. Group the `split` hunks by the
goal each group serves. A group the signal does not use becomes its own pull request off the
trunk. A group the signal uses becomes a layer below it. Write a description for each group
and measure the group again. A change set aside is held to every rule in this skill.

A measurement or test harness that proves a later fix sits **below** it, so the fix is
judged against a baseline. A configuration knob sits **in** the layer whose behaviour it
switches.

End the plan with the commands that build it, bottom layer first:

```
gh stack init <bottom-branch>
gh stack add <next-branch>      # one per layer, in order
gh stack submit --auto
```

## 4. Restructure the flagged functions

The function list scores every non-test function the diff touches. Tests and benchmarks are
held to their own standard and left out.

| Action | The edit |
| --- | --- |
| `type-the-invariant` | Move the rule into a type: a guard value whose `Drop` or `finally` runs the second step, a newtype whose constructor rejects bad input, an enum for a state a flag tracked. Delete the comments that kept the rule. |
| `extract` | Name each responsibility as its own function and leave the original as the sequence of calls. Give the names. |
| `split-flag` | Two functions, or an enum the caller names, in place of the parameter the body branches on. |
| `merge-duplicate` | One helper for the repeated steps, with the signature that serves every copy. |
| `lift` | Move the logic out of the I/O. Split the function into a pure one that takes the value or returns the decision, and a thin one that reads or performs. Name both. Read the ambient source once in `main` or an adapter. |
| `keep` | Leave it. |

### Added exemptions

The report also lists every added line that opens a way around the compiler's or the
linter's rule on ambient state: `#[expect(unsafe_code)]`, `#[allow(...)]` on the same lint,
and an `unsafe` block that sets or removes an environment variable. Each one is a finding
with no Jev score. An existing exemption is not precedent. Write the `lift` the exemption
was meant to avoid. If a reader can check a reason the exemption must stay, state that
reason in the PR body.

`uncertain` lists signals near the threshold on functions long enough to matter: read the
function and decide. The same finding repeated across thin forwarding implementations of
one trait is one finding, at the trait.

Show the change where it fits. A restructure of 15 lines or fewer inside one hunk is a
```suggestion block. A larger one is a fenced sketch of the new types and signatures, with
the names, at the function it replaces.

## 5. Give the reviewer the evidence

A reviewer must not have to run the change to believe it. The report ends with `Evidence
the reviewer needs`: each kind of evidence the signal hunks owe, with the hunks that owe
it. Produce each kind and attach it.

| Kind | Owed when | What to attach |
| --- | --- | --- |
| `test` | A hunk changes what code does when it runs. | One test per behaviour, named. Its output when it fails on the base, and when it passes on the change. |
| `benchmark` | A hunk changes speed, memory use or cost. | The benchmark and its command. The figures on the base and on the change, from the same machine. Memory use, if the change affects memory. |
| `runtimeTrace` | A Rust hunk changes async behaviour. | A dial9 trace on the base and on the change, under the same load. The output of the `dial9-red-flags` scan for each. |
| `fuzz` | A hunk parses or validates input from outside the process. | The fuzz target or property test. The run: its duration, its executions and each failure it found. |
| `userStory` | The description states something a user or an operator can do or see. | The story, walked in the running system. Each step, and what happened. |
| `screenshot` | A hunk changes a user interface. | The screen before and after, through the `image-upload` skill. |
| `log` | A hunk changes how a system is built, deployed, configured or started. | The command and its output from a real run, cut to the lines that show the change. |

- **Evidence is per layer.** Each layer of a stack carries the evidence for its own hunks,
  measured against the layer below it. A small layer gets no exemption. If a layer cannot
  be verified without the layer above it, the two are one layer.
- **Evidence is to the point.** One test that pins the behaviour is evidence. A test that
  restates the implementation is noise, and so is a full log.
- **A harness is its own layer.** A benchmark, a fuzz target or a trace setup that the
  repository does not have yet goes below the change it measures, as step 3 says. The base
  figures then exist before the change does.
- **State what you did not produce.** If you cannot produce a kind, write the kind and the
  reason. Never leave it out, and never describe a run that did not happen.
- **Disagree in a sentence.** The list comes from Jev's answers on each hunk. If a hunk
  does not owe a kind, say why in the same place.

The `pr-description` skill says where evidence goes. A measured result that is the point of
the change goes in the body. All other evidence goes in the companion comment.

## 6. Close

**Authoring.** Build the stack from step 3 before opening any PR, one commit series per
layer. Then apply the function edits in the layer that owns each function, run the
repository's checks, and measure each layer again with `--base <the layer below>`. You are
done when every layer has the verdict `one-problem` and the tier `focused`, and every
flagged hunk and function is edited or deliberately kept. A kept hunk or function needs a
reason you can name in a sentence. Then give each layer its evidence from step 5.

**Reviewing.** The split plan goes in the review body, with the `split` and `revert` hunks
as `path:line`. A `hardcode`, `inline` or `reuse` hunk is an inline comment with its edit.
Each function finding is an inline comment with its edit, in the format the reviewing
agent's file sets. The score is how you found it, not why it should change: the finding
argues from the code.

## Retire a signal

Each signal exists because the codebase does not yet carry its convention. When the codebase
carries it, the signal costs a call and says nothing. Retire a signal when either condition
holds, and delete its question, its action and its text here.

- **A lint enforces it.** For `ambientInput` in Rust, that is `unsafe_code = "forbid"` and
  `clippy::disallowed_methods` for `std::env::var`, `std::env::set_var` and
  `std::env::remove_var` in the workspace lints, with `main` and the named adapter modules
  as the only exceptions. The compiler then says what the audit said.
- **Merged work no longer trips it.** Run the scorer over a sample of recently merged pull
  requests. If the signal flags fewer than 5% of the touched functions for two quarters in a
  row, the convention is implied by the code.

`decisionTangledWithEffect` has no lint. It retires by the second condition only.

## Calibration

`scripts/labelled.json` holds labelled PR descriptions, hunks and functions from
FactbirdHQ/nest and the author's own PRs. The tier thresholds are `DEFAULT_SNR_THRESHOLDS`
in `scripts/scope.ts`. After changing a question or a threshold, run from
`config/claude/skills/scope-audit` in nixfiles

```
node scripts/scope-score.ts --calibrate scripts/labelled.json
node --test scripts/scope.test.ts
```

and compare agreement before and after. Reword a question with the `typesafe-ai` skill open,
and add a case for every verdict the audit got wrong in practice.
