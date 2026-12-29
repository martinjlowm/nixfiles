// What holds on every screen of nest's ui-app, and the actions that explore it.
// A spec for one change re-exports this file and adds its own properties.

import { always, eventually, extract, now } from "@antithesishq/bombadil";
import { clicks as anyClick } from "@antithesishq/bombadil/browser/defaults/actions";

export { back, hovers, inputs, scroll, waitOnce } from "@antithesishq/bombadil/browser/defaults/actions";

// Each of these drops the session, and every later state is then a sign-in page.
const ENDS_SESSION = /log ?out|sign ?out|drop session|assumed|\/auth\//i;

export const clicks = anyClick.filter((action) => !ENDS_SESSION.test(JSON.stringify(action)));


// The sign-in key is read-only, so staging refuses every mutation a click sends.
// That refusal comes from the test setup and not from the change.
const appErrors = extract((state) =>
  state.errors.uncaughtExceptions
    .map((error) => `${error.text}\n${error.remote_object?.description ?? ""}`)
    .filter((text) => !/read-only token cannot run/i.test(text)),
);
export const noUncaughtErrors = always(() => appErrors.current.length === 0);

const isRendered = extract((state) => (state.document.querySelector("#__next")?.childElementCount ?? 0) > 0);
export const neverStaysBlank = always(
  now(() => !isRendered.current).implies(eventually(() => isRendered.current).within(20, "seconds")),
);

const path = extract((state) => state.window.location.pathname);
export const staysSignedIn = always(() => !path.current.startsWith("/auth/"));
