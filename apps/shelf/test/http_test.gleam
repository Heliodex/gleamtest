import gleam/http
import gleam/http/request.{type Request}
import gleam/string
import gleeunit/should
import glite
import glite/config
import shelf
import ssr_shell

fn memory_connection() -> glite.Connection {
  let assert Ok(connection) = glite.connect(config.memory())
  shelf.migrate(connection)
  connection
}

fn get(path: String) -> Request(String) {
  request.new()
  |> request.set_method(http.Get)
  |> request.set_path(path)
}

fn post(path: String) -> Request(String) {
  request.new()
  |> request.set_method(http.Post)
  |> request.set_path(path)
}

fn from_fragment_client(req: Request(String)) -> Request(String) {
  request.set_header(req, "hx-request", "true")
}

const example_fields = [
  #("url", "https://example.com/wasm"),
  #("title", "Wasm notes"),
  #("tags", "wasm, runtime"),
  #("description", "Notes on the runtime"),
]

pub fn index_renders_the_full_page_test() {
  let response = shelf.respond(memory_connection(), get("/"), [])
  response.status |> should.equal(200)
  ssr_shell.body_text(response)
  |> string.contains("Link Shelf")
  |> should.be_true
}

pub fn fragment_client_gets_only_the_fragment_test() {
  let response =
    shelf.respond(memory_connection(), from_fragment_client(get("/")), [])
  response.status |> should.equal(200)
  let body = ssr_shell.body_text(response)
  body |> string.contains("lustre:fragment") |> should.be_true
  body |> string.contains("<!doctype html>") |> should.be_false
}

pub fn search_reads_the_query_test() {
  let connection = memory_connection()
  let _ = shelf.respond(connection, post("/links"), example_fields)
  let _ =
    shelf.respond(connection, post("/links"), [
      #("url", "https://example.com/go"),
      #("title", "Go notes"),
    ])

  let response =
    shelf.respond(
      connection,
      from_fragment_client(
        get("/")
        |> request.set_query([#("q", "wasm")]),
      ),
      [],
    )
  let body = ssr_shell.body_text(response)
  body |> string.contains("Wasm notes") |> should.be_true
  body |> string.contains("Go notes") |> should.be_false
}

pub fn native_add_redirects_to_the_index_test() {
  let response =
    shelf.respond(memory_connection(), post("/links"), example_fields)
  response.status |> should.equal(302)
  ssr_shell.header(response, "location") |> should.equal(Ok("/?added=1"))
}

pub fn native_add_without_a_url_is_refused_with_a_page_test() {
  let response = shelf.respond(memory_connection(), post("/links"), [])
  response.status |> should.equal(400)
  ssr_shell.body_text(response)
  |> string.contains("URL is required")
  |> should.be_true
}

pub fn fragment_add_without_a_url_keeps_the_form_test() {
  let response =
    shelf.respond(memory_connection(), from_fragment_client(post("/links")), [
      #("url", "  "),
    ])
  response.status |> should.equal(422)
  ssr_shell.header(response, "x-form-error") |> should.equal(Ok("true"))
  ssr_shell.body_text(response)
  |> string.contains("URL is required")
  |> should.be_true
}

pub fn native_delete_redirects_with_a_notice_test() {
  let connection = memory_connection()
  let _ = shelf.respond(connection, post("/links"), example_fields)
  let response =
    shelf.respond(connection, post("/links/1/delete"), [
      #("q", ""),
      #("tag", ""),
      #("page", "1"),
    ])
  response.status |> should.equal(302)
  ssr_shell.header(response, "location") |> should.equal(Ok("/?deleted=1"))
}

pub fn detail_of_a_missing_link_is_not_found_test() {
  let response = shelf.respond(memory_connection(), get("/links/999"), [])
  response.status |> should.equal(404)
}

pub fn non_numeric_id_in_a_path_is_not_found_test() {
  let response =
    shelf.respond(memory_connection(), post("/links/abc/delete"), [])
  response.status |> should.equal(404)
}

pub fn unknown_path_is_not_found_test() {
  let response = shelf.respond(memory_connection(), get("/no-such-page"), [])
  response.status |> should.equal(404)
}
