The language server analyzes dependencies only as reached, like
`va check`: an unreached broken dependency function publishes no
diagnostic on the importer and hover still answers, using the broken
function reports it on the import, and a math file gets diagnostics
and hover without analyzing the whole math package.

  $ mkdir -p dep app
  $ cat > dep/va.toml <<'EOF'
  > name = "dep"
  > entry = "lib.va"
  > EOF
  $ cat > dep/lib.va <<'EOF'
  > pub fn answer(): i32 { return 42 }
  > pub fn broken(): i32 { return nope }
  > EOF
  $ cat > app/va.toml <<'EOF'
  > name = "app"
  > entry = "main.va"
  > [dependencies]
  > dep = { path = "../dep" }
  > EOF
  $ cat > probe.py <<'PYEOF'
  > import json, pathlib, subprocess, sys, threading, time
  > VA = str(pathlib.Path("../../src/main.exe").resolve())
  > app = pathlib.Path("app").resolve()
  > proc = subprocess.Popen([VA, "lsp"], stdin=subprocess.PIPE,
  >                         stdout=subprocess.PIPE, cwd=app)
  > msgs, lock, next_id = [], threading.Lock(), [0]
  > def reader():
  >     while True:
  >         headers = {}
  >         while True:
  >             line = proc.stdout.readline()
  >             if not line: return
  >             if not line.strip(): break
  >             k, v = line.decode().strip().split(":", 1)
  >             headers[k.lower()] = v.strip()
  >         body = proc.stdout.read(int(headers.get("content-length", "0")))
  >         with lock: msgs.append(json.loads(body))
  > threading.Thread(target=reader, daemon=True).start()
  > def send(method, params=None, notif=False):
  >     next_id[0] += 1
  >     m = {"jsonrpc": "2.0", "method": method}
  >     if not notif: m["id"] = next_id[0]
  >     if params is not None: m["params"] = params
  >     b = json.dumps(m).encode()
  >     proc.stdin.write(b"Content-Length: %d\r\n\r\n" % len(b) + b)
  >     proc.stdin.flush()
  >     return next_id[0]
  > def req(method, params, timeout=30):
  >     i, start = send(method, params), time.time()
  >     while time.time() - start < timeout:
  >         with lock:
  >             for m in msgs:
  >                 if m.get("id") == i: return m
  >         time.sleep(0.01)
  >     raise SystemExit("timeout: " + method)
  > def diags(uri, version, timeout=30):
  >     start = time.time()
  >     while time.time() - start < timeout:
  >         with lock:
  >             for m in msgs:
  >                 p = m.get("params", {})
  >                 if (m.get("method") == "textDocument/publishDiagnostics"
  >                         and p.get("uri") == uri
  >                         and p.get("version") == version):
  >                     return p["diagnostics"]
  >         time.sleep(0.01)
  >     raise SystemExit("timeout: diagnostics")
  > def pos(src, needle, off=0):
  >     idx = src.index(needle) + off
  >     return {"line": src[:idx].count("\n"),
  >             "character": idx - (src.rfind("\n", 0, idx) + 1)}
  > req("initialize", {"processId": None, "rootUri": app.as_uri(),
  >                    "capabilities": {},
  >                    "workspaceFolders": [{"uri": app.as_uri(), "name": "app"}]})
  > send("initialized", {}, notif=True)
  > uri = (app / "main.va").as_uri()
  > src = 'const dep = @import("dep")\nfn main(): i32 { return dep.answer() }\n'
  > send("textDocument/didOpen", {"textDocument": {
  >     "uri": uri, "languageId": "va", "version": 1, "text": src}}, notif=True)
  > print("unreached broken dep diagnostics:", len(diags(uri, 1)))
  > hover = req("textDocument/hover", {"textDocument": {"uri": uri},
  >             "position": pos(src, "dep.answer", 5)})
  > print("hover:", hover["result"]["contents"]["value"].splitlines()[1])
  > src = 'const dep = @import("dep")\nfn main(): i32 { return dep.broken() }\n'
  > send("textDocument/didChange", {"textDocument": {"uri": uri, "version": 2},
  >      "contentChanges": [{"text": src}]}, notif=True)
  > found = diags(uri, 2)
  > print("reached broken dep diagnostics:", len(found),
  >       found[0]["code"], "not defined" in found[0]["message"])
  > src = ('const math = @import("math")\nfn main(): i32 {\n'
  >        '    const r = math.sqrt(16.0)\n    return i32(r)\n}\n')
  > send("textDocument/didChange", {"textDocument": {"uri": uri, "version": 3},
  >      "contentChanges": [{"text": src}]}, notif=True)
  > print("math diagnostics:", len(diags(uri, 3)))
  > hover = req("textDocument/hover", {"textDocument": {"uri": uri},
  >             "position": pos(src, "math.sqrt", 6)})
  > print("hover:", hover["result"]["contents"]["value"].splitlines()[1])
  > req("shutdown", None)
  > send("exit", None, notif=True)
  > print("server exit:", proc.wait(timeout=10))
  > PYEOF
  $ python3 probe.py
  unreached broken dep diagnostics: 0
  hover: fn answer(): i32
  reached broken dep diagnostics: 1 E0200 True
  math diagnostics: 0
  hover: fn sqrt(x: f64): f64
  server exit: 0
