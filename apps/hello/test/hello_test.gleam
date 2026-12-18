import gleeunit
import gleeunit/should
import hello

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn greeting_echoes_method_and_path_test() {
  hello.greeting("GET", "/some/path")
  |> should.equal("hello from gleam\nmethod=GET\npath=/some/path\n")
}

pub fn spins_only_on_spin_1_test() {
  hello.spins("spin=1") |> should.be_true()
  hello.spins("spin=0") |> should.be_false()
  hello.spins("other=1&spin=1") |> should.be_true()
  hello.spins("") |> should.be_false()
}
