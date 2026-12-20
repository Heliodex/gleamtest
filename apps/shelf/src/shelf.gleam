//// The Gleam counterpart of the wt shelf example: a server-only app that shelves links with tags, searches them, and records a click every time a link is visited through `/go/{id}`. There is no client package, because the pages are rendered on the server and forms keep working as plain posts, progressively enhanced by the shared fragment client when JavaScript runs.

import gleam/http/request.{type Request}
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import glite.{type Connection, Database, RolledBack}
import glite/decode as row
import glite/error as glite_error
import glite/tx
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import mist.{type Connection as HttpConnection}
import sqlite_actor
import ssr_shell

const db_path = "data/shelf.db"

const port = 4105

const schema_version = 1

const page_size = 12

/// Route patterns and paths, shared by the views' links and form actions and the route table below, so a rename is made once.
const index_path = "/"

const links_path = "/links"

const link_pattern = "/links/{id}"

const delete_link_pattern = "/links/{id}/delete"

const go_pattern = "/go/{id}"

// Field names, defined once: the forms that post them, the hidden inputs that carry the browsing state, and the routes that read them all use these, so a rename cannot leave one side behind.
const query_name = "q"

const tag_name = "tag"

const page_name = "page"

const url_name = "url"

const title_name = "title"

const tags_name = "tags"

const description_name = "description"

const added_name = "added"

const deleted_name = "deleted"

const id_name = "id"

/// Where the built fragment client tree is served from (see **scripts/build_fragment_client.sh**), relative to this package directory.
const fragment_client_dir =
  "../../packages/fragment_client/build/dev/javascript/"

/// A link as shown on the shelf, with its tags, click count, and last click.
pub type LinkCard {
  LinkCard(
    id: Int,
    url: String,
    title: String,
    description: String,
    created_at: String,
    tags: List(String),
    clicks: Int,
    last_clicked_at: Option(String),
  )
}

/// A tag with the number of links carrying it.
pub type TagCount {
  TagCount(tag: String, count: Int)
}

/// The number of clicks on one calendar day, as `YYYY-MM-DD`.
pub type DayCount {
  DayCount(day: String, count: Int)
}

/// Everything the detail page needs for one link: the link itself, its 30 most recent click timestamps, and its per-day click counts for the last 14 days.
pub type LinkDetail {
  LinkDetail(link: LinkCard, clicks: List(String), days: List(DayCount))
}

fn db_error(error: glite_error.Error) -> String {
  glite_error.describe(error)
}

pub fn migrate(connection: Connection) -> Nil {
  let assert Ok(_) =
    sqlite_actor.migrate(connection, [#(schema_version, schema_sql())])
    as "shelf: migration failed"
  Nil
}

fn schema_sql() -> String {
  "CREATE TABLE IF NOT EXISTS links (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     url TEXT NOT NULL,
     title TEXT NOT NULL,
     description TEXT NOT NULL DEFAULT '',
     created_at TEXT NOT NULL
   );
   CREATE TABLE IF NOT EXISTS tags (
     link_id INTEGER NOT NULL REFERENCES links(id) ON DELETE CASCADE,
     tag TEXT NOT NULL,
     PRIMARY KEY (link_id, tag)
   );
   CREATE TABLE IF NOT EXISTS clicks (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     link_id INTEGER NOT NULL REFERENCES links(id) ON DELETE CASCADE,
     clicked_at TEXT NOT NULL
   );
   CREATE INDEX IF NOT EXISTS tags_tag_idx ON tags(tag);
   CREATE INDEX IF NOT EXISTS clicks_link_idx ON clicks(link_id, clicked_at);"
}

/// Normalise 1 tag: trim it, lowercase it, and strip a leading `#`.
pub fn normalise_tag(tag: String) -> String {
  let lowered = tag |> string.trim |> string.lowercase
  case string.starts_with(lowered, "#") {
    True -> string.slice(lowered, 1, string.length(lowered) - 1)
    False -> lowered
  }
}

/// Normalise a list of tags: normalise each 1, drop the empties, remove the duplicates, and sort them.
pub fn normalise_tags(tags: List(String)) -> List(String) {
  list.fold(tags, [], fn(acc, tag) {
    case normalise_tag(tag) {
      "" -> acc
      normalised ->
        case list.contains(acc, normalised) {
          True -> acc
          False -> [normalised, ..acc]
        }
    }
  })
  |> list.sort(string.compare)
}

fn split_tags(raw: String) -> List(String) {
  case raw {
    "" -> []
    _ -> string.split(raw, ",") |> list.sort(string.compare)
  }
}

fn link_card_decoder() {
  use id <- row.element(0, row.int)
  use url <- row.element(1, row.text)
  use title <- row.element(2, row.text)
  use description <- row.element(3, row.text)
  use created_at <- row.element(4, row.text)
  use clicks <- row.element(5, row.int)
  use last_clicked_at <- row.element(6, row.optional(row.text))
  use raw_tags <- row.element(7, row.text)
  row.success(LinkCard(
    id:,
    url:,
    title:,
    description:,
    created_at:,
    tags: split_tags(raw_tags),
    clicks:,
    last_clicked_at:,
  ))
}

const link_columns =
  "l.id, l.url, l.title, l.description, l.created_at,
  (SELECT COUNT(*) FROM clicks c WHERE c.link_id = l.id) AS clicks,
  (SELECT MAX(c.clicked_at) FROM clicks c WHERE c.link_id = l.id) AS last_clicked_at,
  COALESCE((SELECT group_concat(t.tag, ',') FROM tags t WHERE t.link_id = l.id), '') AS tags"

const link_filter =
  "WHERE (? = '' OR instr(lower(l.title), lower(?)) > 0
  OR instr(lower(l.url), lower(?)) > 0 OR instr(lower(l.description), lower(?)) > 0)
  AND (? = '' OR EXISTS (SELECT 1 FROM tags t WHERE t.link_id = l.id AND t.tag = ?))"

