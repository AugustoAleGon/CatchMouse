#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# End-to-end tests for scripts/install.sh using local dist/ artifacts and a
# lightweight local HTTP mock server for 404, checksum, and retry behavior.
[[ -f dist/CatchMouse-universal.zip && -f dist/SHA256SUMS.txt ]] || {
    echo "Run ./scripts/build-universal.sh before ./scripts/test-install.sh" >&2
    exit 1
}

/bin/sh -n scripts/install.sh

test_root=$(mktemp -d "${TMPDIR:-/tmp}/catchmouse-test-install.XXXXXX")
server_pid=""
cleanup() {
    if [[ -n "$server_pid" ]]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$test_root"
}
trap cleanup EXIT

# Start a local HTTP server that supports:
#   /ok/...      -> serves dist/ files normally
#   /flaky/...   -> returns 503 on first request per path, 200 on retry
#   /missing/... -> returns 404
#   /badsum/...  -> returns corrupted SHA256SUMS.txt
port_file="$test_root/port"
python3 - "$PWD/dist" "$port_file" <<'PY' &
import http.server
import os
import socketserver
import sys

dist_dir, port_file = sys.argv[1], sys.argv[2]
attempts = {}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_GET(self):
        parts = self.path.lstrip("/").split("/", 1)
        mode = parts[0] if parts else ""
        name = parts[1] if len(parts) > 1 else ""

        if mode == "missing":
            self.send_error(404)
            return

        if mode == "flaky":
            count = attempts.get(self.path, 0) + 1
            attempts[self.path] = count
            if count == 1:
                self.send_error(503)
                return

        if mode == "badsum" and name == "SHA256SUMS.txt":
            body = b"0" * 64 + b"  CatchMouse-universal.zip\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if mode in ("ok", "flaky", "badsum") and name in ("CatchMouse-universal.zip", "SHA256SUMS.txt"):
            path = os.path.join(dist_dir, name)
            with open(path, "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        self.send_error(404)

with socketserver.TCPServer(("127.0.0.1", 0), Handler) as httpd:
    with open(port_file, "w") as f:
        f.write(str(httpd.server_address[1]))
    httpd.serve_forever()
PY
server_pid=$!

for _ in $(seq 1 50); do
    [[ -s "$port_file" ]] && break
    sleep 0.1
done
[[ -s "$port_file" ]] || { echo "Mock server failed to start" >&2; exit 1; }
port=$(cat "$port_file")
base="http://127.0.0.1:${port}"

assert_valid_app() {
    local app="$1"
    codesign --verify --deep --strict "$app"
    lipo "$app/Contents/MacOS/CatchMouse" -verify_arch arm64
    lipo "$app/Contents/MacOS/CatchMouse" -verify_arch x86_64
}

echo "1. Fresh install via piped /bin/sh with relative path and trailing slashes"
(
    cd "$test_root"
    cat "$OLDPWD/scripts/install.sh" | \
        CATCHMOUSE_ASSET_BASE_URL="${base}/ok" \
        CATCHMOUSE_SKIP_QUIT=1 \
        /bin/sh -s -- --dir "./RelativeApps///" --no-open
)
assert_valid_app "$test_root/RelativeApps/CatchMouse.app"

echo "2. In-place upgrade over existing installation"
CATCHMOUSE_ASSET_BASE_URL="${base}/ok" \
CATCHMOUSE_SKIP_QUIT=1 \
    /bin/sh scripts/install.sh --dir "$test_root/RelativeApps" --no-open
assert_valid_app "$test_root/RelativeApps/CatchMouse.app"

echo "3. Transient 503 retry recovery"
CATCHMOUSE_ASSET_BASE_URL="${base}/flaky" \
CATCHMOUSE_RETRY_BASE_DELAY=0 \
CATCHMOUSE_SKIP_QUIT=1 \
    /bin/sh scripts/install.sh --dir "$test_root/FlakyApps" --no-open
assert_valid_app "$test_root/FlakyApps/CatchMouse.app"

echo "4. Missing release (404) fails fast without installing"
err=$(
    CATCHMOUSE_ASSET_BASE_URL="${base}/missing" \
    CATCHMOUSE_SKIP_QUIT=1 \
        /bin/sh scripts/install.sh --version v9.9.9 --dir "$test_root/MissingApps" --no-open 2>&1
) && { echo "Expected 404 failure" >&2; exit 1; } || true
[[ "$err" == *"not found"* ]] || { echo "Unexpected 404 error message: $err" >&2; exit 1; }
[[ ! -e "$test_root/MissingApps/CatchMouse.app" ]]

echo "5. Checksum mismatch fails without installing"
err=$(
    CATCHMOUSE_ASSET_BASE_URL="${base}/badsum" \
    CATCHMOUSE_SKIP_QUIT=1 \
        /bin/sh scripts/install.sh --dir "$test_root/BadSumApps" --no-open 2>&1
) && { echo "Expected checksum mismatch failure" >&2; exit 1; } || true
[[ "$err" == *"Checksum mismatch"* ]] || { echo "Unexpected checksum error: $err" >&2; exit 1; }
[[ ! -e "$test_root/BadSumApps/CatchMouse.app" ]]

echo "6. Local file:// asset URL works"
CATCHMOUSE_ASSET_BASE_URL="file://${PWD}/dist" \
CATCHMOUSE_SKIP_QUIT=1 \
    /bin/sh scripts/install.sh --dir "$test_root/FileApps" --no-open
assert_valid_app "$test_root/FileApps/CatchMouse.app"

echo "All installer tests passed."
