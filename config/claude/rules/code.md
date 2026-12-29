# Code

## Type JSON with Serde

In Rust, every JSON shape the code builds or reads is a struct or enum deriving `Serialize`
and `Deserialize`. Never use a `serde_json::json!` literal or an index into a
`serde_json::Value`. A type names its fields where a reader looks for them. The compiler
rejects a renamed or missing field, which a `json!` literal ships without a word.

- **An API that accepts JSON takes a type or `impl Serialize`**, never `serde_json::Value`.
  A `Value` parameter leaves every caller one `json!` away from an untyped payload, so fix
  the signature in the library before its callers multiply.
- **Existing `json!` is not precedent.** Match the surrounding code's naming and layout, and
  write the type anyway.
- **Wire names come from attributes**, such as `#[serde(rename_all = "camelCase")]`, not from
  string keys spelled at each call site.
- **`Value` stays only where the shape is open**: a vendor payload passed through verbatim,
  or a column that stores arbitrary documents. Deserialize the fields the code reads from it
  into a type.
- **Tests follow the same rule.** A fixture is a value of the type under test, serialized.

## Lift logic out of I/O

In any language, put a rule in a function that takes its input as a value, and read the
environment, the clock or a global once, in `main` or an adapter. A test then passes a value
and reads a value.

- **Compose configuration once.** Parse it into a typed struct in `main` and pass it down.
  A library function takes the struct or a lookup, never `env::var`.
- **Return the decision.** Return what to do as a value or an enum. A thin function performs it.
- **A test never mutates the process environment.** Never add `unsafe`, `set_var` or
  `remove_var` to reach code. Lift the code instead.
- **Existing exemptions are not precedent.** A `#[expect(unsafe_code)]` marked grandfathered
  is a debt. Do not copy it.

The `scope-audit` skill scores these and lists the condition that retires each signal.

## Settle the premise before the code

A sound change to the wrong cause still closes unmerged.

- **Name who needs it.** State the user, alarm or ticket that the change serves. If you find
  none, report the finding instead of fixing it, unless the task asks for such fixes.
- **Fix the debt or leave it.** If a replacement for the faulty interface exists, move the
  caller to the replacement. Never add a patch that keeps the old interface in use.
- **Measure before you optimise.** Profile the slow path and name the step that takes the
  time. Write the smallest version, and measure it against the base. Add its configuration,
  metrics and stacked PRs only after the figures show a gain.

## Let a type hold the rule

If a comment needs "must", "only", "never both" or "callers", look for a type that holds the
rule. Write the type and leave the comment out.

- **Values that are valid only together** are one struct, or one variant of an enum.
- **A sentinel is an enum.** An empty string, a `0` or a `None` that means "failed" or
  "disabled" becomes a named case.
- **An id, a unit or a format is a newtype.** Parse it where it enters the service, so no
  later code can receive a bad one.
- **A step that must follow another** runs in a guard, through `Drop` or `finally`.

If the type changes call sites that the task does not touch, name it as a follow-up instead.

## Reuse before you write

Search in this order before you add a helper, a parser, a constant, a fixture or a
mechanism. Use the first match, and write only the adapter.

1. The file and the crate or package, tests included.
2. The shared libraries of the workspace. Search for the type it takes and the verb it does.
3. The dependencies in `Cargo.toml` or `package.json`. Read the documentation of each type
   that fits. Caching, coalescing, load balancing, retries and rate limits are usually there:
   `moka::future::Cache::get_with` runs one initializer for concurrent calls with one key.
4. A maintained library that the repository does not have yet. Add it only if it costs less
   than the code it replaces. A parser of command lines is too much for two variables.

- If you hand-roll a mechanism, the PR body names the library you considered and why it does
  not fit.
- If you need a second copy of some lines, extract the helper in the same change.
- In Rust, use `anyhow` for an error that no caller matches on.

## Decide what each failure does

- **A setting that is set but invalid stops startup.** Only an unset one takes the default.
- **One bad item never stops its batch.** The other items finish, and only the failed item
  goes back to the queue.
- **Retry only what a retry can fix.** A permanent failure goes to the dead-letter queue or
  is logged and skipped. Every retry has a backoff.
- **"Not found" is an answer.** Return it as a value that differs from a failed call.
- **A call can succeed and still carry a failure.** Check `response.ok`, `FailedEntryCount`
  and their equivalents.
- **A value from outside never reaches `unwrap`, `expect` or an index.** Return the error.
- **Every fan-out has a limit**, sized to the quota of the service it calls.

## Trace a message to its reader

Do this before you add, reroute or reshape a queue message, an event, a table item or an API
field:

1. Read the code that parses it in every consumer. Test with the consumer's own type.
2. Name what deploys first, and what happens to a message sent between the two deploys.
3. Check each account and environment that runs the code. A resource can be absent there, and
   another path can already deliver the same message.

## Name for the use site

Read each name you add at a line that uses it, away from its declaration.

- Use full nouns with the unit or qualifier last (`heartbeat_age_ms`, `latency_ms_max`).
- Name a function by its verb: `truncate_for_log`, not `log_prefix`.
- If a nearby name is close to it, put the difference in the name.
- If a change alters what an item does, rename the item in the same change.

## Write tests that can fail

- **Read the existing tests first.** Extend one that covers the behaviour, and delete a test
  that yours makes redundant. One behaviour has one test.
- **See it fail.** Break the line under test, run the test, then restore the line.
- **Drive the production path**, with its own types and entry point. A test that repeats a
  literal from the code or the configuration checks nothing.
- **Compare the whole value** with a snapshot or a deep equal, not field by field.
- **Cover the other side** of each branch or boundary that the change adds, failures included.

## Run what the change invalidates before you push

A check that fails in CI costs a second push. In nest:

| You changed | Run |
| --- | --- |
| Any file | `nix fmt`, which runs the hooks over the branch's diff |
| `yarn.lock` | `update-yarn-cache`, and commit the hash it writes |
| A TypeScript export, file or dependency | `yarn knip -c ./knip.ts --exclude unlisted` |
| A field of a shared Rust type | `cargo check --all-targets` on each dependent crate |
| A query plan or a serialized shape | The tests of each dependent crate, with `UPDATE_EXPECT=1`. Read the snapshot diff. |
