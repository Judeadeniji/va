#!/usr/bin/env python3
"""Reference hosted VA package registry server.

Protocol:
  GET  /index/<name>                  one published version per line
  GET  /pkg/<name>/<version>.tar.gz   package archive (va.toml + sources)
  PUT  /pkg/<name>/<version>.tar.gz   publish an archive (409 if it exists)

Storage is a local registry directory with layout
<root>/<name>/<version>/va.toml + sources, the same layout `va publish`
writes locally, so a directory can be served as-is.

Usage: registry_server.py [ROOT] [PORT]   (defaults: ./registry, 8737)
This is a reference implementation for self-hosting and testing; the
official hosted registry is a separate deployment decision.
"""
import io
import os
import re
import sys
import tarfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "registry")
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8737
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]*$")
VERSION = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+([-.+][A-Za-z0-9.-]+)?$")


def package_dir(name, version):
    return os.path.join(ROOT, name, version)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def send_text(self, code, text):
        body = text.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        m = re.match(r"^/index/([^/]+)$", self.path)
        if m and NAME.match(m.group(1)):
            base = os.path.join(ROOT, m.group(1))
            versions = []
            if os.path.isdir(base):
                versions = sorted(
                    v for v in os.listdir(base)
                    if VERSION.match(v)
                    and os.path.isfile(os.path.join(base, v, "va.toml"))
                )
            if not versions:
                return self.send_text(404, "no such package\n")
            return self.send_text(200, "\n".join(versions) + "\n")
        m = re.match(r"^/pkg/([^/]+)/([^/]+)\.tar\.gz$", self.path)
        if m and NAME.match(m.group(1)) and VERSION.match(m.group(2)):
            dest = package_dir(m.group(1), m.group(2))
            if not os.path.isfile(os.path.join(dest, "va.toml")):
                return self.send_text(404, "no such package version\n")
            buf = io.BytesIO()
            with tarfile.open(fileobj=buf, mode="w:gz") as tar:
                for dirpath, _dirs, files in os.walk(dest):
                    for f in sorted(files):
                        full = os.path.join(dirpath, f)
                        tar.add(full, arcname=os.path.relpath(full, dest))
            body = buf.getvalue()
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_text(404, "not found\n")

    def do_PUT(self):
        m = re.match(r"^/pkg/([^/]+)/([^/]+)\.tar\.gz$", self.path)
        if not (m and NAME.match(m.group(1)) and VERSION.match(m.group(2))):
            return self.send_text(400, "expected /pkg/<name>/<version>.tar.gz\n")
        dest = package_dir(m.group(1), m.group(2))
        if os.path.exists(dest):
            return self.send_text(
                409, "that version is already published; bump the version\n")
        length = int(self.headers.get("Content-Length", "0"))
        data = self.rfile.read(length)
        os.makedirs(dest, exist_ok=True)
        try:
            with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
                for member in tar.getmembers():
                    target = os.path.normpath(os.path.join(dest, member.name))
                    if target != dest and not target.startswith(dest + os.sep):
                        raise ValueError("archive path escapes package dir")
                tar.extractall(dest, filter="data")
        except Exception as exc:  # noqa: BLE001 - report to publisher
            return self.send_text(400, "could not unpack archive: %s\n" % exc)
        if not os.path.isfile(os.path.join(dest, "va.toml")):
            return self.send_text(400, "archive has no va.toml at its root\n")
        self.send_text(201, "published %s %s\n" % (m.group(1), m.group(2)))


if __name__ == "__main__":
    os.makedirs(ROOT, exist_ok=True)
    print("va registry serving %s on port %d" % (ROOT, PORT), flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
