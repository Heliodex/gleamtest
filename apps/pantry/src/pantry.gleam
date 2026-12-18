//// The Gleam counterpart of the wt pantry example: a server-only shared pantry inventory. Form posts answer with just the items fragment when the request carries the `HX-Request` header (the inline script in the head sends it) and with the full page otherwise, so the same endpoints work with and without JavaScript.

import gleam/http.{Get, Post}
import gleam/http/request.{type Request}
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, Some}
import gleam/result
import gleam/string
import gleam/uri
import glite.{type Connection}
import glite/config
import glite/decode as row
import glite/error as glite_error
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import mist.{type Connection as HttpConnection}
import simplifile
import ssr_shell

const db_path = "data/pantry.db"

const port = 4104

const schema_version = 1

const max_quantity = 9999

const max_name_length = 80

/// One item on the shelves. `quantity <= threshold` counts as low stock.
pub type Item {
  Item(id: Int, name: String, shelf: String, quantity: Int, threshold: Int)
}

/// Create the schema if needed: a fresh database gets the table and `user_version` 1, while a version 1 database keeps its items and only has the table creation repeated harmlessly. Any other version panics, because a server must not guess at a schema it does not understand.
pub fn migrate(connection: Connection) -> Nil {
  case glite.user_version(connection) {
    Ok(0) -> {
      create_schema(connection)
      let assert Ok(_) = glite.set_user_version(connection, schema_version)
        as "pantry: could not set schema version"
      Nil
    }
    Ok(1) -> create_schema(connection)
    Ok(version) ->
      panic as {
        "pantry: unsupported schema version " <> int.to_string(version)
      }
    Error(error) ->
      panic as { "pantry: could not read schema version: " <> db_error(error) }
  }
}

fn create_schema(connection: Connection) -> Nil {
  let assert Ok(_) =
    glite.exec_script(
      connection,
      "CREATE TABLE IF NOT EXISTS items (
         id INTEGER PRIMARY KEY AUTOINCREMENT,
         name TEXT NOT NULL,
         shelf TEXT NOT NULL,
         quantity INTEGER NOT NULL,
         threshold INTEGER NOT NULL
       );",
    )
    as "pantry: could not create schema"
  Nil
}

fn db_error(error: glite_error.Error) -> String {
  glite_error.describe(error)
}

/// Rows seeded on first start, when the table is still empty. The wt original seeds nothing (a fresh pantry starts empty); these give the Gleam version something to show.
const seed_items = [
  #("Coffee", "Dry goods", 2, 1),
  #("Oats", "Dry goods", 1, 1),
  #("Tea", "Dry goods", 5, 1),
  #("Milk", "Fridge", 1, 1),
  #("Eggs", "Fridge", 6, 2),
  #("Frozen peas", "Freezer", 3, 1),
]

/// Seed a few items, but only when the table is still empty, so a restart never duplicates them.
pub fn seed_if_empty(connection: Connection) -> Result(Nil, String) {
  case list_items(connection, "", False) {
    Ok([]) ->
      list.fold(seed_items, Ok(Nil), fn(acc, seed) {
        let #(name, shelf, quantity, threshold) = seed
        case acc {
          Ok(Nil) ->
            case add_item(connection, name, shelf, quantity, threshold) {
              Ok(_) -> Ok(Nil)
              Error(message) -> Error(message)
            }
          Error(message) -> Error(message)
        }
      })
    Ok(_) -> Ok(Nil)
    Error(message) -> Error(message)
  }
}

/// List items, optionally narrowed to a case-insensitive name search and (when `low_only`) to items at or below their threshold, ordered by shelf and then name.
pub fn list_items(
  connection: Connection,
  search: String,
  low_only: Bool,
) -> Result(List(Item), String) {
  let item_decoder = {
    use id <- row.element(0, row.int)
    use name <- row.element(1, row.text)
    use shelf <- row.element(2, row.text)
    use quantity <- row.element(3, row.int)
    use threshold <- row.element(4, row.int)
    row.success(Item(id:, name:, shelf:, quantity:, threshold:))
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT id, name, shelf, quantity, threshold FROM items
       WHERE (? = '' OR instr(lower(name), lower(?)) > 0)
       AND (? = 0 OR quantity <= threshold)
       ORDER BY shelf COLLATE NOCASE, name COLLATE NOCASE",
      [
        glite.text(search),
        glite.text(search),
        glite.int(case low_only {
          True -> 1
          False -> 0
        }),
      ],
      item_decoder,
    ),
    db_error,
  )
}

