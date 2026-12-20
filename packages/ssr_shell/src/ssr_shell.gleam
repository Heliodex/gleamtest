//// The server-rendered shell shared by Gleam apps: a full HTML page with the view rendered into `#app`, the model as JSON for hydration, and the module script that starts the client. Also provides static file serving and the no-JavaScript form handler, so an app supplies only its view, its model codec, and its routes.

import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http.{Post}
import gleam/http/request.{type Request}
import gleam/http/response.{type Response, Response as HttpResponse}
import gleam/int
import gleam/io
import gleam/json.{type Json}
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import gleam/uri
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import mist.{type Connection, type ResponseData}
import simplifile

pub fn string_response(status, body, headers) {
  HttpResponse(
    status: status,
    body: mist.Bytes(bytes_tree.from_string(body)),
    headers: headers,
  )
}

/// A 302 redirect to `location`, for redirect-after-post flows and outbound clicks.
pub fn redirect(location: String) -> Response(ResponseData) {
  string_response(302, "", [#("Location", location)])
}

pub fn load_file(filename, headers) {
  case simplifile.read(filename) {
    Ok(content) -> string_response(200, content, headers)
    Error(_) ->
      string_response(404, "File " <> filename <> " not found", headers)
  }
}

/// Bind and serve `handler` on localhost at `port`, then sleep forever. The one-line bootstrap every app would otherwise repeat.
pub fn serve(
  port: Int,
  handler: fn(Request(Connection)) -> Response(ResponseData),
) -> Nil {
  let started =
    mist.new(handler)
    |> mist.bind("localhost")
    |> mist.with_ipv6
    |> mist.port(port)
    |> mist.start
  case started {
    Error(_) -> io.println("Failed to start server")
    Ok(_) -> io.println("Listening on http://localhost:" <> int.to_string(port))
  }
  process.sleep_forever()
}

/// The page, server-rendered with Lustre: the given view is rendered into `#app` (so the page has content before – or without – any JavaScript) along with the model as JSON for the client to hydrate from, plus the module script that starts it.
pub fn page_shell(
  title: String,
  stylesheet_href: String,
  client_module: String,
  model_json: Json,
  view: Element(a),
) -> String {
  page_shell_with_head(
    title,
    stylesheet_href,
    client_module,
    model_json,
    view,
    [],
  )
}

/// Like `page_shell`, with extra elements appended to the head, such as a meta refresh or an inline style or script. An empty `client_module` omits the hydration and module scripts, for server-only pages, and an empty `stylesheet_href` omits the stylesheet link. Scripts here run before the body is parsed, so they must not look up body elements at load time.
pub fn page_shell_with_head(
  title: String,
  stylesheet_href: String,
  client_module: String,
  model_json: Json,
  view: Element(a),
  extra_head: List(Element(a)),
) -> String {
  let stylesheet = case stylesheet_href {
    "" -> []
    href -> [
      html.link([
        attribute.rel("stylesheet"),
        attribute.href(href),
      ]),
    ]
  }
  let scripts = case client_module {
    "" -> []
    module -> [
      // Runs before first paint, so JavaScript browsers never flash the no-JS controls; CSS keys off this class to show the JavaScript controls instead.
      html.script([], "document.documentElement.classList.add(\"js\")"),
      html.script(
        [attribute.type_("application/json"), attribute.id("model")],
        json.to_string(model_json),
      ),
      html.script(
        [attribute.type_("module")],
        "import { main } from \"" <> module <> "\"\n\nmain()",
      ),
    ]
  }
  let document =
    html.html([attribute.lang("en-GB")], [
      html.head([], [
        html.title([], title),
        html.meta([
          attribute.name("viewport"),
          attribute.content("width=device-width, initial-scale=1"),
        ]),
        ..list.flatten([stylesheet, extra_head, scripts])
      ]),
      html.body([], [html.div([attribute.id("app")], [view])]),
    ])

  element.to_document_string(document)
}

/// Serve a JavaScript module file from `base_dir`: the requested `.mjs` path is appended to the directory, and paths with a parent-directory segment are rejected, so the directory cannot be escaped.
pub fn serve_module(
  req: Request(Connection),
  base_dir: String,
) -> Response(ResponseData) {
  case string.ends_with(req.path, ".mjs") {
    True ->
      case list.any(string.split(req.path, "/"), fn(part) { part == ".." }) {
        True -> string_response(404, "Not found", [])
        False ->
          load_file(base_dir <> req.path, [
            #("Content-Type", "application/javascript"),
          ])
      }
    _ -> string_response(404, "Not found", [])
  }
}

/// The no-JavaScript form path: parse the posted fields, run `action`, and answer with the HTML page it returns. With JavaScript the submits are intercepted client-side and this handler is never hit. A failed action is answered with status 500 and its message.
pub fn handle_form(
  req: Request(Connection),
  action: fn(List(#(String, String))) -> Result(String, String),
) -> Response(ResponseData) {
  handle_form_with_request(req, fn(_req, fields) { action(fields) })
}

/// Like `handle_form`, but the action also receives the request, so it can negotiate on headers, such as answering a fragment to HX-Request requests and the full page otherwise.
pub fn handle_form_with_request(
  req: Request(Connection),
  action: fn(Request(Connection), List(#(String, String))) ->
    Result(String, String),
) -> Response(ResponseData) {
  handle_form_outcome_with_request(req, fn(r, fields) {
    case action(r, fields) {
      Ok(html) -> Page(html)
      Error(message) -> Failure(500, [], message)
    }
  })
}

/// What a form action answers with: a full page or a fragment (both 200 HTML), a redirect, or a failure with its own status and headers, such as a 422 fragment with an `X-Form-Error` header.
pub type FormOutcome {
  Page(html: String)
  Fragment(html: String)
  RedirectTo(location: String)
  Failure(status: Int, headers: List(#(String, String)), body: String)
}

/// Like `handle_form_with_request`, but the action returns a `FormOutcome`, so it can redirect after a post or fail with a custom status, headers, and an HTML body, such as a validation fragment.
pub fn handle_form_outcome_with_request(
  req: Request(Connection),
  action: fn(Request(Connection), List(#(String, String))) -> FormOutcome,
) -> Response(ResponseData) {
  // The action receives the original request, because reading the body rebinds it to a BitArray body.
  let original_req = req
  case req.method {
    Post ->
      case mist.read_body(req, 1_000_000) {
        Error(_) -> string_response(400, "Failed to read request body", [])
        Ok(req) ->
          case bit_array.to_string(req.body) {
            Error(_) ->
              string_response(400, "Request body is not valid UTF-8", [])
            Ok(body) -> {
              let fields = case uri.parse_query(body) {
                Ok(fields) -> fields
                Error(_) -> []
              }
              case action(original_req, fields) {
                Page(html) | Fragment(html) ->
                  string_response(200, html, [
                    #("Content-Type", "text/html; charset=utf-8"),
                  ])
                RedirectTo(location) -> redirect(location)
                Failure(status, headers, body) -> {
                  let has_content_type =
                    list.any(headers, fn(header) {
                      string.lowercase(header.0) == "content-type"
                    })
                  let final_headers = case has_content_type {
                    True -> headers
                    False ->
                      list.append(headers, [
                        #("Content-Type", "text/html; charset=utf-8"),
                      ])
                  }
                  string_response(status, body, final_headers)
                }
              }
            }
          }
      }
    _ -> string_response(405, "Method not allowed", [])
  }
}

// ROUTING ---------------------------------------------------------------------

/// A request handler, called with the path parameters captured by its route pattern, such as `[("id", "42")]`.
pub type Handler =
  fn(Request(Connection), List(#(String, String))) -> Response(ResponseData)

/// One route: a method, a path pattern with `{name}` segments, and its handler.
pub opaque type Route {
  Route(method: String, segments: List(String), handler: Handler)
}

/// Register `handler` for `method` (such as `"GET"`) at `pattern`, where a `{name}` segment captures 1 path segment as a parameter.
pub fn route(method: String, pattern: String, handler: Handler) -> Route {
  Route(
    method: string.uppercase(method),
    segments: string.split(pattern, "/"),
    handler:,
  )
}

/// Build a concrete path from a route pattern such as `"/items/{id}/adjust"` by substituting each `"{name}"` segment from `params`, so views and the route table share 1 spelling of every path. A segment with no matching param is left as written, and param values are inserted verbatim, so they must be single path segments.
pub fn fill_path(pattern: String, params: List(#(String, String))) -> String {
  pattern
  |> string.split("/")
  |> list.map(fn(segment) {
    case string.starts_with(segment, "{"), string.ends_with(segment, "}") {
      True, True -> {
        let name = string.slice(segment, 1, string.length(segment) - 2)
        field_value(params, name, segment)
      }
      _, _ -> segment
    }
  })
  |> string.join("/")
}

/// Register `handler` for `pattern` on any method.
pub fn any_route(pattern: String, handler: Handler) -> Route {
  Route(method: "*", segments: string.split(pattern, "/"), handler:)
}

/// Dispatch to the first route whose method and pattern match, or to `fallback` when none does, so RPC dispatch and static serving can run after the app routes.
pub fn dispatch(
  routes: List(Route),
  req: Request(Connection),
  fallback: fn(Request(Connection)) -> Response(ResponseData),
) -> Response(ResponseData) {
  case find_route(routes, req) {
    Ok(#(handler, params)) -> handler(req, params)
    Error(_) -> fallback(req)
  }
}

fn find_route(
  routes: List(Route),
  req: Request(Connection),
) -> Result(#(Handler, List(#(String, String))), Nil) {
  list.find_map(routes, fn(route) {
    case method_matches(route.method, req) {
      False -> Error(Nil)
      True ->
        case match_segments(route.segments, string.split(req.path, "/"), []) {
          Ok(params) -> Ok(#(route.handler, params))
          Error(_) -> Error(Nil)
        }
    }
  })
}

fn method_matches(pattern_method: String, req: Request(Connection)) -> Bool {
  pattern_method == "*"
  || pattern_method == string.uppercase(string.inspect(req.method))
}

fn match_segments(
  pattern: List(String),
  path: List(String),
  params: List(#(String, String)),
) -> Result(List(#(String, String)), Nil) {
  case pattern, path {
    [], [] -> Ok(params)
    [segment, ..rest_pattern], [actual, ..rest_path] ->
      case string.starts_with(segment, "{"), string.ends_with(segment, "}") {
        True, True ->
          case actual {
            "" -> Error(Nil)
            _ -> {
              let name = string.slice(segment, 1, string.length(segment) - 2)
              match_segments(
                rest_pattern,
                rest_path,
                list.append(params, [#(name, actual)]),
              )
            }
          }
        _, _ ->
          case segment == actual {
            True -> match_segments(rest_pattern, rest_path, params)
            False -> Error(Nil)
          }
      }
    _, _ -> Error(Nil)
  }
}

// QUERY AND FIELD HELPERS -----------------------------------------------------

/// The query parameters of a request, or an empty list when they cannot be parsed.
pub fn query_params(req: Request(Connection)) -> List(#(String, String)) {
  case uri.parse_query(option.unwrap(req.query, "")) {
    Ok(params) -> params
    Error(_) -> []
  }
}

/// Read a named value from query parameters or submitted form fields, with a fallback.
pub fn field_value(
  params: List(#(String, String)),
  name: String,
  fallback: String,
) -> String {
  result.unwrap(list.key_find(params, name), fallback)
}

/// Read a named value as an integer, with a fallback.
pub fn int_field(
  params: List(#(String, String)),
  name: String,
  fallback: Int,
) -> Int {
  case int.parse(field_value(params, name, "")) {
    Ok(value) -> value
    Error(_) -> fallback
  }
}

/// Read a named path parameter as an integer.
pub fn int_param(
  params: List(#(String, String)),
  name: String,
) -> Result(Int, Nil) {
  int.parse(field_value(params, name, ""))
}

/// Whether this request carries an `HX-Request` header, as sent by the fragment script.
pub fn wants_fragment(req: Request(Connection)) -> Bool {
  case request.get_header(req, "hx-request") {
    Ok(_) -> True
    Error(_) -> False
  }
}

// DATE AND TIME ---------------------------------------------------------------

/// The current UTC date in `YYYY-MM-DD` form.
pub fn today_string() -> String {
  let #(date, _) =
    timestamp.system_time() |> timestamp.to_calendar(calendar.utc_offset)
  string.pad_start(int.to_string(date.year), 4, "0")
  <> "-"
  <> string.pad_start(int.to_string(calendar.month_to_int(date.month)), 2, "0")
  <> "-"
  <> string.pad_start(int.to_string(date.day), 2, "0")
}

/// The current time as an RFC 3339 string in UTC.
pub fn now_rfc3339() -> String {
  timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset)
}

/// The current Unix time in seconds.
pub fn unix_seconds() -> Int {
  let #(seconds, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds()
  seconds
}

// JSON AND BODIES -------------------------------------------------------------

pub fn json_response(status: Int, body: Json) -> Response(ResponseData) {
  string_response(status, json.to_string(body), [
    #("Content-Type", "application/json; charset=utf-8"),
  ])
}

/// Why a request body could not be read as text within a byte limit.
pub type BodyError {
  BodyTooLarge
  BodyNotUtf8
  BodyUnreadable
}

/// Read a request body as UTF-8 text with a strict byte limit, checking the size actually read, because the transport limit alone only fires on a declared content length.
pub fn read_text_body(
  req: Request(Connection),
  max_bytes: Int,
) -> Result(String, BodyError) {
  case mist.read_body(req, max_bytes + 1) {
    Error(mist.ExcessBody) -> Error(BodyTooLarge)
    Error(_) -> Error(BodyUnreadable)
    Ok(req) ->
      case bit_array.byte_size(req.body) > max_bytes {
        True -> Error(BodyTooLarge)
        False ->
          case bit_array.to_string(req.body) {
            Ok(text) -> Ok(text)
            Error(_) -> Error(BodyNotUtf8)
          }
      }
  }
}

// FRAGMENT SWAP CLIENT ----------------------------------------------------------

/// The fragment-swap script: intercept submits of forms with a `data-target` attribute and typing in search forms with `data-fragment-search`, ask the server with the `HX-Request` header, and swap the answer into the target element. A GET form is requested with its fields as a query string and any other form as a POST body, matching what a native submit would send. A form whose target element is absent is left to submit natively. Error responses are swapped only when they carry an `X-Form-Error` header, and the form is reset on success when it carries `data-reset` (or the legacy `add-form` class).
pub fn fragment_js() -> String {
  string.join(
    [
      "let fragmentTimer = null;",
      "async function swapFragment(form, url, options) {",
      "  const selector = (form && form.dataset.target) || '#pantry';",
      "  const target = document.querySelector(selector);",
      "  if (!target) return;",
      "  try {",
      "    const res = await fetch(url, Object.assign({}, options || {}, {",
      "      headers: { 'HX-Request': 'true' }",
      "    }));",
      "    const isFormError = res.headers.get('x-form-error') !== null;",
      "    if (!res.ok && !isFormError) return;",
      "    target.innerHTML = await res.text();",
      "    if (form && res.ok && (form.dataset.reset !== undefined || form.classList.contains('add-form'))) form.reset();",
      "  } catch (e) {",
      "    return;",
      "  }",
      "}",
      "document.addEventListener('input', function (e) {",
      "  const form = e.target.closest ? e.target.closest('form[data-fragment-search]') : null;",
      "  if (!form || e.target.name !== 'q') return;",
      "  clearTimeout(fragmentTimer);",
      "  fragmentTimer = setTimeout(function () {",
      "    const url = form.dataset.fragmentUrl || form.action;",
      "    swapFragment(form, url + '?' + new URLSearchParams(new FormData(form)).toString());",
      "  }, 250);",
      "});",
      "document.addEventListener('submit', function (e) {",
      "  const form = e.target;",
      "  if (!form.dataset || !form.dataset.target) return;",
      "  if (!document.querySelector(form.dataset.target)) return;",
      "  if (form.dataset.confirm && !window.confirm(form.dataset.confirm)) {",
      "    e.preventDefault();",
      "    return;",
      "  }",
      "  e.preventDefault();",
      "  const params = new URLSearchParams(new FormData(form));",
      "  if (form.method.toLowerCase() === 'get') {",
      "    swapFragment(form, form.action + '?' + params.toString());",
      "  } else {",
      "    swapFragment(form, form.action, { method: 'POST', body: params });",
      "  }",
      "});",
    ],
    "\n",
  )
}

/// The `<script>` tag for the fragment-swap client, for the head extras of `page_shell_with_head`.
pub fn fragment_script_tag() -> Element(a) {
  html.script(
    [
      attribute.src("/static/fragment-swap.js"),
      attribute.attribute("defer", "defer"),
    ],
    "",
  )
}

/// Serve the fragment-swap script, for a route such as `GET /static/fragment-swap.js`.
pub fn serve_fragment_js(_req: Request(Connection)) -> Response(ResponseData) {
  string_response(200, fragment_js(), [
    #("Content-Type", "text/javascript; charset=utf-8"),
  ])
}

// STARTER STYLESHEET ------------------------------------------------------------

/// A small starter stylesheet shared by server-rendered apps: dark tokens, sane form controls and buttons, tables and lists, badges, errors, and a reduced-motion block. Apps link it as `/styles.css` and add their own rules on top.
pub fn base_css() -> String {
  string.join(
    [
      ":root { color-scheme: dark; --bg: #0b0e14; --surface: #141a26; --surface-raised: #1c2434; --border: #2a3447; --text: #e8edf7; --muted: #8e9bb3; --accent: #7aa7ff; --danger: #ff6b7a; --danger-soft: rgb(255 107 122 / 12%); --radius: 0.75rem; }",
      "* { box-sizing: border-box; }",
      "body { margin: 0; min-height: 100dvh; padding: clamp(1rem, 4vw, 3rem) 1rem; background: var(--bg); color: var(--text); font-family: ui-sans-serif, system-ui, -apple-system, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; line-height: 1.5; }",
      "main, .app { width: min(100%, 44rem); margin: 0 auto; }",
      "h1 { font-size: clamp(1.5rem, 4vw, 2rem); }",
      "input, select, textarea { padding: 0.6rem 0.85rem; border: 1px solid var(--border); border-radius: var(--radius); background: var(--surface-raised); color: var(--text); font: inherit; }",
      "input:focus-visible, select:focus-visible, textarea:focus-visible, button:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }",
      "button { padding: 0.6rem 1rem; border: 1px solid var(--border); border-radius: var(--radius); background: var(--surface-raised); color: var(--text); font: inherit; font-weight: 600; cursor: pointer; }",
      "button:hover:not(:disabled) { border-color: var(--accent); }",
      "button:disabled { opacity: 0.5; cursor: not-allowed; }",
      "table { width: 100%; border-collapse: collapse; }",
      "th, td { padding: 0.45rem 0.6rem; border-bottom: 1px solid var(--border); text-align: left; }",
      ".badge { display: inline-block; padding: 0.1rem 0.55rem; border: 1px solid var(--border); border-radius: 999px; color: var(--muted); font-size: 0.8rem; font-weight: 600; }",
      ".error { padding: 0.65rem 0.85rem; border: 1px solid rgb(255 107 122 / 35%); border-radius: var(--radius); background: var(--danger-soft); color: var(--danger); }",
      "@media (prefers-reduced-motion: reduce) { * { transition-duration: 0ms; animation-duration: 0ms; } }",
    ],
    "\n",
  )
}