fn filter_params(search: String, tag: String) -> List(glite.Param) {
  [
    glite.text(search),
    glite.text(search),
    glite.text(search),
    glite.text(search),
    glite.text(tag),
    glite.text(tag),
  ]
}

/// List 1 page of links matching `search` (in the title, URL, or description) and `tag`, newest first, together with the total number of matches. The page is clamped to at least 1 and at most the last page.
pub fn list_links(
  connection: Connection,
  search: String,
  tag: String,
  page: Int,
  size: Int,
) -> Result(#(List(LinkCard), Int), String) {
  let size = case size < 1 {
    True -> page_size
    False -> size
  }
  use total <- result.try(result.map_error(
    glite.query_one(
      connection,
      "SELECT COUNT(*) FROM links l " <> link_filter,
      filter_params(search, tag),
      row.single(row.int),
    ),
    db_error,
  ))
  let pages = int.max(1, { total + size - 1 } / size)
  let page = int.min(int.max(page, 1), pages)
  let offset = { page - 1 } * size
  use links <- result.try(result.map_error(
    glite.query(
      connection,
      "SELECT "
        <> link_columns
        <> " FROM links l "
        <> link_filter
        <> " ORDER BY l.created_at DESC, l.id DESC LIMIT ? OFFSET ?",
      list.append(filter_params(search, tag), [
        glite.int(size),
        glite.int(offset),
      ]),
      link_card_decoder(),
    ),
    db_error,
  ))
  Ok(#(links, total))
}

/// List the tag counts for links matching `search`, most used first, at most 50 tags. The `search` filter matches the title, URL, or description, as in `list_links`, though there is no tag filter here so every tag stays reachable.
pub fn list_tags(
  connection: Connection,
  search: String,
) -> Result(List(TagCount), String) {
  let decoder = {
    use tag <- row.element(0, row.text)
    use count <- row.element(1, row.int)
    row.success(TagCount(tag:, count:))
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT t.tag, COUNT(*) AS count FROM tags t
         JOIN links l ON l.id = t.link_id
         WHERE (? = '' OR instr(lower(l.title), lower(?)) > 0
           OR instr(lower(l.url), lower(?)) > 0 OR instr(lower(l.description), lower(?)) > 0)
         GROUP BY t.tag ORDER BY count DESC, t.tag ASC LIMIT 50",
      [
        glite.text(search),
        glite.text(search),
        glite.text(search),
        glite.text(search),
      ],
      decoder,
    ),
    db_error,
  )
}

fn insert_tags(
  tx: tx.Tx,
  link_id: Int,
  tags: List(String),
) -> Result(Nil, String) {
  case tags {
    [] -> Ok(Nil)
    [tag, ..rest] -> {
      use _ <- result.try(result.map_error(
        tx.exec(tx, "INSERT INTO tags (link_id, tag) VALUES (?, ?)", [
          glite.int(link_id),
          glite.text(tag),
        ]),
        db_error,
      ))
      insert_tags(tx, link_id, rest)
    }
  }
}

/// Store a new link and its normalised tags in 1 immediate transaction, so the link and its tags commit or roll back together. The `created_at` is the current time.
pub fn create_link(
  connection: Connection,
  url: String,
  title: String,
  description: String,
  tags: List(String),
) -> Result(LinkCard, String) {
  let created_at = ssr_shell.now_rfc3339()
  let tags = normalise_tags(tags)
  let outcome =
    glite.transaction(connection, glite.Immediate, fn(tx) {
      use id <- result.try(result.map_error(
        tx.query_one(
          tx,
          "INSERT INTO links (url, title, description, created_at) VALUES (?, ?, ?, ?) RETURNING id",
          [
            glite.text(url),
            glite.text(title),
            glite.text(description),
            glite.text(created_at),
          ],
          row.single(row.int),
        ),
        db_error,
      ))
      use _ <- result.try(insert_tags(tx, id, tags))
      Ok(LinkCard(
        id:,
        url:,
        title:,
        description:,
        created_at:,
        tags:,
        clicks: 0,
        last_clicked_at: None,
      ))
    })
  case outcome {
    Ok(card) -> Ok(card)
    Error(RolledBack(message)) -> Error(message)
    Error(Database(error)) -> Error(db_error(error))
  }
}