/// Store an item as given (trimming and range checks are the handler's job) and answer with it, id included.
pub fn add_item(
  connection: Connection,
  name: String,
  shelf: String,
  quantity: Int,
  threshold: Int,
) -> Result(Item, String) {
  case
    glite.query_one(
      connection,
      "INSERT INTO items (name, shelf, quantity, threshold) VALUES (?, ?, ?, ?) RETURNING id",
      [
        glite.text(name),
        glite.text(shelf),
        glite.int(quantity),
        glite.int(threshold),
      ],
      row.single(row.int),
    )
  {
    Ok(id) -> Ok(Item(id:, name:, shelf:, quantity:, threshold:))
    Error(error) -> Error(db_error(error))
  }
}

/// Add `delta` to an item's quantity, clamped at 0 by the SQL itself so concurrent steppers cannot drive it negative.
pub fn adjust_item(
  connection: Connection,
  id: Int,
  delta: Int,
) -> Result(Nil, String) {
  case
    glite.exec(
      connection,
      "UPDATE items SET quantity = max(quantity + ?, 0) WHERE id = ?",
      [glite.int(delta), glite.int(id)],
    )
  {
    Ok(1) -> Ok(Nil)
    Ok(_) -> Error("no item with that id")
    Error(error) -> Error(db_error(error))
  }
}

/// Remove an item by id.
pub fn delete_item(connection: Connection, id: Int) -> Result(Nil, String) {
  case
    glite.exec(connection, "DELETE FROM items WHERE id = ?", [glite.int(id)])
  {
    Ok(1) -> Ok(Nil)
    Ok(_) -> Error("no item with that id")
    Error(error) -> Error(db_error(error))
  }
}

fn is_low(item: Item) -> Bool {
  item.quantity <= item.threshold
}

/// Group an already shelf-and-name-ordered list into consecutive runs of equal shelf, in first-seen order.
fn group_by_shelf(items: List(Item)) -> List(#(String, List(Item))) {
  case items {
    [] -> []
    [head_item, ..rest] -> {
      let #(same, different) =
        list.partition(rest, fn(item) { item.shelf == head_item.shelf })
      [#(head_item.shelf, [head_item, ..same]), ..group_by_shelf(different)]
    }
  }
}

fn item_view(item: Item, search: String, low_only: Bool) -> Element(a) {
  let filter_value = case low_only {
    True -> "low"
    False -> "all"
  }
  let hidden_fields = [
    html.input([
      attribute.type_("hidden"),
      attribute.name("q"),
      attribute.value(search),
    ]),
    html.input([
      attribute.type_("hidden"),
      attribute.name("filter"),
      attribute.value(filter_value),
    ]),
  ]
  let stepper = fn(delta: String, label: String, text: String) {
    html.form(
      [
        attribute.method("post"),
        attribute.action("/items/" <> int.to_string(item.id) <> "/adjust"),
      ],
      list.append(
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name("delta"),
            attribute.value(delta),
          ]),
          ..hidden_fields
        ],
        [
          html.button(
            [
              attribute.type_("submit"),
              attribute.class("button stepper"),
              attribute.aria_label(label),
            ],
            [html.text(text)],
          ),
        ],
      ),
    )
  }
  let low_badge = case is_low(item) {
    True -> [html.span([attribute.class("badge")], [html.text("low")])]
    False -> []
  }
  html.li(
    [
      attribute.class(case is_low(item) {
        True -> "item low"
        False -> "item"
      }),
    ],
    [
      html.div([attribute.class("item-copy")], [
        html.div([attribute.class("item-heading")], [
          html.span([attribute.class("item-name")], [html.text(item.name)]),
          ..low_badge
        ]),
        html.p([attribute.class("item-meta")], [
          html.text(
            int.to_string(item.quantity)
            <> " · top up at "
            <> int.to_string(item.threshold),
          ),
        ]),
      ]),
      html.div([attribute.class("item-actions")], [
        stepper("-1", "Use one " <> item.name, "-"),
        stepper("1", "Add one " <> item.name, "+"),
        html.form(
          [
            attribute.method("post"),
            attribute.action("/items/" <> int.to_string(item.id) <> "/delete"),
            attribute.data(
              "confirm",
              "Remove " <> item.name <> " from the pantry?",
            ),
          ],
          list.append(hidden_fields, [
            html.button(
              [
                attribute.type_("submit"),
                attribute.class("button remove"),
              ],
              [html.text("Remove")],
            ),
          ]),
        ),
      ]),
    ],
  )
}

