# Stack issues

This log records issues that were encountered while the Gleam, Lustre, Mist, and SQLite stack was used for this application. Each entry states the observed behaviour, the impact, and a suggested fix. An entry is marked as fixed only after the fix has been verified by a build, a test, or a browser check.

## 1. Plinth has no pointer coordinate bindings

- **Status:** worked around in this repository
- **Evidence:** A drag implementation required window-level `pointermove` coordinates, `pointerup` notification, and the computed `translateY` value of each slot. Plinth 0.11 exposes a generic event type, yet no accessor for `clientY` or `buttons` is provided, and no computed-style binding is provided.
- **Impact:** Hand-written JavaScript was required until root-level Lustre handlers and model-held shift values were adopted instead.
- **Suggested fix:** Plinth should gain a typed pointer event module, and a computed-style binding should be added.

## 2. Plinth focus cannot suppress scrolling

- **Status:** open
- **Evidence:** The keyboard reorder path restores focus to a moved handle through `element.focus`. The previous hand-written implementation passed `preventScroll: true`, yet the Plinth binding accepts no options.
- **Impact:** A focus restoration may scroll the page unexpectedly on a short viewport.
- **Suggested fix:** The Plinth `focus` binding should accept an options value, or a `focus_preventing_scroll` variant should be provided.

## 3. No date facility is present in the current dependencies

- **Status:** worked around with the `gleam_time` package
- **Evidence:** Planning due-date badges for the revamped application showed that neither Gleam stdlib 1.x nor the `gleam_erlang` package in current use exposes a calendar date for either target. The `gleam_time` package was added to the server instead, and builds successfully on Erlang.
- **Impact:** An overdue badge cannot be computed without an additional package, or hand-written foreign function code, on at least 1 target.
- **Suggested fix:** A date facility should be included in the standard library, or the ecosystem date package should be documented as the standard companion.

## 4. sqlight connection affinity is undocumented

- **Status:** worked around in this repository
- **Evidence:** The `Connection` type is opaque, and the documentation states no rule for use from a process other than the opening process.
- **Impact:** Concurrent Mist handlers could not be allowed to share a connection safely, so a single actor process was retained as the owner of the only connection.
- **Suggested fix:** The sqlight documentation should state the process affinity rule explicitly, or a tested connection pool should be provided.

## 5. The sqlight boolean decoder is not discoverable from its name

- **Status:** open, minor
- **Evidence:** Passing `sqlight.decode_bool` as a decoder was rejected, because the value is a function that returns a decoder and must be called.
- **Impact:** An avoidable compile error was produced during the first SQLite implementation.
- **Suggested fix:** The documentation example should show the called form, or the decoder should be provided as a value.

## 6. The SQLite NIF requires a C toolchain at build time

- **Status:** open
- **Evidence:** The first build compiled the bundled SQLite C source through the Erlang build tooling, and the build took 18.81 seconds on this machine.
- **Impact:** A machine without `gcc`, `make`, and `rebar3` cannot build the server, and a clean build is materially slower.
- **Suggested fix:** Prebuilt NIFs should be published where licensing permits, and the toolchain requirement should be stated in the package documentation.

## 7. The Gleam formatter does not unwrap comments

- **Status:** open
- **Evidence:** Hard-wrapped comment paragraphs were preserved verbatim by `gleam format`, and 13 paragraphs had to be unwrapped manually.
- **Impact:** Comment wrapping has to be policed by hand, and formatted code with unwrapped comments is produced.
- **Suggested fix:** The formatter should offer an unwrap mode for prose comments, or the style rule should be enforced by a lint check.

## 8. The development script does not watch server sources

- **Status:** open
- **Evidence:** The header of **dev.sh** states that changes to server sources require a manual restart, and only client and shared sources are watched.
- **Impact:** Server changes were followed by manual process restarts during every iteration of the work described in this log.
- **Suggested fix:** The script should watch the server sources as well, and the server process should be restarted automatically.

## 9. Store failures panic rather than returning errors

- **Status:** open
- **Evidence:** SQL failures in **server/src/todo_store.gleam** are handled by assertions, so a failed statement crashes the store process.
- **Impact:** A runtime database error would terminate the actor, and waiting callers would time out without a useful message, rather than receiving an error response.
- **Suggested fix:** The store protocol and the remote function callbacks should carry `Result` values end to end, and the server should answer with status 500 on failure.

## 10. Static file serving allows path traversal

- **Status:** open
- **Evidence:** A `TODO` comment at the `.mjs` serving branch in **server/src/server.gleam** records that a path with many `../` segments may escape the client build directory.
- **Impact:** Files outside the intended directory may be readable by anyone who can reach the server.
- **Suggested fix:** The requested path should be normalised and checked against the build directory before any file is read.

## 11. Hydration failure is silent

- **Status:** open
- **Evidence:** The client in **client/src/client.gleam** falls back to an empty model when the server-rendered model cannot be decoded, and no message is logged.
- **Impact:** Schema drift between the server and client would present as an empty application, and the cause would be invisible during development.
- **Suggested fix:** The fallback should log the decode error, and the model payload should carry a version number.

## 12. Animation is driven by the wall clock

- **Status:** open
- **Evidence:** The spring loop is advanced by `requestAnimationFrame` timestamps in **client/src/client.gleam**, and a background tab received no frames during automated testing, so measured geometry was distorted mid-animation.
- **Impact:** Drag behaviour in a background tab cannot be reproduced reliably, and the animation code can only be unit tested through the pure `step` function.
- **Suggested fix:** The frame source should be injectable, so tests can step the animation deterministically.

## 13. Reduced-motion support requires `!important`

- **Status:** open
- **Evidence:** The media query in **client/static/styles.css** must override inline styles that are set on every animation frame, and the existing comment records that only `!important` can do so.
- **Impact:** The stylesheet conflicts with the rule that `!important` should be avoided, and honours reduced motion by fighting the animation loop rather than stopping it.
- **Suggested fix:** The client should check the reduced-motion preference and stop the frame loop, or the styles should be driven through CSS variables that the media query can override.

## 14. Form handling is duplicated across both request paths

- **Status:** open
- **Evidence:** Field names and conversions are restated when server forms were added in **shared/src/page.gleam**, **server/src/server.gleam**, and **client/src/client.gleam**.
- **Impact:** A new field must be remembered in 3 places, and the JavaScript and no-JavaScript paths can drift apart without a compile error in the form definitions.
- **Suggested fix:** Field parsing helpers should be expanded so that each field is named once, or form definitions should be generated from the request types.

## 15. The stylesheet relies on margins for spacing

- **Status:** open
- **Evidence:** Margin declarations were counted in 14 places in **client/static/styles.css**, including the slot spacing that the drag measurement depends on.
- **Impact:** The stylesheet conflicts with the preference for padding and gaps, and spacing changes require care around the slot height calculation.
- **Suggested fix:** Spacing should be moved to padding on the slot inner box, or to the list gap, with the measurement code adjusted accordingly.
