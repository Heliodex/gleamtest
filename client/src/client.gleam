import gleam/int
import gleam/io
import gleam/javascript/promise.{type Promise}
import gleam/string
import rpc_client
import shared.{Person, Thing}

@external(javascript, "./client_ffi.mjs", "waitForClick")
fn wait_for_click(id: String) -> Promise(Nil)

@external(javascript, "./client_ffi.mjs", "setText")
fn set_text(id: String, text: String) -> Nil

/// The Gleam analogue of the counter in `goweb/client/main.go`: each click sends the current count to `ThingFunc` and continues from the `b` the server sends back, instead of recomputing locally.
fn loop(count: Int) -> Promise(Nil) {
  use _ <- promise.await(wait_for_click("click-me"))

  io.println("Invoking ThingFunc with b = " <> int.to_string(count))

  use result <- promise.await(rpc_client.invoke(
    shared.thing_func(),
    Thing(a: "Hello", b: count),
  ))

  case result {
    Ok(res) -> {
      io.println("Received response from server: " <> string.inspect(res))

      use greet <- promise.await(rpc_client.invoke(
        shared.greet_func(),
        Person(name: "Gleam", age: res.b),
      ))

      case greet {
        Ok(greeting) -> {
          set_text(
            "result",
            "You have clicked the button "
              <> int.to_string(res.b)
              <> " times (server replied: "
              <> res.a
              <> ") Server also says: "
              <> greeting.message,
          )
          loop(res.b)
        }
        Error(error) -> {
          io.println("Error: " <> string.inspect(error))
          set_text("result", "Error: " <> string.inspect(error))
          loop(count)
        }
      }
    }
    Error(error) -> {
      io.println("Error: " <> string.inspect(error))
      set_text("result", "Error: " <> string.inspect(error))
      loop(count)
    }
  }
}

pub fn main() {
  set_text("result", "Click the button to call ThingFunc on the server.")
  loop(0)
}