/// Delete a link and, explicitly, its tags and clicks too – the foreign key cascade would do it, though the explicit deletes keep the intent obvious.
pub fn delete_link(connection: Connection, id: Int) -> Result(Nil, String) {
  use _ <- result.try(result.map_error(
    glite.exec(connection, "DELETE FROM tags WHERE link_id = ?", [glite.int(id)]),
    db_error,
  ))
  use _ <- result.try(result.map_error(
    glite.exec(connection, "DELETE FROM clicks WHERE link_id = ?", [
      glite.int(id),
    ]),
    db_error,
  ))
  result.map_error(
    glite.exec(connection, "DELETE FROM links WHERE id = ?", [glite.int(id)]),
    db_error,
  )
  |> result.map(fn(_) { Nil })
}

/// Record a click on a link at `at`, returning whether the link was found. A missing link records nothing and returns `Ok(False)`.
pub fn record_click(
  connection: Connection,
  link_id: Int,
  at: String,
) -> Result(Bool, String) {
  let outcome =
    glite.transaction(connection, glite.Immediate, fn(tx) {
      use found <- result.try(result.map_error(
        tx.query_exists(tx, "SELECT 1 FROM links WHERE id = ?", [
          glite.int(link_id),
        ]),
        db_error,
      ))
      case found {
        False -> Ok(False)
        True -> {
          use _ <- result.try(result.map_error(
            tx.exec(
              tx,
              "INSERT INTO clicks (link_id, clicked_at) VALUES (?, ?)",
              [glite.int(link_id), glite.text(at)],
            ),
            db_error,
          ))
          Ok(True)
        }
      }
    })
  case outcome {
    Ok(found) -> Ok(found)
    Error(RolledBack(message)) -> Error(message)
    Error(Database(error)) -> Error(db_error(error))
  }
}

/// Load the detail for 1 link: the link itself, its 30 most recent click timestamps, and its per-day click counts over the last 14 days, oldest day first. Returns `Ok(None)` when there is no such link.
pub fn link_detail(
  connection: Connection,
  id: Int,
) -> Result(Option(LinkDetail), String) {
  use link <- result.try(result.map_error(
    glite.query_optional(
      connection,
      "SELECT " <> link_columns <> " FROM links l WHERE l.id = ?",
      [glite.int(id)],
      link_card_decoder(),
    ),
    db_error,
  ))
  case link {
    None -> Ok(None)
    Some(link) -> {
      let click_decoder = {
        use clicked_at <- row.element(0, row.text)
        row.success(clicked_at)
      }
      use clicks <- result.try(result.map_error(
        glite.query(
          connection,
          "SELECT clicked_at FROM clicks WHERE link_id = ?
             ORDER BY clicked_at DESC, id DESC LIMIT 30",
          [glite.int(id)],
          click_decoder,
        ),
        db_error,
      ))
      let day_decoder = {
        use day <- row.element(0, row.text)
        use count <- row.element(1, row.int)
        row.success(DayCount(day:, count:))
      }
      use days <- result.try(result.map_error(
        glite.query(
          connection,
          "SELECT substr(clicked_at, 1, 10) AS day, COUNT(*) AS count
             FROM clicks WHERE link_id = ? GROUP BY day
             ORDER BY day DESC LIMIT 14",
          [glite.int(id)],
          day_decoder,
        ),
        db_error,
      ))
      Ok(Some(LinkDetail(link:, clicks:, days: list.reverse(days))))
    }
  }
}

/// Seed 4 demo links with tags and a few clicks at fixed past timestamps, but only when the links table is empty, so a second call adds nothing.
pub fn seed(connection: Connection) -> Result(Nil, String) {
  use count <- result.try(result.map_error(
    glite.query_one(
      connection,
      "SELECT COUNT(*) FROM links",
      [],
      row.single(row.int),
    ),
    db_error,
  ))
  case count > 0 {
    True -> Ok(Nil)
    False -> {
      let outcome =
        glite.transaction(connection, glite.Immediate, fn(tx) {
          use _ <- result.try(
            seed_link(
              tx,
              "https://wasmtime.dev",
              "Wasmtime",
              "Fast, secure, and configurable WebAssembly runtime.",
              "2026-01-02T09:00:00Z",
              ["wasm", "runtime"],
              [
                "2026-01-03T10:00:00Z",
                "2026-01-05T11:00:00Z",
                "2026-01-05T15:00:00Z",
                "2026-01-09T08:00:00Z",
              ],
            ),
          )
          use _ <- result.try(
            seed_link(
              tx,
              "https://wasi.dev",
              "WASI",
              "The WebAssembly System Interface.",
              "2026-01-04T09:00:00Z",
              ["wasm", "wasi"],
              ["2026-01-06T10:00:00Z", "2026-01-10T12:00:00Z"],
            ),
          )
          use _ <- result.try(
            seed_link(
              tx,
              "https://go.dev",
              "The Go Programming Language",
              "Build fast, reliable, and efficient software.",
              "2026-01-06T09:00:00Z",
              ["go", "language"],
              [
                "2026-01-07T10:00:00Z",
                "2026-01-07T18:00:00Z",
                "2026-01-12T09:30:00Z",
              ],
            ),
          )
          seed_link(
            tx,
            "https://sqlite.org",
            "SQLite",
            "Small, fast, self-contained SQL database.",
            "2026-01-08T09:00:00Z",
            ["sqlite", "database"],
            ["2026-01-13T14:00:00Z"],
          )
        })
      case outcome {
        Ok(_) -> Ok(Nil)
        Error(RolledBack(message)) -> Error(message)
        Error(Database(error)) -> Error(db_error(error))
      }
    }
  }
}

