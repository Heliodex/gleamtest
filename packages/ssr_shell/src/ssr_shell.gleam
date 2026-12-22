//// The server-rendered shell shared by Gleam apps: a full HTML page with the view rendered into `#app`, the model as JSON for hydration, and the module script that starts the client. Also provides static file serving and the no-JavaScript form handler, so an app supplies only its view, its model codec, and its routes.

import gleam/bit_array
import gleam/bool
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http.{Get, Head, Options, Post}
import gleam/http/request.{type Request}
import gleam/http/response.{type Response, Response as HttpResponse}
import gleam/int
import gleam/io
import gleam/json.{type Json}
import gleam/list
import gleam/option
import gleam/otp/static_supervisor
import gleam/otp/supervision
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
import ssr_shell/signals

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

/// The body of a response, as text, or `""` for a file or a stream. Lets tests read what `respond` answered, without a socket.
pub fn body_text(response: Response(ResponseData)) -> String {
  case response.body {
    mist.Bytes(data) ->
      data
      |> bytes_tree.to_bit_array
      |> bit_array.to_string
      |> result.unwrap("")
    _ -> ""
  }
}

/// The value of a response header, matched without regard to case, or `Error(Nil)` when it is absent.
pub fn header(
  response: Response(ResponseData),
  name: String,
) -> Result(String, Nil) {
  let wanted = string.lowercase(name)
  list.find_map(response.headers, fn(pair) {
    case string.lowercase(pair.0) == wanted {
      True -> Ok(pair.1)
      False -> Error(Nil)
    }
  })
}

pub fn load_file(filename, headers) {
  case simplifile.read(filename) {
    Ok(content) -> string_response(200, content, headers)
    Error(_) ->
      string_response(404, "File " <> filename <> " not found", headers)
  }
}

/// The HTTP listener on localhost at `port`, as a child for a supervision tree. Children start in the order they are added, so a listener added last starts after the stores it serves, and stops before them on shutdown. Mist supervises its own listener, so a listener failure is contained within this child.
pub fn listener(
  port: Int,
  handler: fn(Request(Connection)) -> Response(ResponseData),
) -> supervision.ChildSpecification(static_supervisor.Supervisor) {
  mist.new(handler)
  |> mist.bind("localhost")
  |> mist.with_ipv6
  |> mist.port(port)
  |> mist.after_start(fn(bound_port, _scheme, _address) {
    io.println("Listening on http://localhost:" <> int.to_string(bound_port))
  })
  |> mist.supervised
}

/// Bind and serve `handler` on localhost at `port` until SIGINT or SIGTERM. The one-line bootstrap every app would otherwise repeat: a supervision tree of just the listener, run by `run`.
pub fn serve(
  port: Int,
  handler: fn(Request(Connection)) -> Response(ResponseData),
) -> Nil {
  run(
    static_supervisor.new(strategy: static_supervisor.OneForOne)
    |> static_supervisor.add(listener(port, handler)),
  )
}

