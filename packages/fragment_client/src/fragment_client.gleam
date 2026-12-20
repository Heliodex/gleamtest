//// The typed fragment-swap client for server-rendered apps: submits of forms with a `data-target` attribute and typing in search forms become `HX-Request` fetches whose answers are swapped into the target element, and everything else (including a form whose target is absent) keeps the native submit. The swap rules are type-checked Gleam; only the DOM and fetch primitives live in `fragment_ffi.mjs`.

import gleam/string
import timers

/// A form element, as an opaque DOM handle.
pub type DomForm

/// Any element, as an opaque DOM handle.
pub type DomElement

/// A DOM event, as an opaque handle.
pub type DomEvent

/// A mutable cell holding a cancel function, for the search debounce.
pub type Cell

@external(javascript, "./fragment_ffi.mjs", "add_listener")
fn add_listener(kind: String, callback: fn(DomEvent) -> Nil) -> Nil

@external(javascript, "./fragment_ffi.mjs", "prevent_default")
fn prevent_default(event: DomEvent) -> Nil

@external(javascript, "./fragment_ffi.mjs", "target_form")
fn target_form(event: DomEvent) -> DomForm

@external(javascript, "./fragment_ffi.mjs", "target_element")
fn target_element(event: DomEvent) -> DomElement

@external(javascript, "./fragment_ffi.mjs", "closest_search_form")
fn closest_search_form(element: DomElement) -> #(Bool, DomForm)

@external(javascript, "./fragment_ffi.mjs", "element_name")
fn element_name(element: DomElement) -> String

@external(javascript, "./fragment_ffi.mjs", "dataset_get")
fn dataset_get(form: DomForm, key: String) -> String

@external(javascript, "./fragment_ffi.mjs", "form_action")
fn form_action(form: DomForm) -> String

@external(javascript, "./fragment_ffi.mjs", "form_method")
fn form_method(form: DomForm) -> String

@external(javascript, "./fragment_ffi.mjs", "form_has_class")
fn form_has_class(form: DomForm, name: String) -> Bool

@external(javascript, "./fragment_ffi.mjs", "form_reset")
fn form_reset(form: DomForm) -> Nil

@external(javascript, "./fragment_ffi.mjs", "form_params")
fn form_params(form: DomForm) -> String

@external(javascript, "./fragment_ffi.mjs", "query_exists")
fn query_exists(selector: String) -> Bool

@external(javascript, "./fragment_ffi.mjs", "set_inner_html")
fn set_inner_html(selector: String, html: String) -> Bool

@external(javascript, "./fragment_ffi.mjs", "confirm_dialog")
fn confirm_dialog(message: String) -> Bool

/// Fetch `url` with the `HX-Request` header and report `#(ok, has X-Form-Error header, body text)`, or `Error(Nil)` when the fetch itself fails.
@external(javascript, "./fragment_ffi.mjs", "fetch_and_text")
fn fetch_and_text(
  url: String,
  method: String,
  body: String,
  callback: fn(Result(#(Bool, Bool, String), Nil)) -> Nil,
) -> Nil

@external(javascript, "./fragment_ffi.mjs", "make_cell")
fn make_cell(value: fn() -> Nil) -> Cell

@external(javascript, "./fragment_ffi.mjs", "cell_get")
fn cell_get(cell: Cell) -> fn() -> Nil

@external(javascript, "./fragment_ffi.mjs", "cell_set")
fn cell_set(cell: Cell, value: fn() -> Nil) -> Nil

/// Install the submit and search-input listeners. Called by the inline module script `ssr_shell.fragment_script_tag` emits.
pub fn main() {
  let timer = make_cell(fn() { Nil })
  add_listener("submit", on_submit)
  add_listener("input", fn(event) { on_input(event, timer) })
}

fn target_selector(form: DomForm) -> String {
  case dataset_get(form, "target") {
    "" -> "#pantry"
    target -> target
  }
}

fn on_submit(event: DomEvent) -> Nil {
  let form = target_form(event)
  let target = dataset_get(form, "target")
  case target == "" || !query_exists(target) {
    True -> Nil
    False ->
      case dataset_get(form, "confirm") {
        "" -> dispatch_submit(event, form)
        message ->
          case confirm_dialog(message) {
            True -> dispatch_submit(event, form)
            False -> prevent_default(event)
          }
      }
  }
}

fn dispatch_submit(event: DomEvent, form: DomForm) -> Nil {
  prevent_default(event)
  let params = form_params(form)
  case string.lowercase(form_method(form)) {
    "get" -> swap(form, form_action(form) <> "?" <> params, "GET", "")
    _ -> swap(form, form_action(form), "POST", params)
  }
}

fn on_input(event: DomEvent, timer: Cell) -> Nil {
  let element = target_element(event)
  case element_name(element) {
    "q" ->
      case closest_search_form(element) {
        #(True, form) -> {
          cell_get(timer)()
          let cancel =
            timers.set_timeout(250, fn() {
              let base = case dataset_get(form, "fragmentUrl") {
                "" -> form_action(form)
                url -> url
              }
              swap(form, base <> "?" <> form_params(form), "GET", "")
            })
          cell_set(timer, cancel)
          Nil
        }
        #(False, _) -> Nil
      }
    _ -> Nil
  }
}

/// Fetch `url`, and on an ok response (or one carrying `X-Form-Error`) swap the body into the form's target element, resetting the form on success when it asks for it.
fn swap(form: DomForm, url: String, method: String, body: String) -> Nil {
  let target = target_selector(form)
  case query_exists(target) {
    False -> Nil
    True ->
      fetch_and_text(url, method, body, fn(result) {
        case result {
          Ok(#(ok, form_error, text)) ->
            case ok || form_error {
              False -> Nil
              True -> {
                let _ = set_inner_html(target, text)
                case ok && should_reset(form) {
                  True -> form_reset(form)
                  False -> Nil
                }
              }
            }
          Error(_) -> Nil
        }
      })
  }
}

fn should_reset(form: DomForm) -> Bool {
  case dataset_get(form, "reset") {
    "" -> form_has_class(form, "add-form")
    _ -> True
  }
}
