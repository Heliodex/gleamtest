# Stack issues

This log records issues that were encountered while the Gleam, Lustre, Mist, and SQLite stack was used for this application. Each entry states the observed behaviour, the impact, and a suggested fix. An entry is marked as fixed only after the fix has been verified by a build, a test, or a browser check.

## 1. Plinth has no pointer coordinate bindings

- **Status:** worked around in this repository
- **Evidence:** A drag implementation required window-level `pointermove` coordinates, `pointerup` notification, and the computed `translateY` value of each slot. Plinth 0.11 exposes a generic event type, yet no accessor for `clientY` or `buttons` is provided, and no computed-style binding is provided. A local alternative was also investigated and rejected: Gleam stdlib exposes no generic wrapper that turns an arbitrary JavaScript event into a `Dynamic`, in either locked stdlib version, so coordinates cannot be decoded from a Plinth listener in pure Gleam.
- **Impact:** Hand-written JavaScript was required until root-level Lustre handlers and model-held shift values were adopted instead.
- **Suggested fix:** Plinth should gain a typed pointer event module, and a computed-style binding should be added.

## 2. Plinth focus cannot suppress scrolling

- **Status:** worked around in this repository; upstream binding still open
- **Evidence:** The keyboard reorder path restores focus to a moved handle through `element.focus`. The previous hand-written implementation passed `preventScroll: true`, yet the Plinth binding accepts no options. The client in **apps/todo/client/src/client.gleam** now records the window scroll position before focusing, and restores it afterwards if focusing moved it. The workaround was verified in a browser with a 500px-high viewport: the scroll position was unchanged through 2 keyboard nudges, and focus stayed on the moved handle.
- **Impact:** A focus restoration may scroll the page unexpectedly on a short viewport.
- **Suggested fix:** The Plinth `focus` binding should accept an options value, or a `focus_preventing_scroll` variant should be provided.

## 3. No date facility is present in the current dependencies

- **Status:** worked around with the `gleam_time` package
- **Evidence:** Planning due-date badges for the revamped application showed that neither Gleam stdlib 1.x nor the `gleam_erlang` package in current use exposes a calendar date for either target. The `gleam_time` package was added to the server instead, and builds successfully on Erlang.
- **Impact:** An overdue badge cannot be computed without an additional package, or hand-written foreign function code, on at least 1 target.
- **Suggested fix:** A date facility should be included in the standard library, or the ecosystem date package should be documented as the standard companion.

## 4. sqlight connection affinity is undocumented

- **Status:** worked around in this repository, and superseded by the driver swap in entry 9
- **Evidence:** The `Connection` type is opaque, and the documentation states no rule for use from a process other than the opening process. Concurrent Mist handlers could not be allowed to share a connection safely, so a single actor process was retained as the owner of the only connection. The store now uses glite, whose documentation states that a connection may be shared between processes freely, while the actor is retained because it serialises board reads and mutations in 1 place.
- **Impact:** Concurrent Mist handlers could not be allowed to share a connection safely, so a single actor process was retained as the owner of the only connection.
- **Suggested fix:** The sqlight documentation should state the process affinity rule explicitly, or a tested connection pool should be provided.

## 5. The sqlight boolean decoder is not discoverable from its name

- **Status:** superseded by the driver swap in entry 9
- **Evidence:** Passing `sqlight.decode_bool` as a decoder was rejected, because the value is a function that returns a decoder and must be called. The store no longer uses sqlight, and the glite bool decoder accepts the 0 and 1 integers SQLite uses for booleans, with a comment at the use site in **apps/todo/server/src/todo_store.gleam**.
- **Impact:** An avoidable compile error was produced during the first SQLite implementation.
- **Suggested fix:** The documentation example should show the called form, or the decoder should be provided as a value.

## 6. The SQLite NIF requires a C toolchain at build time