/// Start a supervision tree and run it until SIGINT or SIGTERM, then shut it down, and return once it is down. Children stop in the reverse of the order they were added, so a listener added last stops before the stores it serves, and each store closes its connection on the way out. Use it as the whole of an app's `main`.
pub fn run(tree: static_supervisor.Builder) -> Nil {
  // Trapping exits keeps the supervisor's own exit from killing this process, so it can wait for the shutdown to finish.
  process.trap_exits(True)
  case static_supervisor.start(tree) {
    Error(_) -> io.println("Failed to start server")
    Ok(started) -> {
      signals.install(process.self())
      let signalled =
        process.new_selector()
        |> process.select_other(fn(_) { Nil })
      process.selector_receive_forever(signalled)
      io.println("Shutting down")

      let down = process.monitor(started.pid)
      signals.stop(started.pid)
      let waiting =
        process.new_selector()
        |> process.select_specific_monitor(down, fn(_) { Nil })
      let _ = process.selector_receive(waiting, 10_000)
      io.println("Stopped")
    }
  }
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
        script_json(model_json),
      ),
      html.script(
        [attribute.type_("module")],
        // An unbundled Gleam module exports `main` to be called, and a bundle starts itself and exports nothing.
        "import * as client from \"" <> module <> "\"\n\nclient.main?.()",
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

/// JSON that is safe inside a `<script>` element, whose content is not HTML-escaped. Every `<` is written as `\u003c`, so no string can close the element, and parsing gives back the same value.
fn script_json(value: Json) -> String {
  value |> json.to_string |> string.replace("<", "\\u003c")
}

/// Serve a JavaScript module file from `base_dir`: the requested `.mjs` path is appended to the directory, and paths with a parent-directory segment are rejected, so the directory cannot be escaped.
pub fn serve_module(
  req: Request(body),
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

/// What a form action answers with: a full page or a fragment (both 200 HTML), a redirect, or a failure with its own status and headers, such as a 422 fragment with an `X-Form-Error` header.
pub type FormOutcome {
  Page(html: String)
  Fragment(html: String)
  RedirectTo(location: String)
  Failure(status: Int, headers: List(#(String, String)), body: String)
}

/// The response for a form submission whose fields have been read. This is the no-JavaScript form path: the action parses the posted fields and answers with the page, fragment, redirect, or failure it produces. With JavaScript the submits are intercepted client-side and this handler is never hit. Being pure, it lets an app test each outcome with a plain request and the fields a form would post.
pub fn form_response(
  req: Request(body),
  fields: List(#(String, String)),
  action: fn(Request(body), List(#(String, String))) -> FormOutcome,
) -> Response(ResponseData) {
  case action(req, fields) {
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
          list.append(headers, [#("Content-Type", "text/html; charset=utf-8")])
      }
      string_response(status, body, final_headers)
    }
  }
}

// ROUTING ---------------------------------------------------------------------

/// A request handler, called with the request and the path parameters that its route pattern captured (such as `[#("id", "42")]`). It gets the body unread, so it can read the raw body itself, as the notes and ticker examples do.
pub type Handler(body) =
  fn(Request(body), List(#(String, String))) -> Response(ResponseData)

/// A form handler, which also gets the fields that its form body carried. The body is read and parsed before it runs, so use it for urlencoded form posts.
pub type FormHandler(body) =
  fn(Request(body), List(#(String, String)), List(#(String, String))) ->
    Response(ResponseData)

/// What a matched route runs: a plain handler, or a form handler that gets the parsed fields.
pub type Action(body) {
  Plain(Handler(body))
  Form(FormHandler(body))
}

/// One route: a method, a path pattern with `{name}` segments, and what it runs.
pub opaque type Route(body) {
  Route(method: String, segments: List(String), action: Action(body))
}

/// Register `handler` for `method` (such as `"GET"`) at `pattern`, where a `{name}` segment captures 1 path segment as a parameter.
pub fn route(
  method: String,
  pattern: String,
  handler: Handler(body),
) -> Route(body) {
  Route(
    method: string.uppercase(method),
    segments: string.split(pattern, "/"),
    action: Plain(handler),
  )
}

/// Register a form `handler` for `method` at `pattern`. Its fields are read from the body before it runs, so the body is consumed; use it for form posts, not for raw bodies.
pub fn form_route(
  method: String,
  pattern: String,
  handler: FormHandler(body),
) -> Route(body) {
  Route(
    method: string.uppercase(method),
    segments: string.split(pattern, "/"),
    action: Form(handler),
  )
}

/// Register `handler` for `pattern` on any method.
pub fn any_route(pattern: String, handler: Handler(body)) -> Route(body) {
  Route(
    method: "*",
    segments: string.split(pattern, "/"),
    action: Plain(handler),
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

// SAME ORIGIN -----------------------------------------------------------------

/// Whether a request may change state: a read, a request that a browser made from this app's own pages or address bar, or one from something that is not a browser, such as `curl`. `Sec-Fetch-Site` is used when the browser sends it, and otherwise `Origin` is compared with `Host`. Another port on the same host counts as another origin.
pub fn same_origin(req: Request(body)) -> Bool {
  case req.method {
    Get | Head | Options -> True
    _ ->
      case
        request.get_header(req, "sec-fetch-site"),
        request.get_header(req, "origin")
      {
        Ok(site), _ -> site == "same-origin" || site == "none"
        Error(_), Ok(origin) ->
          case string.split_once(origin, "://") {
            Ok(#(_, authority)) ->
              request.get_header(req, "host") == Ok(authority)
            Error(_) -> False
          }
        Error(_), Error(_) -> True
      }
  }
}

fn refuse_cross_origin() -> Response(ResponseData) {
  string_response(403, "Cross-origin request refused", [])
}

/// Answer `req` from the first route whose method and pattern match, or from `fallback` when none does, so RPC dispatch and static serving can run after the app routes. A request that `same_origin` refuses is answered with status 403, and reaches neither. Form fields come from `fields`. This is the HTTP-level core: it reads no socket, so tests can drive the routes, handlers, and form outcomes with `gleam test`.
pub fn respond(
  routes: List(Route(body)),
  req: Request(body),
  fields: List(#(String, String)),
  fallback: fn(Request(body)) -> Response(ResponseData),
) -> Response(ResponseData) {
  use <- bool.lazy_guard(!same_origin(req), refuse_cross_origin)
  case find_route(routes, req) {
    Ok(#(Plain(handler), params)) -> handler(req, params)
    Ok(#(Form(handler), params)) -> handler(req, params, fields)
    Error(_) -> fallback(req)
  }
}

/// Serve a request from the socket through the routes. A form route reads its body only once it matches, and a plain route never reads it, so requests the app does not answer keep their body for the fallback, such as an RPC call. A form body that cannot be read is answered with status 400.
pub fn dispatch(
  routes: List(Route(Connection)),
  req: Request(Connection),
  fallback: fn(Request(Connection)) -> Response(ResponseData),
) -> Response(ResponseData) {
  use <- bool.lazy_guard(!same_origin(req), refuse_cross_origin)
  case find_route(routes, req) {
    Error(_) -> fallback(req)
    Ok(#(Plain(handler), params)) -> handler(req, params)
    Ok(#(Form(handler), params)) ->
      case read_fields(req) {
        Ok(fields) -> handler(req, params, fields)
        Error(response) -> response
      }
  }
}

/// The fields of a POST body, read from the socket. Other methods carry none.
fn read_fields(
  req: Request(Connection),
) -> Result(List(#(String, String)), Response(ResponseData)) {
  case req.method {
    Post ->
      case mist.read_body(req, 1_000_000) {
        Error(_) ->
          Error(string_response(400, "Failed to read request body", []))
        Ok(read) ->
          case bit_array.to_string(read.body) {
            Error(_) ->
              Error(string_response(400, "Request body is not valid UTF-8", []))
            Ok(text) ->
              case uri.parse_query(text) {
                Ok(fields) -> Ok(fields)
                Error(_) -> Ok([])
              }
          }
      }
    _ -> Ok([])
  }
}

fn find_route(
  routes: List(Route(body)),
  req: Request(body),
) -> Result(#(Action(body), List(#(String, String))), Nil) {
  list.find_map(routes, fn(route) {
    case method_matches(route.method, req) {
      False -> Error(Nil)
      True ->
        case match_segments(route.segments, string.split(req.path, "/"), []) {
          Ok(params) -> Ok(#(route.action, params))
          Error(_) -> Error(Nil)
        }
    }
  })
}

fn method_matches(pattern_method: String, req: Request(body)) -> Bool {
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
pub fn query_params(req: Request(body)) -> List(#(String, String)) {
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

/// One named value carried by a URL query, a form body, or a path. Reading gives the default for a missing or malformed value, and writing puts the value into a URL or hidden input only when it differs from the default, so a default is never spelled out twice. An app defines each field once and uses that one definition for every read, link, and hidden input that carries it.
pub type Field(a) {
  Field(
    name: String,
    default: a,
    parse: fn(String) -> Result(a, Nil),
    format: fn(a) -> String,
  )
}

/// A free-text field, read as submitted.
pub fn text_field(name: String, default: String) -> Field(String) {
  Field(name:, default:, parse: Ok, format: fn(value) { value })
}

/// A whole-number field.
pub fn int_field(name: String, default: Int) -> Field(Int) {
  Field(name:, default:, parse: int.parse, format: int.to_string)
}

/// A yes/no field, written as `1` when set and left out when clear.
pub fn flag_field(name: String) -> Field(Bool) {
  Field(
    name:,
    default: False,
    parse: fn(value) { Ok(value == "1") },
    format: fn(value) {
      case value {
        True -> "1"
        False -> ""
      }
    },
  )
}

/// Read a field from query or form name/value pairs, falling back to its default when it is missing or malformed.
pub fn read(field: Field(a), params: List(#(String, String))) -> a {
  required(field, params) |> result.unwrap(field.default)
}

/// Read a field that must be present and well formed, such as the id in a path. A missing or malformed value gives `Error(Nil)`.
pub fn required(
  field: Field(a),
  params: List(#(String, String)),
) -> Result(a, Nil) {
  result.try(list.key_find(params, field.name), field.parse)
}

/// The name and value pairs that write `value`, empty when it holds the field's default.
pub fn write(field: Field(a), value: a) -> List(#(String, String)) {
  let text = field.format(value)
  case text == field.format(field.default) {
    True -> []
    False -> [#(field.name, text)]
  }
}

/// The URL for `path` carrying `pairs` as its query, or `path` alone when there are none.
pub fn url(path: String, pairs: List(#(String, String))) -> String {
  case pairs {
    [] -> path
    _ -> path <> "?" <> uri.query_to_string(pairs)
  }
}

/// Whether this request carries an `HX-Request` header, as sent by the fragment client.
pub fn wants_fragment(req: Request(body)) -> Bool {
  case request.get_header(req, "hx-request") {
    Ok(_) -> True
    Error(_) -> False
  }
}

// DATE AND TIME ---------------------------------------------------------------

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

/// The module path of the built fragment client, from the `fragment_client` package (built by **scripts/build_fragment_client.sh**). Apps serve its build tree with `serve_module` at this path; until it is built the import fails and forms submit natively, which is exactly the unenhanced behaviour.
pub const fragment_client_path = "/fragment_client/fragment_client.mjs"

/// The `<script>` tag that starts the typed fragment client, for the head extras of `page_shell_with_head`.
pub fn fragment_script_tag() -> Element(a) {
  html.script(
    [attribute.type_("module")],
    "import { main } from \"" <> fragment_client_path <> "\"\n\nmain()",
  )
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
