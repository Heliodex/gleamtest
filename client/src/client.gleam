import gleam/int
import gleam/javascript/promise
import gleam/json
import gleam/string
import lustre
import lustre/effect.{type Effect}
import page.{
  type Message, type Model, GreetReturned, Model, ThingReturned,
  UserClickedButton,
}
import plinth/browser/document
import plinth/browser/element
import rpc_client
import shared.{type Thing, Person, Thing}

pub fn main() {
  let app = lustre.application(init, update, page.view)
  let assert Ok(_) = lustre.start(app, "#app", initial_model_from_page())

  Nil
}

/// Hydration flags: the server renders the initial model into a `<script id="model">` JSON blob (see `shared/src/page.gleam`), and we decode it back into the exact model the server rendered with. Fall back to `page.initial_model()` if it's missing or malformed.
fn initial_model_from_page() -> Model {
  case document.query_selector("#model") {
    Error(_) -> page.initial_model()
    Ok(script) ->
      case json.parse(element.inner_text(script), page.model_decoder()) {
        Ok(model) -> model
        Error(_) -> page.initial_model()
      }
  }
}

// UPDATE ----------------------------------------------------------------------

fn init(model: Model) -> #(Model, Effect(Message)) {
  #(model, effect.none())
}

fn update(model: Model, message: Message) -> #(Model, Effect(Message)) {
  case message {
    UserClickedButton ->
      case model.busy {
        True -> #(model, effect.none())
        False -> #(
          Model(..model, busy: True, status: "Calling the server..."),
          call_thing(model.count),
        )
      }

    ThingReturned(Error(error)) -> #(
      Model(..model, busy: False, status: "Error: " <> string.inspect(error)),
      effect.none(),
    )

    // Chain the second RPC by returning its effect here, carrying the Thing through so the final status can quote both replies.
    ThingReturned(Ok(thing)) -> #(model, call_greet(thing))

    GreetReturned(_, Error(error)) -> #(
      Model(..model, busy: False, status: "Error: " <> string.inspect(error)),
      effect.none(),
    )

    GreetReturned(thing, Ok(greeting)) -> #(
      Model(
        count: thing.b,
        busy: False,
        status: "You have clicked the button "
          <> int.to_string(thing.b)
          <> " times (server replied: "
          <> thing.a
          <> ") Server also says: "
          <> greeting.message,
      ),
      effect.none(),
    )
  }
}

// EFFECTS ---------------------------------------------------------------------

fn call_thing(count: Int) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.thing_func(), Thing(a: "Hello", b: count))
      |> promise.map(fn(result) { dispatch(ThingReturned(result)) })

    Nil
  })
}

fn call_greet(thing: Thing) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(
        shared.greet_func(),
        Person(name: "Gleam", age: thing.b),
      )
      |> promise.map(fn(result) { dispatch(GreetReturned(thing, result)) })

    Nil
  })
}
