import gleam/dynamic.{type Dynamic}
import gleam/erlang/atom.{type Atom}
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option, Some}
import gleam/otp/static_supervisor as supervisor
import gleeunit/should
import sqlite_actor

@external(erlang, "logger", "get_primary_config")
fn logger_config() -> Dynamic

@external(erlang, "logger", "set_primary_config")
fn set_logger_config(key: Atom, value: Atom) -> Dynamic

@external(erlang, "maps", "get")
fn map_get(key: Atom, map: Dynamic) -> Atom

/// Run `body` with the Erlang logger raised to `critical`, so the crashes these tests cause do not print crash reports into the test output, then put the previous level back. A failing assertion inside `body` leaves the level raised, which only hides the reports that follow it in the same run.
fn quietly(body: fn() -> Nil) -> Nil {
  let level = atom.create("level")
  let previous = map_get(level, logger_config())
  let _ = set_logger_config(level, atom.create("critical"))
  body()
  let _ = set_logger_config(level, previous)
  Nil
}

type Probe {
  Ping(reply_to: Subject(Int))
  Crash
}

fn handle(message: Probe, state: Int) -> Option(Int) {
  case message {
    Ping(reply_to) -> {
      process.send(reply_to, state)
      Some(state)
    }
    Crash -> panic as "supervision test: deliberate crash"
  }
}

// A crash restarts the actor through its open function, so the state is rebuilt, and the actor keeps answering under the same name.
pub fn crashed_actor_reopens_and_keeps_its_name_test() {
  use <- quietly
  let target = sqlite_actor.new()
  let opened = process.new_subject()
  let started = process.new_subject()
  let _worker =
    process.spawn_unlinked(fn() {
      let assert Ok(_) =
        supervisor.new(strategy: supervisor.OneForOne)
        |> supervisor.add(
          sqlite_actor.supervised(
            target,
            fn() {
              process.send(opened, Nil)
              0
            },
            handle,
            fn(_state) { Nil },
          ),
        )
        |> supervisor.start()
      process.send(started, Nil)
      process.sleep_forever()
    })
  process.receive(started, 1000) |> should.be_ok
  process.receive(opened, 1000) |> should.be_ok
  sqlite_actor.call(target, Ping) |> should.equal(0)

  sqlite_actor.send(target, Crash)
  process.receive(opened, 1000) |> should.be_ok
  sqlite_actor.call(target, Ping) |> should.equal(0)
}

// Shutting the tree down runs the close function, which is how a store disconnects its connection, rather than abandoning it.
pub fn shutdown_runs_close_test() {
  use <- quietly
  let target = sqlite_actor.new()
  let closed = process.new_subject()
  let started = process.new_subject()
  let worker =
    process.spawn_unlinked(fn() {
      let assert Ok(_) =
        supervisor.new(strategy: supervisor.OneForOne)
        |> supervisor.add(
          sqlite_actor.supervised(target, fn() { 7 }, handle, fn(state) {
            process.send(closed, state)
          }),
        )
        |> supervisor.start()
      process.send(started, Nil)
      process.sleep_forever()
    })
  process.receive(started, 1000) |> should.be_ok
  sqlite_actor.call(target, Ping) |> should.equal(7)

  process.kill(worker)
  process.receive(closed, 1000) |> should.equal(Ok(7))
}
