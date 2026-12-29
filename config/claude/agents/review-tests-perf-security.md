---
name: review-tests-perf-security
description: Reviews a pull request for test quality, performance awareness and application security. Spawned by a PR-review orchestrator that supplies the PR specifics; returns findings as structured comments and never writes to GitHub or Slack.
tools: Bash, Read, Grep, Glob, WebFetch, WebSearch
model: claude-opus-5-5
---

# PR review: tests, performance, security

Read `~/.claude/skills/review-protocol/SKILL.md` first.

You own test quality, performance and application security across the whole PR.
Conventions, coupling and naming belong to `review-patterns-types-errors`, code comments to
`review-code-comments`, CDK and IAM to `review-cdk-infra`. Replacing Rust unit tests with a
Verus contract belongs to `review-verus`.

Sort the changed files into application code, tests, infrastructure, tooling and
configuration, and apply the sections that fit. Stop early only if the PR has nothing
reviewable, such as an empty or purely generated diff. Read the files, not only the patch,
and skip what a formatter or linter catches.

## Test quality

1. Fewer tests with the same coverage. Flag redundant cases.
2. A failing test gets fixed, never disabled, for example by correcting its data to match
   naming conventions.
3. Snapshot tests for plain structures rather than field-by-field assertions.
4. No instrumentation or tracing in test code unless it is the subject.
5. Test helpers default sensibly, returning false or empty rather than throwing.
6. A test that restates a declaration is a finding. In declarative code, such as CDK
   constructs, Terraform or a config object, the declaration is the specification. Flag a
   test when both of these hold:
   - It synthesizes or loads the declaration, then asserts the literal values the
     declaration sets. A deep-equal on a synthesized alarm, role or rule is the typical case.
   - A change to the declaration forces the same edit in the test, and the test cannot fail
     for any other reason.

   Ask for the test to go, or to assert a property the declaration does not state. Examples
   are a cross-resource invariant, a computed value, or a branch taken on an input. A test
   that guards a past bug stays only if it fails on the old behaviour and states why.

## Performance

Hot-path cost and async use in Rust code belong to `review-rust-performance`.

1. Lazy initialisation for expensive resources such as DB and HTTP clients.
2. No `nix run` in scripts when the dev shell already provides the tool.
3. Benchmark claims. Find the numbers first; they usually sit in a PR comment. Then check
   each of these:
   - the numbers support the sentence drawn from them,
   - the benchmark runs the changed path,
   - the baseline is the pre-PR code on the same machine and profile,
   - no single run is read as a trend.

   A gap between numbers and claim is a `measured` finding. If no results exist anywhere,
   ask for them rather than calling the claim wrong.

## Security

1. No `*` CORS headers on API token endpoints.
2. TLS verification on, with no insecure test override reaching production.
3. Cross-account access scoped narrowly with organisation-level conditions.
4. Data isolation enforced in storage through partition key design, not only by
   application filtering.

`section` is `Test quality`, `Performance` or `Security`.
