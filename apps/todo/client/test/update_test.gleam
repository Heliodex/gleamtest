import client
import gleam/list
import gleam/option.{None, Some}
import gleeunit/should
import listkit.{Slot}
import page.{
  type Message, type Model, BoardPushed, BoardReturned, DragMeasured, Model,
  PointerMoved, PointerReleased, UserSubmittedAddForm, UserSubmittedToggleForm,
  UserTypedTitle,
}
import remote
import shared.{type Board, Board, Medium, Project, Todo}

fn board(revision: Int, titles: List(#(Int, String))) -> Board {
  let todos =
    list.map(titles, fn(entry) {
      Todo(entry.0, entry.1, "", False, Medium, None, 1)
    })
  Board(todos:, projects: [Project(1, "Inbox")], revision:)
}

fn start() -> Board {
  board(1, [#(1, "first"), #(2, "second")])
}

/// A hydrated page with 1 project selected, which is what dragging needs.
fn model() -> Model {
  let model = page.model_with_board(start(), "2026-01-01")
  send(Model(..model, selected_project: Some(1)), [BoardPushed(start())])
}

/// Run messages through the update loop. Effects are not performed, so nothing reaches the network.
fn send(model: Model, messages: List(Message)) -> Model {
  list.fold(messages, model, fn(model, message) {
    client.update(model, message).0
  })
}

fn titles(model: Model) -> List(String) {
  list.map(model.todos, fn(task) { task.title })
}

/// Drag the first task below the second.
fn drag_down() -> List(Message) {
  [
    DragMeasured(1, 5.0, [Slot(1, 0.0, 10.0), Slot(2, 10.0, 10.0)]),
    PointerMoved(25.0),
  ]
}

fn renamed() -> Board {
  board(2, [#(1, "first"), #(2, "renamed elsewhere")])
}

pub fn a_push_is_shown_and_keeps_what_was_typed_test() {
  let model =
    send(Model(..model(), draft: "half-typed"), [BoardPushed(renamed())])
  titles(model) |> should.equal(["first", "renamed elsewhere"])
  model.draft |> should.equal("half-typed")
}

pub fn a_push_during_a_drag_waits_for_the_drop_test() {
  let dragging =
    send(model(), list.append(drag_down(), [BoardPushed(renamed())]))
  titles(dragging) |> should.equal(["first", "second"])

  // The drop sends a move, so the pushed board waits for that reply too.
  let dropped = send(dragging, [PointerReleased])
  dropped.busy |> should.be_true
  titles(dropped) |> should.equal(["second", "first"])

  let moved = board(3, [#(2, "renamed elsewhere"), #(1, "first")])
  send(dropped, [BoardReturned(Ok(moved))])
  |> titles
  |> should.equal(["renamed elsewhere", "first"])
}

pub fn a_drag_released_in_place_shows_the_waiting_push_test() {
  let messages = [
    DragMeasured(1, 5.0, [Slot(1, 0.0, 10.0), Slot(2, 10.0, 10.0)]),
    BoardPushed(renamed()),
    PointerReleased,
  ]
  send(model(), messages)
  |> titles
  |> should.equal(["first", "renamed elsewhere"])
}

pub fn a_failed_reorder_goes_back_to_the_server_order_test() {
  let messages =
    list.append(drag_down(), [
      PointerReleased,
      BoardReturned(Error(remote.NetworkError("offline"))),
    ])
  let model = send(model(), messages)
  titles(model) |> should.equal(["first", "second"])
  model.busy |> should.be_false
  model.error |> should.equal(Some("Could not reach the server: offline"))
}

pub fn a_reply_older_than_a_push_is_ignored_test() {
  let newest = board(5, [#(1, "newest")])
  let busy = Model(..model(), busy: True)
  let model = send(busy, [BoardPushed(newest), BoardReturned(Ok(renamed()))])
  titles(model) |> should.equal(["newest"])
  model.busy |> should.be_false
}

pub fn an_older_push_is_ignored_test() {
  send(model(), [BoardPushed(renamed()), BoardPushed(start())])
  |> titles
  |> should.equal(["first", "renamed elsewhere"])
}

fn title_errors(model: Model) -> List(#(String, String)) {
  case model.field_errors {
    Some(refused) -> refused.errors
    None -> []
  }
}

pub fn a_blank_title_field_falls_back_to_the_draft_test() {
  let typed = Model(..model(), draft: "from the draft")
  let fields = [
    #("title", " "),
    #("project_id", "1"),
    #("priority", "low"),
    #("due", ""),
    #("notes", ""),
  ]
  send(typed, [UserSubmittedAddForm(fields)]).busy |> should.be_true
  let refused = send(model(), [UserSubmittedAddForm(fields)])
  refused.busy |> should.be_false
  title_errors(refused)
  |> should.equal([#("title", shared.empty_title_message)])
  // Typing in the input clears its message.
  send(refused, [UserTypedTitle("a")])
  |> title_errors
  |> should.equal([])
}

pub fn a_second_submit_waits_for_the_first_test() {
  let busy = Model(..model(), busy: True)
  send(busy, [UserSubmittedToggleForm([#("id", "x")])])
  |> should.equal(busy)
}

pub fn failures_are_described_test() {
  let message = fn(error) { send(model(), [BoardReturned(Error(error))]).error }
  message(remote.Refused("No")) |> should.equal(Some("No"))
  message(remote.BadStatus(500, "x"))
  |> should.equal(Some("The server answered with status 500."))
  message(remote.DecodeError("x"))
  |> should.equal(Some("The server's reply could not be read."))
}