fn seed_link(
  tx: tx.Tx,
  url: String,
  title: String,
  description: String,
  created_at: String,
  tags: List(String),
  clicks: List(String),
) -> Result(Nil, String) {
  use id <- result.try(result.map_error(
    tx.query_one(
      tx,
      "INSERT INTO links (url, title, description, created_at) VALUES (?, ?, ?, ?) RETURNING id",
      [
        glite.text(url),
        glite.text(title),
        glite.text(description),
        glite.text(created_at),
      ],
      row.single(row.int),
    ),
    db_error,
  ))
  use _ <- result.try(insert_tags(tx, id, tags))
  insert_clicks(tx, id, clicks)
}

fn insert_clicks(
  tx: tx.Tx,
  link_id: Int,
  clicks: List(String),
) -> Result(Nil, String) {
  case clicks {
    [] -> Ok(Nil)
    [at, ..rest] -> {
      use _ <- result.try(result.map_error(
        tx.exec(tx, "INSERT INTO clicks (link_id, clicked_at) VALUES (?, ?)", [
          glite.int(link_id),
          glite.text(at),
        ]),
        db_error,
      ))
      insert_clicks(tx, link_id, rest)
    }
  }
}

fn text_response(status: Int, body: String) {
  ssr_shell.string_response(status, body, [
    #("Content-Type", "text/plain; charset=utf-8"),
  ])
}

fn html_response(status: Int, body: String) {
  ssr_shell.string_response(status, body, [
    #("Content-Type", "text/html; charset=utf-8"),
  ])
}

// The browsing state the index keeps in its URL, and in every form that re-renders it. Each field is read with its default, and written only when it differs from that default, so the URL stays short.
type Browse {
  Browse(q: String, tag: String, page: Int)
}

fn query_field() -> ssr_shell.Field(String) {
  ssr_shell.text_field(query_name, "")
}

fn tag_field() -> ssr_shell.Field(String) {
  ssr_shell.text_field(tag_name, "")
}

fn page_field() -> ssr_shell.Field(Int) {
  ssr_shell.int_field(page_name, 1)
}

fn id_field() -> ssr_shell.Field(Int) {
  ssr_shell.int_field(id_name, -1)
}

