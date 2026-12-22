import gleeunit
import gleeunit/should
import spring

pub fn main() -> Nil {
  gleeunit.main()
}

fn run(s: spring.Spring, frames: Int) -> spring.Spring {
  case frames {
    0 -> s
    _ -> run(spring.step(s, 0.016), frames - 1)
  }
}

pub fn spring_settles_on_its_target_test() {
  let s = run(spring.new(0.0, 1.0), 120)
  spring.at_rest(s) |> should.be_true
}

pub fn spring_keeps_its_motion_when_retargeted_test() {
  let moving = run(spring.new(0.0, 1.0), 5)
  let turned = spring.retarget(moving, 0.0)
  turned.position |> should.equal(moving.position)
  turned.velocity |> should.equal(moving.velocity)
  spring.at_rest(run(turned, 120)) |> should.be_true
}

pub fn no_time_means_no_movement_test() {
  let s = spring.new(0.0, 1.0)
  spring.step(s, 0.0) |> should.equal(s)
  spring.step(s, -1.0) |> should.equal(s)
}

pub fn a_long_frame_does_not_blow_up_test() {
  let s = spring.step(spring.new(0.0, 1.0), 5.0)
  spring.at_rest(s) |> should.be_true
}