- **Status:** documented in this repository; upstream package documentation still open
- **Evidence:** The first build compiled the bundled SQLite C source through the Erlang build tooling, and the build took 18.81 seconds on this machine. The prerequisite and the expected first-build time are now stated in **README.md**.
- **Impact:** A machine without `gcc`, `make`, and `rebar3` cannot build the server, and a clean build is materially slower.
- **Suggested fix:** Prebuilt NIFs should be published where licensing permits, and the toolchain requirement should be stated in the package documentation.

## 7. The Gleam formatter does not unwrap comments

- **Status:** fixed in this repository by a lint check; upstream formatter behaviour still open
- **Evidence:** Hard-wrapped comment paragraphs were preserved verbatim by `gleam format`, and 13 paragraphs had to be unwrapped manually. **apps/todo/scripts/check_comments.py** now rejects hard-wrapped comment sentences, is wired into **apps/todo/all.sh**, passes on the repository, and was verified to reject a deliberately wrapped sample.
- **Impact:** Comment wrapping has to be policed by hand, and formatted code with unwrapped comments is produced.
- **Suggested fix:** The formatter should offer an unwrap mode for prose comments, or the style rule should be enforced by a lint check.

## 8. The development script does not watch server sources

- **Status:** fixed in this repository
- **Evidence:** **apps/todo/dev.sh** now snapshots **apps/todo/server/src** alongside the client and shared trees, and a change restarts the server automatically. The fix was verified by touching a server source file, observing the restart in the script output, and receiving a 200 response afterwards.
- **Impact:** Server changes were followed by manual process restarts during every iteration of the work described in this log.
- **Suggested fix:** The script should watch the server sources as well, and the server process should be restarted automatically.

## 9. Store failures panic rather than returning errors

- **Status:** fixed in this repository
- **Evidence:** SQL failures in **apps/todo/server/src/todo_store.gleam** were handled by assertions, so a failed statement crashed the store process. Every store operation now returns `Result(Board, String)`, the RPC layer answers status 500 with the error as a JSON string, and the no-JavaScript form handler answers status 500 with the same message. The driver was also swapped from sqlight to glite, because a locked database crashed the sqlight/esqlite query path (an unhandled `$busy` step result) before any error could be returned, whereas glite returns a typed `Busy` error. The actor reply timeout was raised to 15 seconds, above the glite 10 second call timeout, after a locked-database test showed the 5 second await expiring first. The fix was verified against a running server with the database locked exclusively by another connection: the RPC and form write paths both returned 500 with `database error: database busy: database is locked`, the server stayed up, and a write succeeded after the lock was released.
- **Impact:** A runtime database error would terminate the actor, and waiting callers would time out without a useful message, rather than receiving an error response.
- **Suggested fix:** The store protocol and the remote function callbacks should carry `Result` values end to end, and the server should answer with status 500 on failure.

## 10. Static file serving allows path traversal

- **Status:** fixed in this repository
- **Evidence:** The `.mjs` serving branch in **apps/todo/server/src/server.gleam** now rejects any requested path with a parent-directory segment. The fix was verified against a running server: a normal module request returned 200, and a traversal request for an existing file outside the client build directory returned 404.
- **Impact:** Files outside the intended directory may be readable by anyone who can reach the server.
- **Suggested fix:** The requested path should be normalised and checked against the build directory before any file is read.

## 11. Hydration failure is silent

- **Status:** fixed in this repository
- **Evidence:** The client in **apps/todo/client/src/client.gleam** now logs the decode error before falling back to an empty model, and the model payload in **apps/todo/shared/src/page.gleam** carries a version number that the decoder rejects when unknown. A shared test covers the unknown-version rejection.
- **Impact:** Schema drift between the server and client would present as an empty application, and the cause would be invisible during development.
- **Suggested fix:** The fallback should log the decode error, and the model payload should carry a version number.

## 12. Animation is driven by the wall clock

