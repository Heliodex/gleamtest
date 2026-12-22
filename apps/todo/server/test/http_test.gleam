import forms
import gleam/http
import gleam/http/request.{type Request}
import gleam/string
import gleeunit/should
import page
import server
import ssr_shell
import todo_store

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

fn add_fields(title: String) -> List(#(String, String)) {
  [
    #(forms.title_field, title),
    #(forms.project_id_field, "1"),
    #(forms.priority_field, "medium"),
    #(forms.due_field, ""),
    #(forms.notes_field, ""),
  ]
}

pub fn page_renders_the_seeded_board_test() {
  let store = todo_store.start_at(":memory:")
  let response = server.respond(store, "2026-01-01", get("/"), [])
  response.status |> should.equal(200)
  ssr_shell.body_text(response)
  |> string.contains("Write the Gleam Tasks app")
  |> should.be_true
}

pub fn native_add_saves_and_shows_the_task_test() {
  let store = todo_store.start_at(":memory:")
  let response =
    server.respond(
      store,
      "2026-01-01",
      post(page.add_todo_path),
      add_fields("Buy milk"),
    )
  response.status |> should.equal(200)
  ssr_shell.body_text(response)
  |> string.contains("Buy milk")
  |> should.be_true
}

pub fn native_add_with_a_blank_title_is_refused_with_the_message_test() {
  let store = todo_store.start_at(":memory:")
  let response =
    server.respond(
      store,
      "2026-01-01",
      post(page.add_todo_path),
      add_fields("   "),
    )
  response.status |> should.equal(422)
  ssr_shell.body_text(response)
  |> string.contains("Title cannot be empty.")
  |> should.be_true
}

pub fn native_add_with_a_blank_title_stores_nothing_test() {
  let store = todo_store.start_at(":memory:")
  let before = todo_store.snapshot(store)
  let _ =
    server.respond(
      store,
      "2026-01-01",
      post(page.add_todo_path),
      add_fields(""),
    )
  todo_store.snapshot(store) |> should.equal(before)
}

pub fn native_add_with_a_date_that_does_not_exist_is_refused_test() {
  let store = todo_store.start_at(":memory:")
  let before = todo_store.snapshot(store)
  let response =
    server.respond(store, "2026-01-01", post(page.add_todo_path), [
      #(forms.title_field, "Pay rent"),
      #(forms.project_id_field, "1"),
      #(forms.priority_field, "medium"),
      #(forms.due_field, "2027-02-29"),
      #(forms.notes_field, ""),
    ])
  response.status |> should.equal(422)
  ssr_shell.body_text(response)
  |> string.contains("Due date must be a real date.")
  |> should.be_true
  todo_store.snapshot(store) |> should.equal(before)
}

pub fn native_project_add_with_a_blank_name_is_refused_test() {
  let store = todo_store.start_at(":memory:")
  let response =
    server.respond(store, "2026-01-01", post(page.add_project_path), [
      #(forms.name_field, "  "),
    ])
  response.status |> should.equal(422)
  ssr_shell.body_text(response)
  |> string.contains("Project name cannot be empty.")
  |> should.be_true
}

pub fn fragment_add_with_a_blank_title_keeps_the_message_test() {
  let store = todo_store.start_at(":memory:")
  let response =
    server.respond(
      store,
      "2026-01-01",
      from_fragment_client(post(page.add_todo_path)),
      add_fields(" "),
    )
  response.status |> should.equal(422)
  ssr_shell.body_text(response)
  |> string.contains("Title cannot be empty.")
  |> should.be_true
}

pub fn toggle_answers_with_the_page_test() {
  let store = todo_store.start_at(":memory:")
  let response =
    server.respond(store, "2026-01-01", post(page.toggle_todo_path), [
      #(forms.id_field, "1"),
    ])
  response.status |> should.equal(200)
}

pub fn unknown_path_is_not_found_test() {
  let store = todo_store.start_at(":memory:")
  let response = server.respond(store, "2026-01-01", get("/nope"), [])
  response.status |> should.equal(404)
}
