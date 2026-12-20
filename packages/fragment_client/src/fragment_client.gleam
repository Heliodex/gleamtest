//// The typed fragment-swap client for server-rendered apps: submits of forms with a `data-target` attribute and typing in search forms become `HX-Request` fetches whose answers are swapped into the target element, and everything else (including a form whose target is absent) keeps the native submit. The swap rules, the fetch, and the DOM reads are Gleam over Plinth and gleam_fetch. Only form data, form reset, and a mutable cell for the search debounce live in `fragment_ffi.mjs`, because Plinth has no binding for them.

import gleam/fetch
import gleam/http
import gleam/http/request.{type Request}
import gleam/http/response
import gleam/javascript/promise.{type Promise}
import gleam/list
import gleam/result
import gleam/string
import gleam/uri
import plinth/browser/document
import plinth/browser/element.{type Element}
import plinth/browser/event.{type Event, prevent_default, target}
import plinth/browser/location
import plinth/browser/window
import timers

/// A mutable cell holding a cancel function, for the search debounce.
pub type Cell

/// The reply to a fragment fetch: whether the status is ok, whether it carries `X-Form-Error`, and the body text.
type Fragment =
  #(Bool, Bool, String)

const search_form = "form[data-fragment-search]"

@external(javascript, "./fragment_ffi.mjs", "form_params")
fn form_params(form: Element) -> String

@external(javascript, "./fragment_ffi.mjs", "form_reset")
fn form_reset(form: Element) -> Nil

@external(javascript, "./fragment_ffi.mjs", "make_cell")
fn make_cell(value: fn() -> Nil) -> Cell

@external(javascript, "./fragment_ffi.mjs", "cell_get")
fn cell_get(cell: Cell) -> fn() -> Nil

@external(javascript, "./fragment_ffi.mjs", "cell_set")
fn cell_set(cell: Cell, value: fn() -> Nil) -> Nil

/// Install the submit and search-input listeners. Called by the inline module script `ssr_shell.fragment_script_tag` emits.
pub fn main() {
  let timer = make_cell(fn() { Nil })
  document.add_event_listener("submit", on_submit)
  document.add_event_listener("input", fn(input) { on_input(input, timer) })
}

fn on_submit(submit: Event(Nil)) -> Nil {
  case element.cast(target(submit)) {
    Error(_) -> Nil
    Ok(form) -> {
      let selector = data(form, "target")
      case selector != "" && exists(selector) {
        False -> Nil
        True -> confirm_then_submit(submit, form)
      }
    }
  }
}

fn confirm_then_submit(submit: Event(Nil), form: Element) -> Nil {
  case data(form, "confirm") {
    "" -> dispatch_submit(submit, form)
    message ->
      case window.confirm(message) {
        True -> dispatch_submit(submit, form)
        False -> prevent_default(submit)
      }
  }
}

fn dispatch_submit(submit: Event(Nil), form: Element) -> Nil {
  prevent_default(submit)
  let params = form_params(form)
  case form_method(form) {
    http.Get -> swap(form, action(form) <> "?" <> params, http.Get, "")
    _ -> swap(form, action(form), http.Post, params)
  }
}

fn on_input(input: Event(Nil), timer: Cell) -> Nil {
  case element.cast(target(input)) {
    Error(_) -> Nil
    Ok(field) ->
      case attribute(field, "name"), element.closest(field, search_form) {
        "q", Ok(form) -> debounce_search(form, timer)
        _, _ -> Nil
      }
  }
}

fn debounce_search(form: Element, timer: Cell) -> Nil {
  cell_get(timer)()
  let cancel =
    timers.set_timeout(250, fn() {
      let base = case data(form, "fragmentUrl") {
        "" -> action(form)
        url -> url
      }
      swap(form, base <> "?" <> form_params(form), http.Get, "")
    })
  cell_set(timer, cancel)
}

/// Fetch `url`, and on an ok response (or one carrying `X-Form-Error`) swap the body into the form's target element, resetting the form on success when it asks for it.
fn swap(form: Element, url: String, method: http.Method, body: String) -> Nil {
  let selector = target_selector(form)
  case exists(selector) {
    False -> Nil
    True -> {
      let _ =
        promise.map(fetch_text(url, method, body), fn(outcome) {
          apply_fragment(form, selector, outcome)
        })
      Nil
    }
  }
}

fn apply_fragment(
  form: Element,
  selector: String,
  outcome: Result(Fragment, Nil),
) -> Nil {
  case outcome {
    Error(_) -> Nil
    Ok(#(ok, form_error, text)) ->
      case ok || form_error {
        False -> Nil
        True -> {
          set_inner_html(selector, text)
          case ok && should_reset(form) {
            True -> form_reset(form)
            False -> Nil
          }
        }
      }
  }
}

/// Send the request with the `HX-Request` header, reporting its fragment, or `Error(Nil)` when it cannot be sent or read.
fn fetch_text(
  url: String,
  method: http.Method,
  body: String,
) -> Promise(Result(Fragment, Nil)) {
  case request_to(url, method, body) {
    Error(_) -> promise.resolve(Error(Nil))
    Ok(req) -> {
      use sent <- promise.await(fetch.send(req))
      case sent {
        Error(_) -> promise.resolve(Error(Nil))
        Ok(reply) -> {
          let ok = reply.status >= 200 && reply.status < 300
          let form_error =
            result.is_ok(response.get_header(reply, "x-form-error"))
          use read <- promise.map(fetch.read_text_body(reply))
          case read {
            Ok(text) -> Ok(#(ok, form_error, text.body))
            Error(_) -> Error(Nil)
          }
        }
      }
    }
  }
}

fn request_to(
  url: String,
  method: http.Method,
  body: String,
) -> Result(Request(String), Nil) {
  // Relative URLs resolve against the page, as they do for a native submit.
  use base <- result.try(
    uri.parse(location.href(window.location(window.self()))),
  )
  use relative <- result.try(uri.parse(url))
  use merged <- result.try(uri.merge(base, relative))
  use built <- result.map(request.from_uri(merged))
  let req =
    built
    |> request.set_method(method)
    |> request.set_header("hx-request", "true")
  case method {
    http.Post ->
      req
      |> request.set_header("content-type", "application/x-www-form-urlencoded")
      |> request.set_body(body)
    _ -> req
  }
}

fn set_inner_html(selector: String, html: String) -> Nil {
  case document.query_selector(selector) {
    Ok(target) -> element.set_inner_html(target, html)
    Error(_) -> Nil
  }
}

fn exists(selector: String) -> Bool {
  result.is_ok(document.query_selector(selector))
}

fn target_selector(form: Element) -> String {
  case data(form, "target") {
    "" -> "#pantry"
    selector -> selector
  }
}

fn should_reset(form: Element) -> Bool {
  case data(form, "reset") {
    "" -> list.contains(string.split(attribute(form, "class"), " "), "add-form")
    _ -> True
  }
}

fn form_method(form: Element) -> http.Method {
  case string.lowercase(attribute(form, "method")) {
    "post" -> http.Post
    _ -> http.Get
  }
}

fn action(form: Element) -> String {
  attribute(form, "action")
}

fn data(el: Element, key: String) -> String {
  element.dataset_get(el, key) |> result.unwrap("")
}

fn attribute(el: Element, name: String) -> String {
  element.get_attribute(el, name) |> result.unwrap("")
}
