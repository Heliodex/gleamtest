//// The `formal` schema for each form that the view renders, run by both the client and the no-JavaScript handler. Each one turns submitted fields into the request type that the RPC endpoint also takes.

import formal/form.{type Parser, type Schema}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import shared.{
  type AddProjectRequest, type AddTodoRequest, type DeleteProjectRequest,
  type DeleteTodoRequest, type EditTodoRequest, type MoveTodoRequest,
  type ToggleTodoRequest,
}

/// Form field names, used by the view's inputs and the schemas below, so a rename is made once.
pub const title_field = "title"

pub const notes_field = "notes"

pub const priority_field = "priority"

pub const due_field = "due"

pub const project_id_field = "project_id"

pub const name_field = "name"

pub const id_field = "id"

pub const index_field = "index"

/// Run a schema over submitted fields, giving either the request or a message for each field that was refused, in the order of the schema.
pub fn read(
  schema: Schema(request),
  fields: List(#(String, String)),
) -> Result(request, List(#(String, String))) {
  case form.new(schema) |> form.add_values(fields) |> form.run {
    Ok(request) -> Ok(request)
    Error(refused) ->
      // Errors are collected newest first, so they are reversed into the order of the fields.
      form.all_errors(refused)
      |> list.reverse
      |> list.filter_map(fn(entry) {
        case entry {
          #(name, [form.CustomError(message), ..]) -> Ok(#(name, message))
          #(name, [error, ..]) -> Ok(#(name, name <> " " <> form.en_gb(error)))
          #(_, []) -> Error(Nil)
        }
      })
      |> Error
  }
}

pub fn add_todo() -> Schema(AddTodoRequest) {
  use title <- form.field(title_field, title())
  use project_id <- form.field(project_id_field, form.parse_int)
  use priority <- form.field(priority_field, priority())
  use due <- form.field(due_field, due())
  use notes <- form.field(notes_field, trimmed())
  form.success(shared.AddTodoRequest(
    title:,
    project_id:,
    priority:,
    due:,
    notes:,
  ))
}

pub fn edit_todo() -> Schema(EditTodoRequest) {
  use id <- form.field(id_field, form.parse_int)
  use title <- form.field(title_field, title())
  use notes <- form.field(notes_field, trimmed())
  use priority <- form.field(priority_field, priority())
  use due <- form.field(due_field, due())
  form.success(shared.EditTodoRequest(id:, title:, notes:, priority:, due:))
}

pub fn toggle_todo() -> Schema(ToggleTodoRequest) {
  use id <- form.field(id_field, form.parse_int)
  form.success(shared.ToggleTodoRequest(id:))
}

pub fn delete_todo() -> Schema(DeleteTodoRequest) {
  use id <- form.field(id_field, form.parse_int)
  form.success(shared.DeleteTodoRequest(id:))
}

/// The target index arrives as the clicked submit button's value on both paths: posted natively without JavaScript, and supplied by `FormData`'s submitter with it.
pub fn move_todo() -> Schema(MoveTodoRequest) {
  use id <- form.field(id_field, form.parse_int)
  use index <- form.field(index_field, form.parse_int)
  form.success(shared.MoveTodoRequest(id:, index:))
}

pub fn add_project() -> Schema(AddProjectRequest) {
  use name <- form.field(
    name_field,
    required(shared.empty_project_name_message),
  )
  form.success(shared.AddProjectRequest(name:))
}

pub fn delete_project() -> Schema(DeleteProjectRequest) {
  use id <- form.field(id_field, form.parse_int)
  form.success(shared.DeleteProjectRequest(id:))
}

fn trimmed() -> Parser(String) {
  form.parse_string |> form.map(string.trim)
}

fn required(message: String) -> Parser(String) {
  use value <- form.check(trimmed())
  case value {
    "" -> Error(message)
    _ -> Ok(value)
  }
}

fn title() -> Parser(String) {
  required(shared.empty_title_message)
}

/// An unknown priority falls back to `Medium`.
fn priority() {
  form.parse_string |> form.map(shared.priority_or_medium)
}

/// An empty due date is `None`. The date stays a string, as `formal`'s own date parser gives a calendar date.
fn due() {
  form.check(trimmed(), fn(value) {
    case value == "" || shared.valid_due_date(value) {
      True -> Ok(value)
      False -> Error(shared.invalid_due_message)
    }
  })
  |> form.map(fn(value) {
    case value {
      "" -> None
      _ -> Some(value)
    }
  })
}