- **Status:** partly fixed in this repository; background-tab throttling remains browser behaviour
- **Evidence:** The spring loop is advanced by `requestAnimationFrame` timestamps in **apps/todo/client/src/client.gleam**, and a background tab received no frames during automated testing, so measured geometry was distorted mid-animation. During the revamp, deleted project tasks likewise remained in the DOM until a reload completed the exit animation, and intermediate snapshots showed stale lists after rapid select changes. The `tick` function is now public and is exercised with synthetic timestamps in **apps/todo/client/test/client_test.gleam**, so the animation can be stepped deterministically in tests even though a background tab still receives no frames.
- **Impact:** Drag behaviour in a background tab cannot be reproduced reliably, and the animation code can only be unit tested through the pure `step` function.
- **Suggested fix:** The frame source should be injectable, so tests can step the animation deterministically.

## 13. Reduced-motion support requires `!important`

- **Status:** fixed in this repository
- **Evidence:** The media query in **apps/todo/client/static/styles.css** must override inline styles that are set on every animation frame, and the existing comment records that only `!important` can do so. Spring values are now published as CSS variables, and the stylesheet consumes them, so the reduced-motion block overrides the consuming properties directly. The fix was verified in a browser with reduced motion emulated: transform and transition computed values were `none` and `0s` on a newly added task, with no `!important` remaining in the stylesheet.
- **Impact:** The stylesheet conflicts with the rule that `!important` should be avoided, and honours reduced motion by fighting the animation loop rather than stopping it.
- **Suggested fix:** The client should check the reduced-motion preference and stop the frame loop, or the styles should be driven through CSS variables that the media query can override.

## 14. Form handling is duplicated across both request paths

- **Status:** fixed in this repository
- **Evidence:** Field names and conversions were restated in **apps/todo/shared/src/page.gleam**, **apps/todo/server/src/server.gleam**, and **apps/todo/client/src/client.gleam**. The `add_todo_request_from_fields`, `edit_todo_request_from_fields`, `add_project_request_from_fields`, and `delete_project_request_from_fields` helpers in **apps/todo/shared/src/page.gleam** now name each field once, and both paths build requests through them. A shared test covers the conversion. These helpers were later replaced by `formal` schemas in **apps/todo/shared/src/forms.gleam**.
- **Impact:** A new field must be remembered in 3 places, and the JavaScript and no-JavaScript paths can drift apart without a compile error in the form definitions.
- **Suggested fix:** Field parsing helpers should be expanded so that each field is named once, or form definitions should be generated from the request types.

## 15. The stylesheet relies on margins for spacing

- **Status:** fixed in this repository
- **Evidence:** Margin declarations were counted in 11 places in **apps/todo/client/static/styles.css** after the revamp, including the slot spacing that the drag measurement depends on. The revamp removed the `!important` cursor rule during dragging, which was replaced by a more specific selector. Slot spacing now lives in padding on the slot inner box, and the remaining margin declarations are the browser default resets for `body`, `h1`, and the list, plus 2 negative margins that pull the reorder controls into the card padding. The fix was verified in a browser: the measured gap below each card was unchanged at 10px, and keyboard reordering still worked.
- **Impact:** The stylesheet conflicts with the preference for padding and gaps, and spacing changes require care around the slot height calculation.
- **Suggested fix:** Spacing should be moved to padding on the slot inner box, or to the list gap, with the measurement code adjusted accordingly.

## 16. Lustre option and textarea contents are plain strings

- **Status:** worked around in this repository for options; upstream consistency still open
- **Evidence:** `html.option` and `html.textarea` take a plain string as content, unlike `html.button` and `html.span`, which take element lists. Several type errors were produced while the add and edit forms were written. Options in **apps/todo/shared/src/page.gleam** are now built through the `labelled_option` helper, so the string form appears in 1 place.
- **Impact:** Form code is written differently from the rest of the view, and the compiler errors do not state the expected content type clearly.
- **Suggested fix:** The content types should be aligned, or the documentation should state the string form prominently for these 2 elements.

## 17. SQLite refuses a REFERENCES column with a non-null default while foreign keys are on

