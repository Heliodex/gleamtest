import gleam/http
import gleam/http/request.{type Request}
import gleam/string
import gleeunit/should
import glite
import glite/config
import pantry
import ssr_shell

fn seeded_connection() -> glite.Connection {
  let assert Ok(connection) = glite.connect(config.memory())
  pantry.migrate(connection)
  let assert Ok(_) = pantry.seed_if_empty(connection)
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

pub fn index_renders_the_full_page_test() {
  let response = pantry.respond(seeded_connection(), get("/"), [])
  response.status |> should.equal(200)
  ssr_shell.body_text(response)
  |> string.contains("Pantry")
  |> should.be_true
}

pub fn low_filter_keeps_only_items_at_or_below_their_threshold_test() {
  // Oats is at its threshold of 1, and Tea is 5 against a threshold of 1.
  let req =
    from_fragment_client(
      get("/")
      |> request.set_query([#("filter", "low")]),
    )
  let body =
    pantry.respond(seeded_connection(), req, [])
    |> ssr_shell.body_text
  body |> string.contains("Oats") |> should.be_true
  body |> string.contains("Tea") |> should.be_false
}

pub fn search_matches_the_item_name_test() {
  let req =
    from_fragment_client(
      get("/")
      |> request.set_query([#("q", "frozen")]),
    )
  let body =
    pantry.respond(seeded_connection(), req, [])
    |> ssr_shell.body_text
  body |> string.contains("Frozen peas") |> should.be_true
  body |> string.contains("Oats") |> should.be_false
}

pub fn native_add_refreshes_the_page_with_the_item_test() {
  let response =
    pantry.respond(seeded_connection(), post("/items"), [
      #("name", "Pasta"),
      #("shelf", "Dry goods"),
      #("quantity", "2"),
      #("threshold", "1"),
    ])
  response.status |> should.equal(200)
  ssr_shell.body_text(response)
  |> string.contains("Pasta")
  |> should.be_true
}

pub fn native_add_with_a_bad_quantity_is_refused_with_the_page_test() {
  let response =
    pantry.respond(seeded_connection(), post("/items"), [
      #("name", "Pasta"),
      #("quantity", "x"),
      #("threshold", "1"),
    ])
  response.status |> should.equal(422)
  ssr_shell.body_text(response)
  |> string.contains("Quantity must be a whole number")
  |> should.be_true
}

pub fn fragment_add_without_a_name_keeps_the_form_test() {
  let response =
    pantry.respond(seeded_connection(), from_fragment_client(post("/items")), [
      #("name", " "),
      #("quantity", "1"),
      #("threshold", "1"),
    ])
  response.status |> should.equal(422)
  ssr_shell.header(response, "x-form-error") |> should.equal(Ok("true"))
  ssr_shell.body_text(response)
  |> string.contains("Give the item a name")
  |> should.be_true
}

pub fn adjust_applies_a_change_test() {
  let response =
    pantry.respond(seeded_connection(), post("/items/1/adjust"), [
      #("delta", "2"),
    ])
  response.status |> should.equal(200)
}

pub fn adjust_refuses_a_change_that_is_not_a_number_test() {
  let response =
    pantry.respond(seeded_connection(), post("/items/1/adjust"), [
      #("delta", "lots"),
    ])
  response.status |> should.equal(422)
}

pub fn delete_removes_the_item_test() {
  let connection = seeded_connection()
  let response = pantry.respond(connection, post("/items/2/delete"), [])
  response.status |> should.equal(200)
  ssr_shell.body_text(response)
  |> string.contains("Oats")
  |> should.be_false
}

pub fn non_numeric_id_in_a_path_is_not_found_test() {
  let response =
    pantry.respond(seeded_connection(), post("/items/abc/adjust"), [])
  response.status |> should.equal(404)
}
