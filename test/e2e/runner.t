va test / va bench / va fmt runner mechanics (D-TOO-3).

  $ cat > cases.va <<'EOF'
  > test "adds" {
  >     assert(1 + 1 == 2, "adds")
  > }
  > bench "loop" {
  >     var i: i32 = 0
  >     while i < 100 { i = i + 1 }
  > }
  > EOF
  $ ../../src/main.exe test cases.va
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> $TESTCASE_ROOT/cases.va:5:12
    |
  5 |     var i: i32 = 0
    |            ^^^
  ok adds
  1 passed, 0 failed
  $ ../../src/main.exe bench cases.va | sed 's/: .*ms\/iter.*/: T ms\/iter/'
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> $TESTCASE_ROOT/cases.va:5:12
    |
  5 |     var i: i32 = 0
    |            ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> $TESTCASE_ROOT/cases.va:10:12
     |
  10 |     var i: i32 = 0
     |            ^^^
  bench loop: T ms/iter
  1 passed, 0 failed
  $ printf 'fn main(): i32 {\nreturn 42\n}\n' > ugly.va
  $ ../../src/main.exe --check fmt ugly.va; echo exit=$?
  warning: ugly.va is not formatted
  exit=1
  $ ../../src/main.exe fmt ugly.va && cat ugly.va
  fn main(): i32 {
      return 42
  }
