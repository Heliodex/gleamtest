import __APP_NAME__
import gleeunit
import gleeunit/should

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn greeting_echoes_method_and_path_test() {
  __APP_NAME__.greeting("GET", "/some/path")
  |> should.equal("GET /some/path\n")
}
