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
import gleam/string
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
                Ok(page_html) ->
                  string_response(200, page_html, [
                    #("Content-Type", "text/html"),
                  ])
                Error(message) -> string_response(500, message, [])
              }
            }
          }
      }
    _ -> string_response(405, "Method not allowed", [])
  }
}
