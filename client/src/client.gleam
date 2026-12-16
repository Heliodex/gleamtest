import gleam/int
import gleam/javascript/promise
import gleam/string
import lustre
import lustre/attribute
import lustre/effect.{type Effect}
import lustre/element.{type Element}
import lustre/element/html
import lustre/event
import rpc_client.{type RpcError}
import shared.{type Greeting, type Thing, Person, Thing}

pub fn main() {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", Nil)

  Nil
}

// MODEL -----------------------------------------------------------------------

type Model {
  Model(count: Int, busy: Bool, status: String)
}

fn init(_flags) -> #(Model, Effect(Message)) {
  #(
    Model(
      count: 0,
      busy: False,
      status: "Click the button to call ThingFunc on the server.",
    ),
    effect.none(),
  )
}

// UPDATE ----------------------------------------------------------------------

type Message {
  UserClickedButton
  ThingReturned(Result(Thing, RpcError))
  GreetReturned(Thing, Result(Greeting, RpcError))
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

// VIEW ------------------------------------------------------------------------

fn view(model: Model) -> Element(Message) {
  html.div([], [
    html.h1([], [html.text("sup")]),
    html.p([], [html.text(model.status)]),
    html.button(
      [
        event.on_click(UserClickedButton),
        attribute.disabled(model.busy),
      ],
      [html.text("Click me")],
    ),
  ])
}
