import gleam/dynamic/decode
import gleam/http
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import gleeunit
import gleeunit/should
import lustre/element
import mist.{type ResponseData}
import ssr_shell

pub fn main() -> Nil {
  gleeunit.main()
}

fn request_to(method: http.Method, path: String) -> Request(String) {
  request.new()
  |> request.set_method(method)
  |> request.set_path(path)
}

fn not_found(_req: Request(String)) -> Response(ResponseData) {
  ssr_shell.string_response(404, "Not found", [])
}

// Echoes the captured id and the posted delta, so a test can see both reach the handler.
fn adjust(
  _req: Request(String),
  params: List(#(String, String)),
  fields: List(#(String, String)),
) -> Response(ResponseData) {
  let id = result.unwrap(list.key_find(params, "id"), "-")
  let delta = result.unwrap(list.key_find(fields, "delta"), "-")
  ssr_shell.string_response(200, id <> " " <> delta, [])
}

pub fn respond_passes_path_params_and_fields_to_the_route_test() {
  let routes = [ssr_shell.form_route("POST", "/items/{id}/adjust", adjust)]
  let response =
    ssr_shell.respond(
      routes,
      request_to(http.Post, "/items/7/adjust"),
      [#("delta", "2")],
      not_found,
    )
  response.status |> should.equal(200)
  ssr_shell.body_text(response) |> should.equal("7 2")
}

pub fn a_method_mismatch_falls_through_to_the_fallback_test() {
  let routes = [ssr_shell.form_route("POST", "/items/{id}/adjust", adjust)]
  let response =
    ssr_shell.respond(
      routes,
      request_to(http.Get, "/items/7/adjust"),
      [],
      not_found,
    )
  response.status |> should.equal(404)
}

pub fn a_path_with_extra_segments_does_not_match_test() {
  let routes = [ssr_shell.form_route("POST", "/items/{id}/adjust", adjust)]
  let response =
    ssr_shell.respond(
      routes,
      request_to(http.Post, "/items/7/adjust/extra"),
      [],
      not_found,
    )
  response.status |> should.equal(404)
}

pub fn an_any_route_answers_every_method_test() {
  let routes = [
    ssr_shell.any_route("/ping", fn(_req, _params) {
      ssr_shell.string_response(200, "pong", [])
    }),
  ]
  ssr_shell.respond(routes, request_to(http.Get, "/ping"), [], not_found)
  |> ssr_shell.body_text
  |> should.equal("pong")
}

pub fn a_failure_without_a_content_type_is_answered_as_html_test() {
  let response =
    ssr_shell.form_response(request_to(http.Post, "/"), [], fn(_req, _fields) {
      ssr_shell.Failure(422, [#("X-Form-Error", "true")], "bad")
    })
  response.status |> should.equal(422)
  ssr_shell.header(response, "content-type")
  |> should.equal(Ok("text/html; charset=utf-8"))
  ssr_shell.header(response, "x-form-error") |> should.equal(Ok("true"))
}

pub fn a_redirect_outcome_sets_the_location_test() {
  let response =
    ssr_shell.form_response(request_to(http.Post, "/"), [], fn(_req, _fields) {
      ssr_shell.RedirectTo("/?added=1")
    })
  response.status |> should.equal(302)
  ssr_shell.header(response, "location") |> should.equal(Ok("/?added=1"))
}

pub fn a_write_leaves_out_the_default_test() {
  ssr_shell.write(ssr_shell.int_field("page", 1), 1) |> should.equal([])
  ssr_shell.write(ssr_shell.int_field("page", 1), 3)
  |> should.equal([#("page", "3")])
  ssr_shell.write(ssr_shell.flag_field("added"), False) |> should.equal([])
  ssr_shell.write(ssr_shell.flag_field("added"), True)
  |> should.equal([#("added", "1")])
}

pub fn a_read_falls_back_when_missing_or_malformed_test() {
  ssr_shell.read(ssr_shell.int_field("page", 1), []) |> should.equal(1)
  ssr_shell.read(ssr_shell.int_field("page", 1), [#("page", "x")])
  |> should.equal(1)
  ssr_shell.read(ssr_shell.flag_field("added"), [#("added", "1")])
  |> should.equal(True)
}

pub fn a_required_read_refuses_a_missing_or_malformed_value_test() {
  ssr_shell.required(ssr_shell.int_field("id", -1), [#("id", "x")])
  |> should.equal(Error(Nil))
  ssr_shell.required(ssr_shell.int_field("id", -1), [#("id", "42")])
  |> should.equal(Ok(42))
}

pub fn fill_path_substitutes_each_named_segment_test() {
  ssr_shell.fill_path("/items/{id}/adjust", [#("id", "7")])
  |> should.equal("/items/7/adjust")
}

pub fn a_plain_route_gets_the_body_unread_test() {
  // The plain handler never sees fields, so a raw body stays available for it to read.
  let routes = [
    ssr_shell.route("POST", "/raw/{id}", fn(_req, params) {
      ssr_shell.string_response(
        200,
        result.unwrap(list.key_find(params, "id"), "-"),
        [],
      )
    }),
  ]
  ssr_shell.respond(routes, request_to(http.Post, "/raw/9"), [], not_found)
  |> ssr_shell.body_text
  |> should.equal("9")
}

pub fn page_shell_keeps_model_text_inside_its_script_test() {
  let hostile = "</script><script>alert(1)</script><!--"
  let page =
    ssr_shell.page_shell(
      "t",
      "",
      "/client.mjs",
      json.string(hostile),
      element.none(),
    )
  let assert Ok(#(_, rest)) =
    string.split_once(page, "type=\"application/json\">")
  let assert Ok(#(model, _)) = string.split_once(rest, "</script>")

  string.contains(model, "<") |> should.be_false
  json.parse(model, decode.string) |> should.equal(Ok(hostile))
}

fn posted_with(headers: List(#(String, String))) -> Int {
  let req =
    list.fold(headers, request_to(http.Post, "/anything"), fn(req, header) {
      request.set_header(req, header.0, header.1)
    })
  ssr_shell.respond([], req, [], not_found).status
}

pub fn another_origin_cannot_write_test() {
  posted_with([#("sec-fetch-site", "cross-site")]) |> should.equal(403)
  posted_with([#("sec-fetch-site", "same-site")]) |> should.equal(403)
  posted_with([#("origin", "http://evil.test"), #("host", "localhost:4000")])
  |> should.equal(403)
  posted_with([
    #("origin", "http://localhost:3000"),
    #("host", "localhost:4000"),
  ])
  |> should.equal(403)
  posted_with([#("origin", "null"), #("host", "localhost:4000")])
  |> should.equal(403)
}

pub fn this_origin_and_non_browsers_can_write_test() {
  // 404 is the fallback, so the request got through.
  posted_with([#("sec-fetch-site", "same-origin")]) |> should.equal(404)
  posted_with([#("sec-fetch-site", "none")]) |> should.equal(404)
  posted_with([
    #("origin", "http://localhost:4000"),
    #("host", "localhost:4000"),
  ])
  |> should.equal(404)
  posted_with([]) |> should.equal(404)
}

pub fn another_origin_can_still_read_test() {
  let req =
    request_to(http.Get, "/anything")
    |> request.set_header("sec-fetch-site", "cross-site")
  ssr_shell.respond([], req, [], not_found).status |> should.equal(404)
}