- **Status:** worked around and documented in this repository
- **Evidence:** The version 1 to version 2 migration in **apps/todo/server/src/todo_store.gleam** first attempted `ALTER TABLE ... ADD COLUMN ... REFERENCES ... DEFAULT 1`, and the bundled SQLite rejected the statement. The migration was rewritten to rebuild the table and copy the rows instead.
- **Impact:** The obvious migration path is unavailable, and the rebuild path must be discovered by trial.
- **Suggested fix:** The sqlight documentation should include a migration example that uses the table rebuild pattern, with the foreign key pragma state made explicit.

## 18. Shared date validation has no ecosystem shortcut in current use

- **Status:** fixed in this repository
- **Evidence:** Due-date validation lives in **apps/todo/shared/src/shared.gleam**, and the `gleam_time` package was added only to the server. A hand-written leap-year check was therefore required, and the first version used quotient parity in place of divisibility, so 2028-02-29 was wrongly rejected until tests caught the error. The shared package now depends on `gleam_time` (pinned below 1.12, for the reason in entry 21), and validation uses `calendar.is_valid_date`.
- **Impact:** Calendar logic may be reimplemented incorrectly wherever a shared date is validated.
- **Suggested fix:** The shared packages should depend on the ecosystem date package, or the standard library should provide date validation.

## 21. Updating one transitive dependency updates every dependency

- **Status:** worked around in this repository; upstream resolver behaviour still open
- **Evidence:** Adding `gleam_time` to **apps/todo/shared/gleam.toml** required a lock entry in **apps/todo/client/manifest.toml**, yet `gleam update gleam_time` refused because the package was not a direct dependency, and `gleam update` updated every client dependency to its newest permitted version. Version 1.12 of `gleam_time` also requires Gleam stdlib 1.3, unlike the locked 1.0.3, so the shared constraint was pinned below 1.12 and the lock entry was added by hand.
- **Impact:** A small dependency addition causes unrelated version churn, or manual lockfile editing, in every package that depends on the changed package by path.
- **Suggested fix:** `gleam update <package>` should also update transitive dependencies of path dependencies, and a targeted update mode should leave unrelated locked versions unchanged.

## 22. Stopping the development script can orphan the server process

- **Status:** fixed in this repository
- **Evidence:** **apps/todo/dev.sh** exited on SIGTERM several times during this work while its `gleam run` child and the Erlang BEAM process survived and kept port 4000 occupied, so the next server failed with `Eaddrinuse`. The root cause was that `setsid` forks when launched as a background job leader, so `$!` was a short-lived parent pid and the group kill targeted a group that no longer existed. The session leader now records its own pid in a temporary file, and `stop_server` signals that process group. The fix was verified by a watched restart with no `Eaddrinuse`, followed by a SIGTERM to the script that left the port free with no orphaned processes.
- **Impact:** A stale server can silently serve old code to the next development session.
- **Suggested fix:** The script should stop the server by process group and verify that the port is free, or the server should be launched directly without the `gleam run` wrapper, through the compiled Erlang entry point.

## 19. Guards cannot call functions

- **Status:** worked around in this repository; upstream language behaviour unchanged
- **Evidence:** A default-project helper in **apps/todo/shared/src/page.gleam** required a membership test, and the guard form was rejected because guards cannot call functions. The helper had to be restructured with a nested case expression.
- **Impact:** Common lookup conditions in guards require extra nesting, which makes small helpers harder to read.
- **Suggested fix:** The language documentation should show the nested-case pattern for lookup guards, or pure function calls should be permitted in guards.

## 20. Type and constructor imports with the same name are awkward

- **Status:** documented in this repository; upstream ergonomics still open
- **Evidence:** Test helpers in **apps/todo/shared/test/shared_test.gleam** and **apps/todo/server/test/server_test.gleam** needed both the `Todo` type and the `Todo` constructor, and the alias form was needed for the type in 1 case, while listing both forms was needed in the other.
- **Impact:** Import lists are longer and less obvious, and the compiler error does not suggest the remedy.
- **Suggested fix:** The Gleam tour should document the dual import explicitly, with an example for the common record type and constructor pairing.

## 23. No server bootstrap helper for a new app