fn shelf_section(
  shelf: String,
  items: List(Item),
  search: String,
  low_only: Bool,
) -> Element(a) {
  html.section([attribute.class("shelf")], [
    html.h2([], [
      html.span([], [html.text(shelf)]),
      html.small([], [html.text(int.to_string(list.length(items)))]),
    ]),
    html.ul(
      [attribute.class("items")],
      list.map(items, fn(item) { item_view(item, search, low_only) }),
    ),
  ])
}

/// The swappable fragment: summary counts, any error notice, and the shelves. This is the content of `#pantry`, both inside the full page and on its own.
fn fragment_view(
  items: List(Item),
  search: String,
  low_only: Bool,
  error: Option(String),
) -> Element(a) {
  let total = list.length(items)
  let low_count =
    list.fold(items, 0, fn(count, item) {
      case is_low(item) {
        True -> count + 1
        False -> count
      }
    })
  let error_view = case error {
    Some(message) -> [
      html.p([attribute.class("notice error"), attribute.role("alert")], [
        html.text(message),
      ]),
    ]
    option.None -> []
  }
  let listing = case items {
    [] ->
      element.fragment([
        html.section([attribute.class("empty")], [
          html.h2([], [
            html.text(case search, low_only {
              _, True -> "Everything is stocked"
              "", False -> "An empty pantry"
              _, False -> "No matches"
            }),
          ]),
          html.p([], [
            html.text(case search, low_only {
              "", True -> "No item is at or below its threshold."
              "", False ->
                "Add the first thing above and the shelves will fill in."
              _, _ -> "Nothing on the shelves matches that search."
            }),
          ]),
        ]),
      ])
    _ ->
      element.fragment(
        list.map(group_by_shelf(items), fn(group) {
          let #(shelf, shelf_items) = group
          shelf_section(shelf, shelf_items, search, low_only)
        }),
      )
  }
  element.fragment([
    html.section([attribute.class("summary"), attribute.aria_live("polite")], [
      html.div([attribute.class("summary-stat")], [
        html.strong([], [html.text(int.to_string(total))]),
        html.text(case total {
          1 -> " item on the shelves"
          _ -> " items on the shelves"
        }),
      ]),
      html.div(
        [
          attribute.class(case low_count > 0 {
            True -> "summary-stat warning"
            False -> "summary-stat good"
          }),
        ],
        [
          html.strong([], [html.text(int.to_string(low_count))]),
          html.text(case low_count {
            1 -> " item needs a top-up"
            _ -> " items need a top-up"
          }),
        ],
      ),
      ..error_view
    ]),
    listing,
  ])
}

