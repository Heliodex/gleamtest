import gleam/int
import gleam/list
import gleam/option
import gleeunit
import gleeunit/should
import glite
import glite/config
import shelf.{type LinkCard, DayCount, LinkCard}

pub fn main() -> Nil {
  gleeunit.main()
}

fn memory_connection() -> glite.Connection {
  let assert Ok(connection) = glite.connect(config.memory())
  shelf.migrate(connection)
  connection
}

fn unwrap_links(
  result: Result(#(List(LinkCard), Int), String),
) -> #(List(LinkCard), Int) {
  let assert Ok(pair) = result
  pair
}

fn unwrap_card(result: Result(LinkCard, String)) -> LinkCard {
  let assert Ok(card) = result
  card
}

fn add_numbered_links(
  connection: glite.Connection,
  number: Int,
  total: Int,
) -> Nil {
  case number > total {
    True -> Nil
    False -> {
      let _ =
        unwrap_card(
          shelf.create_link(
            connection,
            "https://example.com/link" <> int.to_string(number),
            "Link " <> int.to_string(number),
            "description " <> int.to_string(number),
            [],
          ),
        )
      add_numbered_links(connection, number + 1, total)
    }
  }
}

pub fn seed_is_idempotent_test() {
  let connection = memory_connection()
  let assert Ok(_) = shelf.seed(connection)
  let assert Ok(_) = shelf.seed(connection)

  let #(links, total) =
    unwrap_links(shelf.list_links(connection, "", "", 1, 12))
  total |> should.equal(4)
  list.length(links) |> should.equal(4)

  let assert Ok(tags) = shelf.list_tags(connection, "")
  // The seeded wasm tag is on 2 links, so it comes first.
  tags
  |> list.first
  |> should.equal(Ok(shelf.TagCount("wasm", 2)))

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn create_normalises_tags_test() {
  let connection = memory_connection()
  let card =
    unwrap_card(
      shelf.create_link(connection, "https://example.com", "Example", "", [
        " #Wasm ",
        "WASM",
        " reading ",
        "",
        "#",
      ]),
    )
  card.tags |> should.equal(["reading", "wasm"])

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn list_pagination_and_filters_test() {
  let connection = memory_connection()
  add_numbered_links(connection, 1, 15)

  let #(page_one, total_one) =
    unwrap_links(shelf.list_links(connection, "", "", 1, 12))
  page_one |> list.length |> should.equal(12)
  total_one |> should.equal(15)

  let #(page_two, total_two) =
    unwrap_links(shelf.list_links(connection, "", "", 2, 12))
  page_two |> list.length |> should.equal(3)
  total_two |> should.equal(15)

  // A page past the end clamps to the last page rather than going empty.
  let #(page_three, _) =
    unwrap_links(shelf.list_links(connection, "", "", 99, 12))
  page_three |> list.length |> should.equal(3)

  // Search matches the description, and there is exactly 1 such link.
  let #(searched, searched_total) =
    unwrap_links(shelf.list_links(connection, "description 7", "", 1, 12))
  searched |> list.length |> should.equal(1)
  searched_total |> should.equal(1)

  let tagged =
    unwrap_card(
      shelf.create_link(
        connection,
        "https://example.com/tagged",
        "Tagged link",
        "",
        ["special"],
      ),
    )
  let #(filtered, filtered_total) =
    unwrap_links(shelf.list_links(connection, "", "special", 1, 12))
  filtered
  |> should.equal([
    LinkCard(..tagged, clicks: 0, last_clicked_at: option.None),
  ])
  filtered_total |> should.equal(1)

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn record_click_found_and_missing_test() {
  let connection = memory_connection()
  let card =
    unwrap_card(
      shelf.create_link(connection, "https://example.com", "Example", "", []),
    )

  shelf.record_click(connection, card.id, "2026-01-01T10:00:00Z")
  |> should.equal(Ok(True))
  shelf.record_click(connection, card.id + 999, "2026-01-01T10:00:00Z")
  |> should.equal(Ok(False))

  // The missing-link click recorded nothing, so only 1 click exists.
  let #(links, _) = unwrap_links(shelf.list_links(connection, "", "", 1, 12))
  links
  |> list.first
  |> should.equal(Ok(
    LinkCard(
      ..card,
      clicks: 1,
      last_clicked_at: option.Some("2026-01-01T10:00:00Z"),
    ),
  ))

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn detail_counts_test() {
  let connection = memory_connection()
  let card =
    unwrap_card(
      shelf.create_link(
        connection,
        "https://example.com",
        "Example",
        "a description",
        ["tools"],
      ),
    )
  let assert Ok(True) =
    shelf.record_click(connection, card.id, "2026-01-01T10:00:00Z")
  let assert Ok(True) =
    shelf.record_click(connection, card.id, "2026-01-01T11:00:00Z")
  let assert Ok(True) =
    shelf.record_click(connection, card.id, "2026-01-03T09:00:00Z")

  let assert Ok(option.Some(detail)) = shelf.link_detail(connection, card.id)
  detail.link.clicks |> should.equal(3)
  detail.link.tags |> should.equal(["tools"])
  detail.clicks
  |> should.equal([
    "2026-01-03T09:00:00Z",
    "2026-01-01T11:00:00Z",
    "2026-01-01T10:00:00Z",
  ])
  detail.days
  |> should.equal([
    DayCount("2026-01-01", 2),
    DayCount("2026-01-03", 1),
  ])

  shelf.link_detail(connection, card.id + 999)
  |> should.equal(Ok(option.None))

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn delete_link_cascades_test() {
  let connection = memory_connection()
  let card =
    unwrap_card(
      shelf.create_link(connection, "https://example.com", "Example", "", [
        "tools",
      ]),
    )
  let assert Ok(True) =
    shelf.record_click(connection, card.id, "2026-01-01T10:00:00Z")

  let assert Ok(_) = shelf.delete_link(connection, card.id)
  shelf.link_detail(connection, card.id) |> should.equal(Ok(option.None))
  shelf.list_tags(connection, "") |> should.equal(Ok([]))

  let assert Ok(_) = glite.disconnect(connection)
}
