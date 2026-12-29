---
name: ui-property-test
description: Explore a signed-in web app with Bombadil, which performs random actions and checks properties after each one. Use to find crashes and broken states a scripted test does not reach, on a local dev server or staging.
---

# Property-based testing of a web UI

Bombadil clicks, types and scrolls at random, and checks every property after each action.
A violation comes with a trace that replays it.

## Safety

The app is live and other people see its data.

- Sign in only with a **read-only** key, as the next section describes. Staging then refuses
  every mutation. Never explore with a key that can write.
- Explore staging or a local server only. Never explore production.
- Do not add an action that uploads a file.
- A trace holds screenshots of the app and can hold the key. Never upload or commit one.

## Assume a staging user

The run acts as a real staging user and sees what that user sees.
`agent-staging-token <company> <user>` assumes the user and prints a read-only key.
`<company>` is the id of the user pool, and `<user>` is the user name in it.

- The key lives for one hour. Mint one for each run, as the command below does.
- The command exists only in the agent fleet. If it is missing, stop and say so.
- Never use `fbctl user assume` in its place. It does not request a read-only key.

## Serve the change

For nest, one command serves `ui-app` from a checkout against the staging backend:

```bash
agent-staging-ui <checkout>
```

It prints the URL when the server answers and reaches staging. The first start takes minutes,
so give the call a 600000 ms timeout. A second caller gets the running server. On failure it
prints the end of the server's log.

## Explore a route

```bash
UI_TOKEN="$(agent-staging-token <company> <user>)" \
  ~/.claude/skills/ui-property-test/scripts/explore.sh \
  <origin> <route> <spec.ts> <trace file> --time-limit 60s --exit-on-violation
```

| Exit | Meaning |
| --- | --- |
| `0` | Every property held for the whole time limit. |
| `2` | A property was violated. The log names it, with the actions that led there. |
| other | The run failed. It says nothing about the app. |

The script uses one browser session, so explore one route at a time.

## Write the spec

`specs/ui-app.ts` holds what is true on every nest screen: no uncaught error, no lasting
blank page, no lost session. Its actions avoid the controls that sign out.

A property of the change goes in a file of its own that builds on it:

```ts
export * from "<absolute path to>/ui-property-test/specs/ui-app.ts";
import { always, extract } from "@antithesishq/bombadil";

const total = extract((state) => Number(state.document.querySelector("[data-testid=total]")?.textContent ?? 0));
const rows = extract((state) => state.document.querySelectorAll("[data-testid=row]").length);
export const totalMatchesRows = always(() => total.current === rows.current);
```

- State what must hold in every state, such as "the total equals the number of rows". Do not
  script a path. That is an end-to-end test.
- An `extract` callback runs in the browser. It cannot use a variable from outside itself.
- Allow for loading with `eventually(...).within(n, "seconds")`.

## Judge a violation

1. **Replay it** with the same arguments, a new trace file and `--reproduce <trace>` in place
   of the time limit. If the replay exits `0`, the violation is not reproducible.
2. **Replay the same trace on the baseline**, such as staging. If the baseline also exits
   `2` for the same property, the bug is older than the change.
3. **Read the state.** `bombadil trace <trace> --json --state <n>..` prints the states, and
   `--screenshots <dir>` writes their images.