fn page_view(
  items: List(Item),
  search: String,
  low_only: Bool,
  error: Option(String),
) -> Element(a) {
  html.main([attribute.class("shell")], [
    html.header([attribute.class("masthead")], [
      html.h1([], [html.text("Pantry")]),
      html.p([attribute.class("lede")], [
        html.text(
          "A tiny shared inventory. Every button is a server request; every response is a slice of HTML. No client framework, no JSON round-trip.",
        ),
      ]),
    ]),
    html.section(
      [attribute.class("toolbar"), attribute.aria_label("Pantry controls")],
      [
        html.form(
          [
            attribute.class("filters"),
            attribute.method("get"),
            attribute.action("/"),
          ],
          [
            html.label([], [
              html.text("Search the shelves "),
              html.input([
                attribute.type_("search"),
                attribute.name("q"),
                attribute.value(search),
                attribute.placeholder("Coffee, oats, milk…"),
                attribute.autocomplete("off"),
              ]),
            ]),
            html.label([], [
              html.text("Show "),
              html.select([attribute.name("filter")], [
                html.option(
                  [
                    attribute.value("all"),
                    attribute.selected(!low_only),
                  ],
                  "Everything",
                ),
                html.option(
                  [
                    attribute.value("low"),
                    attribute.selected(low_only),
                  ],
                  "Low stock only",
                ),
              ]),
            ]),
            html.button(
              [attribute.type_("submit"), attribute.class("button ghost")],
              [html.text("Filter")],
            ),
          ],
        ),
        html.form(
          [
            attribute.class("add-form"),
            attribute.method("post"),
            attribute.action("/items"),
          ],
          [
            html.label([], [
              html.text("New item "),
              html.input([
                attribute.name("name"),
                attribute.required(True),
                attribute.maxlength(max_name_length),
                attribute.placeholder("What did you bring home?"),
                attribute.autocomplete("off"),
              ]),
            ]),
            html.label([], [
              html.text("Shelf "),
              html.input([
                attribute.name("shelf"),
                attribute.placeholder("Fridge"),
                attribute.autocomplete("off"),
              ]),
            ]),
            html.label([], [
              html.text("Qty "),
              html.input([
                attribute.type_("number"),
                attribute.name("quantity"),
                attribute.value("1"),
                attribute.min("0"),
                attribute.max(int.to_string(max_quantity)),
              ]),
            ]),
            html.label([], [
              html.text("Low at "),
              html.input([
                attribute.type_("number"),
                attribute.name("threshold"),
                attribute.value("1"),
                attribute.min("0"),
                attribute.max(int.to_string(max_quantity)),
              ]),
            ]),
            html.button(
              [attribute.type_("submit"), attribute.class("button primary")],
              [html.text("Add")],
            ),
          ],
        ),
      ],
    ),
    html.div([attribute.id("pantry")], [
      fragment_view(items, search, low_only, error),
    ]),
    html.footer([attribute.class("foot")], [
      html.text(
        "Rendered by Gleam on the server, swapped by a small inline script.",
      ),
    ]),
  ])
}

fn page_css() -> String {
  string.join(
    [
      "body { font-family: system-ui, sans-serif; margin: 2rem auto; max-width: 44rem; padding: 0 1rem; }",
      ".filters, .add-form { display: flex; flex-wrap: wrap; gap: 0.5rem; align-items: end; margin-bottom: 1rem; }",
      ".item { display: flex; justify-content: space-between; gap: 1rem; padding: 0.5rem 0; border-bottom: 1px solid #ddd; }",
      ".item.low { background: #fff7e6; }",
      ".item-actions { display: flex; gap: 0.25rem; }",
      ".item-actions form { margin: 0; }",
      ".badge { background: #b45309; color: #fff; border-radius: 0.5rem; padding: 0 0.4rem; font-size: 0.75rem; }",
      ".notice.error { color: #b91c1c; }",
    ],
    "\n",
  )
}

// The whole client: intercept form submits and search typing, ask the server with the HX-Request header, and swap the answer into #pantry. Without JavaScript every form still posts normally and the server answers with the full page.
fn swap_js() -> String {
  string.join(
    [
      "let timer = null;",
      "async function swap(url, options, form) {",
      "  const pantry = document.getElementById('pantry');",
      "  if (!pantry) return;",
      "  try {",
      "    const res = await fetch(url, Object.assign({}, options || {}, {",
      "      headers: { 'HX-Request': 'true' }",
      "    }));",
      "    if (!res.ok) return;",
      "    pantry.innerHTML = await res.text();",
      "    if (form) form.reset();",
      "  } catch (e) {",
      "    return;",
      "  }",
      "}",
      "function searchUrl() {",
      "  const q = document.querySelector('input[name=\"q\"]').value;",
      "  const f = document.querySelector('select[name=\"filter\"]').value;",
      "  return '/items?q=' + encodeURIComponent(q) + '&filter=' + encodeURIComponent(f);",
      "}",
      "document.addEventListener('input', function (e) {",
      "  if (e.target.name !== 'q') return;",
      "  clearTimeout(timer);",
      "  timer = setTimeout(function () { swap(searchUrl()); }, 250);",
      "});",
      "document.addEventListener('change', function (e) {",
      "  if (e.target.name === 'filter') swap(searchUrl());",
      "});",
      "document.addEventListener('submit', function (e) {",
      "  const form = e.target;",
      "  if (form.dataset.confirm && !window.confirm(form.dataset.confirm)) {",
      "    e.preventDefault();",
      "    return;",
      "  }",
      "  e.preventDefault();",
      "  if (form.classList.contains('filters')) {",
      "    swap(searchUrl());",
      "    return;",
      "  }",
      "  const options = {",
      "    method: 'POST',",
      "    body: new URLSearchParams(new FormData(form))",
      "  };",
      "  swap(form.action, options, form.classList.contains('add-form') ? form : null);",
      "});",
    ],
    "\n",
  )
}

