//// Turns SIGTERM into a message to the process that installed the handler, instead of the VM's default of stopping at once. The default would stop the emulator without shutting down any supervision tree, so stores would never close their connections.
////
//// The handler is a `gen_event` handler registered under this module's name, so OTP calls the public `init`, `handle_event`, `handle_call`, `handle_info`, `terminate`, and `code_change` functions by name. SIGINT cannot be taken over this way, because the emulator reserves it for its break handler.

import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Pid}

@external(erlang, "os", "set_signal")
fn set_signal(signal: Atom, mode: Atom) -> Dynamic

@external(erlang, "gen_event", "delete_handler")
fn delete_handler(server: Atom, handler: Atom, args: List(Nil)) -> Dynamic

@external(erlang, "gen_event", "add_handler")
fn add_handler(server: Atom, handler: Atom, args: Pid) -> Dynamic

@external(erlang, "erlang", "send")
fn send_message(to: Pid, message: #(Atom, Atom)) -> Dynamic

@external(erlang, "erlang", "exit")
fn exit_process(pid: Pid, reason: Atom) -> Dynamic

/// Route SIGTERM to `target` as `{ssr_shell_signal, sigterm}`, replacing the VM's default handler.
pub fn install(target: Pid) -> Nil {
  let server = atom.create("erl_signal_server")
  let _ = set_signal(atom.create("sigterm"), atom.create("handle"))
  let _ = delete_handler(server, atom.create("erl_signal_handler"), [])
  let _ = add_handler(server, atom.create("ssr_shell@signals"), target)
  Nil
}

/// Ask a supervisor to shut its children down in reverse start order. It must be called by its parent, so the exit reaches the supervisor as a shutdown from its parent, which then stops its children.
pub fn stop(pid: Pid) -> Nil {
  let _ = exit_process(pid, atom.create("shutdown"))
  Nil
}

/// The `gen_event` state is the pid to message.
pub fn init(target: Pid) -> Result(Pid, Nil) {
  Ok(target)
}

pub fn handle_event(event: Dynamic, target: Pid) -> Result(Pid, Nil) {
  case atom.cast_from_dynamic(event) == atom.create("sigterm") {
    True -> {
      let _ =
        send_message(target, #(
          atom.create("ssr_shell_signal"),
          atom.create("sigterm"),
        ))
      Nil
    }
    False -> Nil
  }
  Ok(target)
}

/// `gen_event` expects `{ok, Reply, State}` here, so the atom is built by hand.
pub fn handle_call(_request: Dynamic, target: Pid) -> #(Atom, Nil, Pid) {
  #(atom.create("ok"), Nil, target)
}

pub fn handle_info(_info: Dynamic, target: Pid) -> Result(Pid, Nil) {
  Ok(target)
}

pub fn terminate(_reason: Dynamic, _target: Pid) -> Nil {
  Nil
}

pub fn code_change(
  _old: Dynamic,
  target: Pid,
  _extra: Dynamic,
) -> Result(Pid, Nil) {
  Ok(target)
}
