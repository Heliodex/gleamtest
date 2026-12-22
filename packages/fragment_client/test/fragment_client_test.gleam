import fragment_client
import gleam/javascript/promise.{type Promise}
import gleeunit
import gleeunit/should

pub fn main() -> Nil {
  gleeunit.main()
}

type Node

@external(javascript, "./fake_ffi.mjs", "page")
fn page(status: Int, form_error: Bool, body: String) -> Nil

@external(javascript, "./fake_ffi.mjs", "form")
fn form(method: String, target: String, class: String, confirm: String) -> Node

@external(javascript, "./fake_ffi.mjs", "search_field")
fn search_field() -> Node

@external(javascript, "./fake_ffi.mjs", "fire")
fn fire(type_: String, node: Node) -> Bool

@external(javascript, "./fake_ffi.mjs", "shown")
fn shown() -> String

@external(javascript, "./fake_ffi.mjs", "was_reset")
fn was_reset(node: Node) -> Bool

@external(javascript, "./fake_ffi.mjs", "sent")
fn sent() -> String

/// Submit a form on a fresh page, and wait for the reply to be applied.
fn submit(
  status: Int,
  form_error: Bool,
  node: fn() -> Node,
) -> Promise(#(Node, Bool)) {
  page(status, form_error, "<li>new</li>")
  fragment_client.main()
  let node = node()
  let prevented = fire("submit", node)
  use _ <- promise.map(promise.wait(20))
  #(node, prevented)
}

pub fn a_post_is_sent_and_swapped_in_test() -> Promise(Nil) {
  use #(node, prevented) <- promise.map(
    submit(200, False, fn() { form("post", "#list", "add-form", "") }),
  )
  prevented |> should.be_true
  sent() |> should.equal("POST http://app.test/items hx=true name=a+b")
  shown() |> should.equal("<li>new</li>")
  was_reset(node) |> should.be_true
}

pub fn a_refused_form_is_shown_but_keeps_its_input_test() -> Promise(Nil) {
  use #(node, _) <- promise.map(
    submit(422, True, fn() { form("post", "#list", "add-form", "") }),
  )
  shown() |> should.equal("<li>new</li>")
  was_reset(node) |> should.be_false
}

pub fn a_server_error_swaps_nothing_test() -> Promise(Nil) {
  use _ <- promise.map(
    submit(500, False, fn() { form("post", "#list", "", "") }),
  )
  shown() |> should.equal("")
}

pub fn a_form_without_its_target_submits_natively_test() -> Promise(Nil) {
  use #(_, prevented) <- promise.map(
    submit(200, False, fn() { form("post", "#absent", "", "") }),
  )
  prevented |> should.be_false
  sent() |> should.equal("")
}

pub fn a_declined_confirmation_sends_nothing_test() -> Promise(Nil) {
  use #(_, prevented) <- promise.map(
    submit(200, False, fn() { form("post", "#list", "", "Sure?") }),
  )
  prevented |> should.be_true
  sent() |> should.equal("")
}

pub fn typing_in_a_search_is_debounced_test() -> Promise(Nil) {
  page(200, False, "found")
  fragment_client.main()
  let field = search_field()
  fire("input", field)
  fire("input", field)
  use _ <- promise.map(promise.wait(400))
  sent() |> should.equal("GET http://app.test/items?name=a+b hx=true ")
  shown() |> should.equal("found")
}