fn full_page(
  items: List(Item),
  search: String,
  low_only: Bool,
  error: Option(String),
) -> String {
  ssr_shell.page_shell_with_head(
    "Pantry",
    "",
    "",
    json.object([]),
    page_view(items, search, low_only, error),
    [html.style([], page_css()), html.script([], swap_js())],
  )
}

fn field_string(fields: List(#(String, String)), name: String) -> String {
  list.key_find(fields, name) |> result.unwrap("")
}

/// Read an integer form field: blank or missing falls back, anything else must parse and sit between 0 and 9999.
fn field_quantity(
  fields: List(#(String, String)),
  name: String,
  fallback: Int,
) -> Result(Int, Nil) {
  case string.trim(field_string(fields, name)) {
    "" -> Ok(fallback)
    text ->
      case int.parse(text) {
        Ok(parsed) ->
          case parsed >= 0 && parsed <= max_quantity {
            True -> Ok(parsed)
            False -> Error(Nil)
          }
        Error(_) -> Error(Nil)
      }
  }
}

/// Whether this request wants the fragment: any `HX-Request` header (the inline script always sends `true`; `curl` probes can too).
fn is_hx_request(req: Request(HttpConnection)) -> Bool {
  case request.get_header(req, "hx-request") {
    Ok(_) -> True
    Error(_) -> False
  }
}

fn search_params(fields: List(#(String, String))) -> #(String, Bool) {
  #(
    string.trim(field_string(fields, "q")),
    field_string(fields, "filter") == "low",
  )
}

/// Render after a post (or a get): the fragment for HX requests, the full page otherwise, with any error shown as a notice instead of failing the request.
fn render_response(
  connection: Connection,
  is_hx: Bool,
  search: String,
  low_only: Bool,
  error: Option(String),
) {
  let #(items, load_error) = case list_items(connection, search, low_only) {
    Ok(items) -> #(items, option.None)
    Error(message) -> #([], Some("Could not load the pantry: " <> message))
  }
  let combined_error = case error, load_error {
    Some(message), _ -> Some(message)
    option.None, _ -> load_error
  }
  let body = case is_hx {
    True ->
      fragment_view(items, search, low_only, combined_error)
      |> element.to_string
    False -> full_page(items, search, low_only, combined_error)
  }
  ssr_shell.string_response(200, body, [
    #("Content-Type", "text/html; charset=utf-8"),
  ])
}

fn handle_get_page(connection: Connection, req: Request(HttpConnection)) {
  let query = option.unwrap(req.query, "")
  let fields = case uri.parse_query(query) {
    Ok(parsed) -> parsed
    Error(_) -> []
  }
  let #(search, low_only) = search_params(fields)
  // /items always answers with the fragment; / answers with the fragment only to HX requests and the full page otherwise.
  let is_hx = case req.path {
    "/items" -> True
    _ -> is_hx_request(req)
  }
  render_response(connection, is_hx, search, low_only, option.None)
}

fn handle_add(connection: Connection, req: Request(HttpConnection)) {
  ssr_shell.handle_form_with_request(req, fn(req, fields) {
    let is_hx = is_hx_request(req)
    let name = string.trim(field_string(fields, "name"))
    let shelf = case string.trim(field_string(fields, "shelf")) {
      "" -> "Other"
      trimmed -> trimmed
    }
    let outcome = case
      field_quantity(fields, "quantity", 1),
      field_quantity(fields, "threshold", 1)
    {
      Error(_), _ -> Error("Quantity must be a whole number between 0 and 9999")
      _, Error(_) ->
        Error("Threshold must be a whole number between 0 and 9999")
      Ok(quantity), Ok(threshold) ->
        case name {
          "" -> Error("Give the item a name")
          _ ->
            case string.length(name) > max_name_length {
              True -> Error("Keep the name under 80 characters")
              False ->
                result.map_error(
                  add_item(connection, name, shelf, quantity, threshold),
                  fn(message) { "Could not add that item: " <> message },
                )
                |> result.map(fn(_) { Nil })
            }
        }
    }
    case outcome {
      Ok(Nil) ->
        Ok(render_html_for_form(connection, is_hx, "", False, option.None))
      Error(message) ->
        Ok(render_html_for_form(connection, is_hx, "", False, Some(message)))
    }
  })
}

fn handle_adjust(
  connection: Connection,
  req: Request(HttpConnection),
  id: Int,
) {
  ssr_shell.handle_form_with_request(req, fn(req, fields) {
    let is_hx = is_hx_request(req)
    let #(search, low_only) = search_params(fields)
    let outcome = case int.parse(string.trim(field_string(fields, "delta"))) {
      Ok(delta) ->
        result.map_error(adjust_item(connection, id, delta), fn(message) {
          "Could not update that item: " <> message
        })
      Error(_) -> Error("That quantity change is not valid")
    }
    let error = case outcome {
      Ok(Nil) -> option.None
      Error(message) -> Some(message)
    }
    Ok(render_html_for_form(connection, is_hx, search, low_only, error))
  })
}

fn handle_delete(
  connection: Connection,
  req: Request(HttpConnection),
  id: Int,
) {
  ssr_shell.handle_form_with_request(req, fn(req, fields) {
    let is_hx = is_hx_request(req)
    let #(search, low_only) = search_params(fields)
    let outcome =
      result.map_error(delete_item(connection, id), fn(message) {
        "Could not remove that item: " <> message
      })
    let error = case outcome {
      Ok(Nil) -> option.None
      Error(message) -> Some(message)
    }
    Ok(render_html_for_form(connection, is_hx, search, low_only, error))
  })
}

/// The HTML half of `render_response`, for use inside `ssr_shell.handle_form` actions, which answer with a string rather than a response.
fn render_html_for_form(
  connection: Connection,
  is_hx: Bool,
  search: String,
  low_only: Bool,
  error: Option(String),
) -> String {
  let #(items, load_error) = case list_items(connection, search, low_only) {
    Ok(items) -> #(items, option.None)
    Error(message) -> #([], Some("Could not load the pantry: " <> message))
  }
  let combined_error = case error, load_error {
    Some(message), _ -> Some(message)
    option.None, _ -> load_error
  }
  case is_hx {
    True ->
      fragment_view(items, search, low_only, combined_error)
      |> element.to_string
    False -> full_page(items, search, low_only, combined_error)
  }
}

