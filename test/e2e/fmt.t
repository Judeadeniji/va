va fmt: AST formatter, --check, invalid input untouched (D-SYN-8).

  $ cat > ugly.va <<'EOF'
  > // greeting
  > fn main():i32{
  > return 42 // answer
  > }
  > EOF
  $ ../../src/main.exe --check fmt ugly.va; echo exit=$?
  warning: ugly.va is not formatted
  exit=1
  $ ../../src/main.exe fmt ugly.va && cat ugly.va
  // greeting
  fn main(): i32 {
      return 42 // answer
  }
  $ ../../src/main.exe --check fmt ugly.va; echo exit=$?
  exit=0
  $ ../../src/main.exe run ugly.va; echo exit=$?
  exit=42
  $ printf 'fn broken( {\n' > bad.va
  $ ../../src/main.exe fmt bad.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat bad.va
  fn broken( {
  $ printf 'fn f(a:i32,b:i32):i32{return a+b}\n' | ../../src/main.exe fmt -
  fn f(a: i32, b: i32): i32 {
      return a + b
  }