/// Read the browsing state from query or form fields. The search is trimmed and the tag normalised, as the index always has been.
fn browse_from(params: List(#(String, String))) -> Browse {
  Browse(
    q: string.trim(ssr_shell.read(query_field(), params)),
    tag: normalise_tag(ssr_shell.read(tag_field(), params)),
    page: ssr_shell.read(page_field(), params),
  )
}

/// Build the index URL preserving `q` and `tag`, with `page` included from page 2 onwards.
fn page_url(q: String, tag: String, page: Int) -> String {
  ssr_shell.url(
    index_path,
    list.flatten([
      ssr_shell.write(query_field(), q),
      ssr_shell.write(tag_field(), tag),
      ssr_shell.write(page_field(), page),
    ]),
  )
}

fn host_of(url: String) -> String {
  let without_scheme = case string.starts_with(url, "https://") {
    True -> string.slice(url, 8, string.length(url) - 8)
    False ->
      case string.starts_with(url, "http://") {
        True -> string.slice(url, 7, string.length(url) - 7)
        False -> url
      }
  }
  case string.split(without_scheme, "/") {
    [host, ..] -> host
    [] -> without_scheme
  }
}

fn ensure_scheme(url: String) -> String {
  case string.contains(url, "://") {
    True -> url
    False -> "https://" <> url
  }
}

const css =
  "
body { margin: 16px; font-family: system-ui, sans-serif; color: #1e2527; background: #f2eee5; }
main { max-width: 960px; margin: 0 auto; }
a { color: #ad431f; }
.card, .panel { padding: 16px; margin-bottom: 12px; background: #fffdf8; border: 1px solid #dcd4c4; border-radius: 12px; }
.chips a { display: inline-block; padding: 2px 8px; margin-right: 6px; background: #dfeceb; border-radius: 999px; font-size: 0.8rem; }
.meta { font-size: 0.85rem; color: #70766f; }
.bars { display: flex; gap: 5px; align-items: flex-end; height: 110px; }
.bar { display: flex; flex-direction: column; justify-content: flex-end; align-items: center; height: 100%; font-size: 0.7rem; }
.bar span { display: block; width: 24px; min-height: 2px; background: #ad431f; }
table { border-collapse: collapse; }
td, th { padding: 6px 12px 6px 0; }
.flash { padding: 10px; margin-bottom: 12px; border-radius: 8px; }
.flash.success { background: #dfeceb; }
.flash.error { background: #fbe4de; }
input { padding: 8px; }
"

fn render_page(title: String, view: Element(Nil)) -> String {
  ssr_shell.page_shell_with_head(
    title,
    "/styles.css",
    "",
    json.object([]),
    view,
    [
      html.style([], css),
      ssr_shell.fragment_script_tag(),
    ],
  )
}

fn tag_chip(tag: String, q: String) -> Element(Nil) {
  html.a([attribute.href(page_url(q, tag, 1))], [
    html.text("#" <> tag),
  ])
}

fn link_card_view(
  card: LinkCard,
  q: String,
  tag: String,
  page: Int,
) -> Element(Nil) {
  let last_clicked = case card.last_clicked_at {
    Some(at) -> "last clicked " <> at
    None -> "never clicked"
  }
  html.article([attribute.class("card")], [
    html.h2([], [
      html.a(
        [
          attribute.href(
            ssr_shell.fill_path(link_pattern, [
              #(id_name, int.to_string(card.id)),
            ]),
          ),
        ],
        [html.text(card.title)],
      ),
    ]),
    html.p([], [html.text(host_of(card.url))]),
    html.p([], [html.text(card.description)]),
    html.p(
      [attribute.class("chips")],
      list.map(card.tags, fn(tag) { tag_chip(tag, q) }),
    ),
    html.p([attribute.class("meta")], [
      html.text(
        int.to_string(card.clicks)
        <> " clicks · "
        <> last_clicked
        <> " · added "
        <> card.created_at
        <> " · ",
      ),
      html.a(
        [
          attribute.href(
            ssr_shell.fill_path(go_pattern, [#(id_name, int.to_string(card.id))]),
          ),
        ],
        [
          html.text("visit"),
        ],
      ),
      html.text(" "),
      html.form(
        [
          attribute.method("post"),
          attribute.action(
            ssr_shell.fill_path(delete_link_pattern, [
              #(id_name, int.to_string(card.id)),
            ]),
          ),
          attribute.data("target", "#shelf"),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name(query_name),
            attribute.value(q),
          ]),
          html.input([
            attribute.type_("hidden"),
            attribute.name(tag_name),
            attribute.value(tag),
          ]),
          html.input([
            attribute.type_("hidden"),
            attribute.name(page_name),
            attribute.value(int.to_string(page)),
          ]),
          html.button([attribute.type_("submit")], [html.text("delete")]),
        ],
      ),
    ]),
  ])
}

/// The swappable part of the index: flashes, the clear-tag link, tag counts, the cards, and pagination. This is the content of `#shelf`, both inside the full page and on its own as a fragment response.
fn index_fragment_view(
  links: List(LinkCard),
  tags: List(TagCount),
  q: String,
  tag: String,
  page: Int,
  pages: Int,
  total: Int,
  added: Bool,
  deleted: Bool,
  error: String,
) -> Element(Nil) {
  let flash = fn(kind: String, message: String) -> Element(Nil) {
    html.div([attribute.class("flash " <> kind)], [html.text(message)])
  }
  let flashes = [
    case error {
      "" -> html.text("")
      _ -> flash("error", error)
    },
    case added {
      True -> flash("success", "Link added to the shelf.")
      False -> html.text("")
    },
    case deleted {
      True -> flash("success", "Link removed.")
      False -> html.text("")
    },
  ]
  let tag_list = case tags {
    [] -> [html.p([], [html.text("No tags yet.")])]
    _ ->
      list.map(tags, fn(entry) {
        html.a([attribute.href(page_url(q, entry.tag, 1))], [
          html.text("#" <> entry.tag <> " " <> int.to_string(entry.count)),
        ])
      })
  }
  let cards = case links {
    [] -> [
      html.div([attribute.class("card")], [
        html.text("No links match this view."),
      ]),
    ]
    _ -> list.map(links, fn(card) { link_card_view(card, q, tag, page) })
  }
  let prev = case page > 1 {
    True -> [
      html.a([attribute.href(page_url(q, tag, page - 1))], [
        html.text("previous"),
      ]),
    ]
    False -> []
  }
  let next = case page < pages {
    True -> [
      html.a([attribute.href(page_url(q, tag, page + 1))], [html.text("next")]),
    ]
    False -> []
  }
  let clear = case tag {
    "" -> html.text("")
    _ ->
      html.a([attribute.href(page_url(q, "", 1))], [
        html.text("tag: #" <> tag),
      ])
  }
  let pagination =
    html.p([], [
      html.text(
        int.to_string(total)
        <> " links, page "
        <> int.to_string(page)
        <> " of "
        <> int.to_string(pages)
        <> " ",
      ),
      ..prev
    ])
  element.fragment(
    list.flatten([
      flashes,
      [clear, html.h2([], [html.text("Tags")]), html.p([], tag_list)],
      cards,
      [pagination],
      next,
    ]),
  )
}

/// The full index page: the heading and the add and search forms stay put, and the fragment sits in `#shelf`, the element the fragment client swaps into.
fn index_view(
  links: List(LinkCard),
  tags: List(TagCount),
  q: String,
  tag: String,
  page: Int,
  pages: Int,
  total: Int,
  added: Bool,
  deleted: Bool,
  error: String,
) -> Element(Nil) {
  let hidden_tag = case tag {
    "" -> []
    _ -> [
      html.input([
        attribute.type_("hidden"),
        attribute.name(tag_name),
        attribute.value(tag),
      ]),
    ]
  }
  let add_form =
    html.form(
      [
        attribute.class("add-form"),
        attribute.method("post"),
        attribute.action(links_path),
        attribute.data("target", "#shelf"),
        attribute.data("reset", "true"),
      ],
      [
        html.h2([], [html.text("Add a link")]),
        html.label([], [
          html.text("URL "),
          html.input([
            attribute.name(url_name),
            attribute.type_("url"),
            attribute.placeholder("https://example.com"),
            attribute.required(True),
          ]),
        ]),
        html.label([], [
          html.text(" Title "),
          html.input([
            attribute.name(title_name),
            attribute.placeholder("Optional - falls back to the host"),
          ]),
        ]),
        html.label([], [
          html.text(" Tags "),
          html.input([
            attribute.name(tags_name),
            attribute.placeholder("wasm, reading, tools"),
          ]),
        ]),
        html.label([], [
          html.text(" Description "),
          html.input([
            attribute.name(description_name),
            attribute.placeholder("Why is it worth keeping?"),
          ]),
        ]),
        html.button([attribute.type_("submit")], [html.text("Add to shelf")]),
      ],
    )
  let search_form =
    html.form(
      [
        attribute.method("get"),
        attribute.action(index_path),
        attribute.data("target", "#shelf"),
        attribute.data("fragment-search", "true"),
      ],
      [
        html.input([
          attribute.name(query_name),
          attribute.type_("search"),
          attribute.placeholder("Search title, URL, or description"),
          attribute.value(q),
        ]),
        ..hidden_tag
      ],
    )
  html.main([], [
    html.h1([], [html.text("Link Shelf")]),
    html.p([], [
      html.text("A small, searchable shelf for the links worth keeping."),
    ]),
    add_form,
    search_form,
    html.div([attribute.id("shelf")], [
      index_fragment_view(
        links,
        tags,
        q,
        tag,
        page,
        pages,
        total,
        added,
        deleted,
        error,
      ),
    ]),
  ])
}

fn detail_view(detail: LinkDetail, q: String) -> Element(Nil) {
  let card = detail.link
  let last_clicked = case card.last_clicked_at {
    Some(at) -> at
    None -> "never"
  }
  let max_count =
    list.fold(detail.days, 0, fn(best, day) { int.max(best, day.count) })
  let bars = case detail.days {
    [] -> [html.p([], [html.text("No clicks recorded yet.")])]
    days ->
      list.map(days, fn(day) {
        let percent = case max_count > 0 {
          False -> 0
          True -> {
            let raw = day.count * 100 / max_count
            case day.count > 0 && raw < 4 {
              True -> 4
              False -> raw
            }
          }
        }
        html.div([attribute.class("bar")], [
          html.text(int.to_string(day.count)),
          html.span(
            [attribute.style("height", int.to_string(percent) <> "%")],
            [],
          ),
          html.text(case string.length(day.day) >= 10 {
            True -> string.slice(day.day, 5, 5)
            False -> day.day
          }),
        ])
      })
  }
  let click_rows = case detail.clicks {
    [] -> [html.p([], [html.text("No clicks recorded yet.")])]
    clicks ->
      list.map(clicks, fn(at) { html.tr([], [html.td([], [html.text(at)])]) })
  }
  html.main([], [
    html.a([attribute.href(index_path)], [html.text("← all links")]),
    html.section([attribute.class("card")], [
      html.p([], [html.text(host_of(card.url))]),
      html.h1([], [html.text(card.title)]),
      html.p([], [
        html.a(
          [
            attribute.href(card.url),
            attribute.rel("noopener"),
          ],
          [html.text(card.url)],
        ),
      ]),
      html.p([], [
        html.text(
          int.to_string(card.clicks)
          <> " clicks · last click "
          <> last_clicked
          <> " · added "
          <> card.created_at,
        ),
      ]),
      html.p([], [html.text(card.description)]),
      html.p(
        [attribute.class("chips")],
        list.map(card.tags, fn(tag) { tag_chip(tag, q) }),
      ),
      html.p([], [
        html.a(
          [
            attribute.href(
              ssr_shell.fill_path(go_pattern, [
                #(id_name, int.to_string(card.id)),
              ]),
            ),
          ],
          [
            html.text("Visit link"),
          ],
        ),
        html.form(
          [
            attribute.method("post"),
            attribute.action(
              ssr_shell.fill_path(delete_link_pattern, [
                #(id_name, int.to_string(card.id)),
              ]),
            ),
          ],
          [html.button([attribute.type_("submit")], [html.text("Delete")])],
        ),
      ]),
    ]),
    html.section([attribute.class("panel")], [
      html.h2([], [html.text("Last 14 days")]),
      html.div([attribute.class("bars")], bars),
    ]),
    html.section([attribute.class("panel")], [
      html.h2([], [html.text("Recent clicks")]),
      html.table([], [html.tbody([], click_rows)]),
    ]),
  ])
}

/// Load 1 page of the index: the links, the tags, the clamped page, the page count, and the total.
fn load_index(
  connection: Connection,
  q: String,
  tag: String,
  page: Int,
) -> Result(#(List(LinkCard), List(TagCount), Int, Int, Int), String) {
  case
    list_links(connection, q, tag, page, page_size),
    list_tags(connection, q)
  {
    Ok(#(links, total)), Ok(tags) -> {
      let pages = int.max(1, { total + page_size - 1 } / page_size)
      let page = int.min(int.max(page, 1), pages)
      Ok(#(links, tags, page, pages, total))
    }
    Error(message), _ -> Error("load shelf: " <> message)
    _, Error(message) -> Error("load tags: " <> message)
  }
}

/// The full index page as HTML, for native posts and page loads.
fn index_page_html(
  connection: Connection,
  q: String,
  tag: String,
  page: Int,
  added: Bool,
  deleted: Bool,
  error: String,
) -> Result(String, String) {
  case load_index(connection, q, tag, page) {
    Ok(#(links, tags, page, pages, total)) ->
      Ok(render_page(
        "Link Shelf",
        index_view(
          links,
          tags,
          q,
          tag,
          page,
          pages,
          total,
          added,
          deleted,
          error,
        ),
      ))
    Error(message) -> Error(message)
  }
}

/// The index fragment as HTML, for fragment requests from the enhanced forms.
fn index_fragment_html(
  connection: Connection,
  q: String,
  tag: String,
  page: Int,
  added: Bool,
  deleted: Bool,
  error: String,
) -> Result(String, String) {
  case load_index(connection, q, tag, page) {
    Ok(#(links, tags, page, pages, total)) ->
      Ok(
        element.to_string(index_fragment_view(
          links,
          tags,
          q,
          tag,
          page,
          pages,
          total,
          added,
          deleted,
          error,
        )),
      )
    Error(message) -> Error(message)
  }
}

fn render_index(
  connection: Connection,
  status: Int,
  q: String,
  tag: String,
  page: Int,
  added: Bool,
  deleted: Bool,
  error: String,
) {
  case index_page_html(connection, q, tag, page, added, deleted, error) {
    Ok(html) -> html_response(status, html)
    Error(message) -> text_response(500, message)
  }
}

fn render_index_fragment(
  connection: Connection,
  status: Int,
  q: String,
  tag: String,
  page: Int,
  added: Bool,
  deleted: Bool,
  error: String,
) {
  case index_fragment_html(connection, q, tag, page, added, deleted, error) {
    Ok(html) -> html_response(status, html)
    Error(message) -> text_response(500, message)
  }
}

/// The index fragment as a successful form outcome. A load failure answers plain 500 text, which the fragment client leaves unswapped.
fn form_fragment(
  connection: Connection,
  q: String,
  tag: String,
  page: Int,
  added: Bool,
  deleted: Bool,
  error: String,
) -> ssr_shell.FormOutcome {
  case index_fragment_html(connection, q, tag, page, added, deleted, error) {
    Ok(html) -> ssr_shell.Fragment(html)
    Error(message) -> ssr_shell.Failure(500, [], message)
  }
}

/// The index fragment carrying an error flash, with the `X-Form-Error` header the fragment client swaps on. A load failure answers plain 500 text instead.
fn form_fragment_error(
  connection: Connection,
  q: String,
  tag: String,
  page: Int,
  error: String,
  status: Int,
) -> ssr_shell.FormOutcome {
  case index_fragment_html(connection, q, tag, page, False, False, error) {
    Ok(html) -> ssr_shell.Failure(status, [#("X-Form-Error", "true")], html)
    Error(message) -> ssr_shell.Failure(500, [], message)
  }
}

fn field(fields: List(#(String, String)), name: String) -> String {
  result.unwrap(list.key_find(fields, name), "")
}

/// Add a link from the posted fields. Fragment requests get the refreshed fragment (a 422 fragment with the error flash when the URL is empty, so the typed form survives); native posts keep the redirect-after-post and the 400 page.
fn handle_create(
  connection: Connection,
  req: Request(body),
  fields: List(#(String, String)),
) {
  ssr_shell.form_response(req, fields, fn(req, fields) {
    let is_hx = ssr_shell.wants_fragment(req)
    let raw_url = string.trim(field(fields, url_name))
    case raw_url {
      "" ->
        case is_hx {
          True ->
            form_fragment_error(connection, "", "", 1, "URL is required", 422)
          False ->
            case
              index_page_html(
                connection,
                "",
                "",
                1,
                False,
                False,
                "URL is required",
              )
            {
              Ok(html) -> ssr_shell.Failure(400, [], html)
              Error(message) -> ssr_shell.Failure(500, [], message)
            }
        }
      _ -> {
        let url = ensure_scheme(raw_url)
        let title = case string.trim(field(fields, title_name)) {
          "" -> host_of(url)
          given -> given
        }
        let tags = string.split(field(fields, tags_name), ",")
        case
          create_link(
            connection,
            url,
            title,
            string.trim(field(fields, description_name)),
            tags,
          )
        {
          Ok(_) ->
            case is_hx {
              True -> form_fragment(connection, "", "", 1, True, False, "")
              False ->
                ssr_shell.RedirectTo(
                  ssr_shell.url(index_path, [#(added_name, "1")]),
                )
            }
          Error(message) ->
            case is_hx {
              True ->
                form_fragment_error(
                  connection,
                  "",
                  "",
                  1,
                  "add link: " <> message,
                  500,
                )
              False -> ssr_shell.Failure(500, [], "add link: " <> message)
            }
        }
      }
    }
  })
}

/// Delete a link. The card forms carry the current search, tag, and page as hidden fields, so a fragment request gets the same view minus the link; the detail page form carries none and posts natively, so it keeps the redirect to the index.
fn handle_delete(
  connection: Connection,
  req: Request(body),
  id: Int,
  fields: List(#(String, String)),
) {
  ssr_shell.form_response(req, fields, fn(req, fields) {
    let is_hx = ssr_shell.wants_fragment(req)
    let Browse(q:, tag:, page:) = browse_from(fields)
    case delete_link(connection, id) {
      Ok(_) ->
        case is_hx {
          True -> form_fragment(connection, q, tag, page, False, True, "")
          False ->
            ssr_shell.RedirectTo(
              ssr_shell.url(index_path, [#(deleted_name, "1")]),
            )
        }
      Error(message) ->
        case is_hx {
          True ->
            form_fragment_error(
              connection,
              q,
              tag,
              page,
              "delete link: " <> message,
              500,
            )
          False -> ssr_shell.Failure(500, [], "delete link: " <> message)
        }
    }
  })
}

fn handle_go(connection: Connection, id: Int) {
  case
    glite.query_optional(
      connection,
      "SELECT url FROM links WHERE id = ?",
      [glite.int(id)],
      row.single(row.text),
    )
  {
    Error(error) -> text_response(500, "load link: " <> db_error(error))
    Ok(None) -> text_response(404, "Not found")
    Ok(Some(url)) ->
      case record_click(connection, id, ssr_shell.now_rfc3339()) {
        Ok(True) -> ssr_shell.redirect(url)
        Ok(False) -> text_response(404, "Not found")
        Error(message) -> text_response(500, "record click: " <> message)
      }
  }
}

fn routes(connection: Connection) -> List(ssr_shell.Route(body)) {
  [
    ssr_shell.route("GET", index_path, fn(req, _) {
      let params = ssr_shell.query_params(req)
      let Browse(q:, tag:, page:) = browse_from(params)
      let added = ssr_shell.read(ssr_shell.flag_field(added_name), params)
      let deleted = ssr_shell.read(ssr_shell.flag_field(deleted_name), params)
      case ssr_shell.wants_fragment(req) {
        True ->
          render_index_fragment(
            connection,
            200,
            q,
            tag,
            page,
            added,
            deleted,
            "",
          )
        False -> render_index(connection, 200, q, tag, page, added, deleted, "")
      }
    }),
    ssr_shell.route("GET", "/styles.css", fn(_, _) {
      ssr_shell.string_response(200, ssr_shell.base_css(), [
        #("Content-Type", "text/css; charset=utf-8"),
      ])
    }),
    ssr_shell.form_route("POST", links_path, fn(req, _, fields) {
      handle_create(connection, req, fields)
    }),
    ssr_shell.route("GET", link_pattern, fn(_, params) {
      case ssr_shell.required(id_field(), params) {
        Error(_) -> text_response(404, "Not found")
        Ok(id) ->
          case link_detail(connection, id) {
            Ok(Some(detail)) ->
              html_response(
                200,
                render_page(detail.link.title, detail_view(detail, "")),
              )
            Ok(None) -> text_response(404, "Not found")
            Error(message) -> text_response(500, "load link: " <> message)
          }
      }
    }),
    ssr_shell.form_route("POST", delete_link_pattern, fn(req, params, fields) {
      case ssr_shell.required(id_field(), params) {
        Error(_) -> text_response(404, "Not found")
        Ok(id) -> handle_delete(connection, req, id, fields)
      }
    }),
    ssr_shell.route("GET", go_pattern, fn(_, params) {
      case ssr_shell.required(id_field(), params) {
        Error(_) -> text_response(404, "Not found")
        Ok(id) -> handle_go(connection, id)
      }
    }),
  ]
}

fn handle_request(connection: Connection, req: Request(HttpConnection)) {
  // Unmatched paths fall through to the built fragment client tree, so its modules resolve; anything that is not a module still answers 404 there.
  ssr_shell.dispatch(routes(connection), req, fn(req) {
    ssr_shell.serve_module(req, fragment_client_dir)
  })
}

/// The app's HTTP-level core, which the socket also goes through: the same routes and form handling, given a request and the fields its form body carried. Tests call this to exercise method and path to response, with no socket.
pub fn respond(
  connection: Connection,
  req: Request(body),
  fields: List(#(String, String)),
) {
  ssr_shell.respond(routes(connection), req, fields, fn(req) {
    ssr_shell.serve_module(req, fragment_client_dir)
  })
}

pub fn main() {
  let assert Ok(connection) = sqlite_actor.connect_file(db_path)
    as "shelf: could not open database"
  migrate(connection)
  let assert Ok(_) = seed(connection) as "shelf: could not seed database"
  ssr_shell.serve(port, fn(req) { handle_request(connection, req) })
}