/// Parse `/items/{id}/adjust` and `/items/{id}/delete` by splitting the path; anything else is not an item action. There is no router in this stack, so the segments are matched by hand.
fn item_action(path: String) -> Result(#(Int, String), Nil) {
  case string.split(path, "/") {
    ["", "items", id_text, action] ->
      case action == "adjust" || action == "delete" {
        True ->
          case int.parse(id_text) {
            Ok(id) -> Ok(#(id, action))
            Error(_) -> Error(Nil)
          }
        False -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

fn handle_request(connection: Connection, req: Request(HttpConnection)) {
  case req.method, req.path {
    Get, "/" | Get, "" -> handle_get_page(connection, req)
    Get, "/items" -> handle_get_page(connection, req)
    Post, "/items" -> handle_add(connection, req)
    Post, path ->
      case item_action(path) {
        Ok(#(id, "adjust")) -> handle_adjust(connection, req, id)
        Ok(#(id, "delete")) -> handle_delete(connection, req, id)
        _ -> ssr_shell.string_response(404, "Not found", [])
      }
    _, _ -> ssr_shell.string_response(404, "Not found", [])
  }
}

pub fn main() {
  let assert Ok(_) = simplifile.create_directory_all("data")
    as "pantry: could not create data directory"
  let assert Ok(connection) = glite.connect(config.new(db_path))
    as "pantry: could not open database"
  migrate(connection)
  let assert Ok(_) = seed_if_empty(connection) as "pantry: could not seed items"
  ssr_shell.serve(port, fn(req) { handle_request(connection, req) })
}
