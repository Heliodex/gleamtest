import gleam/list
import gleeunit
import gleeunit/should
import glite
import glite/config
import pantry.{type Item, Item}

pub fn main() -> Nil {
  gleeunit.main()
}

fn memory_connection() -> glite.Connection {
  let assert Ok(connection) = glite.connect(config.memory())
  pantry.migrate(connection)
  connection
}

fn unwrap_items(result: Result(List(Item), String)) -> List(Item) {
  let assert Ok(stored) = result
  stored
}

fn unwrap_item(result: Result(Item, String)) -> Item {
  let assert Ok(stored) = result
  stored
}

fn names(items: List(Item)) -> List(String) {
  list.map(items, fn(item) { item.name })
}

pub fn empty_store_lists_no_items_test() {
  let connection = memory_connection()
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> should.equal([])
  let assert Ok(_) = glite.disconnect(connection)
}

pub fn add_and_list_orders_by_shelf_then_name_test() {
  let connection = memory_connection()

  // Added out of shelf order, so the listed order can only come from the shelf and name ordering.
  let _ = unwrap_item(pantry.add_item(connection, "Milk", "Fridge", 1, 1))
  let _ = unwrap_item(pantry.add_item(connection, "Tea", "Dry goods", 5, 1))
  let coffee =
    unwrap_item(pantry.add_item(connection, "Coffee", "Dry goods", 2, 1))

  coffee
  |> should.equal(Item(
    id: 3,
    name: "Coffee",
    shelf: "Dry goods",
    quantity: 2,
    threshold: 1,
  ))
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> names
  |> should.equal(["Coffee", "Tea", "Milk"])

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn search_matches_name_case_insensitively_test() {
  let connection = memory_connection()
  let _ = unwrap_item(pantry.add_item(connection, "Tea", "Dry goods", 5, 1))
  let _ = unwrap_item(pantry.add_item(connection, "Milk", "Fridge", 1, 1))

  pantry.list_items(connection, "tea", False)
  |> unwrap_items
  |> names
  |> should.equal(["Tea"])
  pantry.list_items(connection, "MIL", False)
  |> unwrap_items
  |> names
  |> should.equal(["Milk"])
  pantry.list_items(connection, "bread", False)
  |> unwrap_items
  |> should.equal([])

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn low_only_keeps_items_at_or_below_threshold_test() {
  let connection = memory_connection()
  let _ = unwrap_item(pantry.add_item(connection, "Coffee", "Dry goods", 2, 1))
  let _ = unwrap_item(pantry.add_item(connection, "Oats", "Dry goods", 1, 1))
  let _ = unwrap_item(pantry.add_item(connection, "Milk", "Fridge", 0, 1))

  pantry.list_items(connection, "", True)
  |> unwrap_items
  |> names
  |> should.equal(["Oats", "Milk"])

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn adjust_clamps_at_zero_test() {
  let connection = memory_connection()
  let oats = unwrap_item(pantry.add_item(connection, "Oats", "Dry goods", 1, 1))

  let assert Ok(Nil) = pantry.adjust_item(connection, oats.id, -1)
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> should.equal([
    Item(
      id: oats.id,
      name: "Oats",
      shelf: "Dry goods",
      quantity: 0,
      threshold: 1,
    ),
  ])

  // A further step down, and a bigger one, both stay clamped at 0 rather than going negative.
  let assert Ok(Nil) = pantry.adjust_item(connection, oats.id, -1)
  let assert Ok(Nil) = pantry.adjust_item(connection, oats.id, -5)
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> should.equal([
    Item(
      id: oats.id,
      name: "Oats",
      shelf: "Dry goods",
      quantity: 0,
      threshold: 1,
    ),
  ])

  let assert Ok(Nil) = pantry.adjust_item(connection, oats.id, 3)
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> should.equal([
    Item(
      id: oats.id,
      name: "Oats",
      shelf: "Dry goods",
      quantity: 3,
      threshold: 1,
    ),
  ])

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn adjust_unknown_id_errors_test() {
  let connection = memory_connection()
  pantry.adjust_item(connection, 99, 1)
  |> should.equal(Error("no item with that id"))
  let assert Ok(_) = glite.disconnect(connection)
}

pub fn delete_removes_item_test() {
  let connection = memory_connection()
  let tea = unwrap_item(pantry.add_item(connection, "Tea", "Dry goods", 5, 1))
  let _ = unwrap_item(pantry.add_item(connection, "Milk", "Fridge", 1, 1))

  let assert Ok(Nil) = pantry.delete_item(connection, tea.id)
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> names
  |> should.equal(["Milk"])
  pantry.delete_item(connection, tea.id)
  |> should.equal(Error("no item with that id"))

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn seed_if_empty_only_seeds_once_test() {
  let connection = memory_connection()

  let assert Ok(Nil) = pantry.seed_if_empty(connection)
  let seeded = pantry.list_items(connection, "", False) |> unwrap_items
  list.length(seeded) |> should.equal(6)

  // A second seed pass sees a non-empty table and adds nothing.
  let assert Ok(Nil) = pantry.seed_if_empty(connection)
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> should.equal(seeded)

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn migrate_is_idempotent_test() {
  let connection = memory_connection()
  let item =
    unwrap_item(pantry.add_item(connection, "Coffee", "Dry goods", 2, 1))

  // A second migrate sees user_version 1 and must leave the stored items alone.
  pantry.migrate(connection)
  pantry.list_items(connection, "", False)
  |> unwrap_items
  |> should.equal([item])

  let assert Ok(_) = glite.disconnect(connection)
}