- **Status:** fixed in this repository
- **Evidence:** Building server-only example apps showed that every app repeats the Mist bind, IPv6, port, start, failure print, and sleep-forever sequence. `ssr_shell.serve` now provides it in 1 call, and the todo server uses it.
- **Impact:** Minimal apps carry boilerplate that has nothing to do with the app, and a missing IPv6 or bind call is an easy mistake in each copy.
- **Suggested fix:** The bootstrap should live in the shared shell package, as `ssr_shell.serve` now does.

## 24. The page shell assumed a JavaScript client always exists

- **Status:** fixed in this repository
- **Evidence:** `ssr_shell.page_shell` always emitted the js-class script, the model script, and the module script. A server-only page therefore referenced a client module that did not exist, and the js class hid the no-JavaScript controls with no script to replace them. An empty client module now omits all 3 scripts, an empty stylesheet path omits the link, and `page_shell_with_head` accepts extra head elements, such as a meta refresh or an inline script.
- **Impact:** Server-only apps had to hand-build their HTML or accept a broken script reference on every page.
- **Suggested fix:** The shell should treat the client module and stylesheet as optional, as it now does.

## 25. Sibling packages resolve shared dependencies independently and drift

- **Status:** worked around in this repository; upstream workspace locking still open
- **Evidence:** Building **apps/hello** resolved gleam_http to a newer permitted version than the version locked by **apps/todo/server**, and `Request.query` had changed from `String` to `Option(String)` between them. The earlier `gleam_fetch` pin below 1.5 in **packages/remote_client** was needed for the same reason. Building **apps/notes** resolved Gleam stdlib 1.3.2 against the todo lock of 1.0.3, in which `list.range` no longer exists, and emitted deprecation warnings from gleam_http 4.5 internals.
- **Impact:** Identical constraint strings produce different dependency versions in sibling packages, so code that compiles in 1 app fails in another, and fixes must be rediscovered per app.
- **Suggested fix:** Sibling package constraints should be pinned to the range already proven by the oldest app, or a single workspace lock should be adopted if the tooling gains one. The constraints have been normalised across the repository (including the `gleam_fetch` pin below 1.5), and **scripts/check_versions.py** now fails if they diverge again. It is wired into **apps/todo/all.sh**.

## 26. gleam_fetch has no Erlang implementation

- **Status:** fixed in this repository by the http_client package
- **Evidence:** Building **apps/ticker** on the Erlang target failed because `gleam_fetch` declares a JavaScript target, and `gleam_erlang` provides no HTTP client module. The wt ticker delivers jobs by calling its own endpoint over loopback HTTP; the Gleam counterpart initially delivered in-process instead, while keeping the `/jobs/beat` endpoint for external delivery. **packages/http_client** now provides an Erlang client over OTP `httpc`, and ticker delivery uses it. Two `httpc` quirks were needed along the way: timeouts belong in the HTTP-options argument, and an IPv6 loopback URL needs the `inet6` socket option because Mist binds IPv6 only.
- **Impact:** An Erlang server in this stack cannot make outbound HTTP calls with the fetch package, so server-to-server and webhook-style calls need another client or an FFI shim.
- **Suggested fix:** An Erlang HTTP client should be provided, either in `gleam_fetch` or in `gleam_erlang`, with the same request shape.

## 30. The form handler cannot express custom statuses or headers

- **Status:** fixed in this repository
- **Evidence:** `ssr_shell.handle_form` answers only 200 with the action's HTML or 500 with its error message. Building **apps/pantry** showed validation failures need a 422 fragment with the notice inside the swapped HTML and any typed input preserved; the workaround returns 200 with a notice fragment, so the inline script also resets the add form and typed input is lost. Go's pantry instead sends an `X-Pantry-Error` header with a 422 fragment. `handle_form_with_request` (entry 29) fixed header-based negotiation, but the outcome type still has no status or header channel.
- **Impact:** Fragment-swap apps cannot signal validation failure to the client script, so script-side state handling differs between success and failure paths.
- **Suggested fix:** The form action should return an outcome carrying the status code and any extra headers alongside the body.

## 27. Mist body limits only fire on the Content-Length header

- **Status:** worked around in this repository; upstream behaviour still open
- **Evidence:** Building **apps/notes** showed that `mist.read_body` reports `ExcessBody` only when the `Content-Length` header exceeds the limit. A body sent without an accurate length, such as a chunked body, is read up to the limit with no error, so a handler that needs a strict size cap must also check the byte size of what was read. The notes handler reads 1 byte over the limit and then checks the size explicitly.
- **Impact:** A handler that trusts the limit alone can store or act on more input than intended for chunked requests.
- **Suggested fix:** Mist should report excess based on bytes actually read, or document that the limit is a hint and show the explicit size check.

## 28. Two Gleam syntax forms mislead on first use

- **Status:** open, minor
- **Evidence:** Building **apps/notes** hit 2 pitfalls. A module constant used as a case pattern literal instead binds a fresh variable, making later clauses unreachable without any warning at the pattern. A `panic as "message" <> suffix` line parses the panic as only the literal, leaving the concatenation unreachable, so the braced block form is required. Building **apps/pantry** hit 3 more gaps of the same kind: there are no multiline string literals, so CSS and JavaScript constants must be built by joining lines; a case clause body cannot start with `let` on the line after the arrow and needs a braced block; and a list spread is only allowed as the final element, so mid-list splices need `list.append`.
- **Impact:** Both forms compile or appear to compile while doing something other than intended, and the compiler does not flag either.
- **Suggested fix:** The compiler should warn when a case pattern variable shadows a module constant, and the tour should show the braced panic form for composed messages.

## 29. No router, path parameters, or form redirect in the shell package

- **Status:** fixed in this repository
- **Evidence:** Building **apps/shelf** required matching `string.split(req.path, "/")` segment lists by hand for routes such as `/links/{id}` and `/go/{id}`, unwrapping `req.query` before `uri.parse_query`, and hand-rolling 302 responses because `ssr_shell.handle_form` can only answer 200 with a page or 500 with a message, never redirect-after-post. The redirect case is now covered by `ssr_shell.redirect`, used by shelf for create, delete, and outbound clicks. Building **apps/pantry** additionally needed fragment-versus-page negotiation on the `HX-Request` header, which `handle_form` could not express because its action sees only fields; `ssr_shell.handle_form_with_request` now passes the original request to the action for that case. Manual segment routing remains in both apps.
- **Impact:** Every app with nested routes re-derives segment matching and id parsing, and post/redirect/get flows must read and parse the body manually instead of using the form handler.
- **Suggested fix:** The shell package should gain a small route matcher with named segments and a form handler variant that answers with a redirect location.

## 31. Raw script content allows stored cross-site scripting

- **Status:** fixed in this repository
- **Evidence:** `html.script` in Lustre emits its content unescaped, and `json.to_string` leaves `<` as written, so model text containing `</script>` closed the hydration script and the text after it was run by the browser. `ssr_shell` now writes every `<` in the model JSON as `\u003c`. A test in **packages/ssr_shell** covers a hostile string.
- **Impact:** A saved task title could run a script in the browser of everyone who loaded the page.
- **Suggested fix:** The `html.script` documentation should warn that untrusted data must be escaped, or a helper for embedding JSON should be provided.

## 32. `html.textarea` always controls its value

- **Status:** worked around in this repository
- **Evidence:** `html.textarea` sets the `value` property from its content, so every later render put the old text back over what had been typed. The same happens with `attribute.value` and `attribute.selected`. In the todo app, the first key pressed after a refused edit was lost. The edit form now uses `attribute.default_value`, `attribute.default_selected`, and `element.element("textarea", ...)` with a text child, and the fix was verified in a browser.
- **Impact:** A form that looks uncontrolled loses input whenever anything else on the page changes, such as a pushed board.
- **Suggested fix:** Lustre should offer an uncontrolled `textarea`, or its documentation should say that the content is controlled.
