#!/usr/bin/env bash
# Renders the chart with sample values and validates it. Needs helm, kubeconform and python3.
set -euo pipefail
cd "$(dirname "$0")"

values=(--set "serviceAccount.clientId=00000000-0000-0000-0000-000000000000"
  --set "keyVault.name=kv-test,keyVault.tenantId=00000000-0000-0000-0000-000000000000,keyVault.secret=demo"
  --set "gateway.ip=10.2.1.4,gateway.subnet=snet-gateway")

helm lint --strict web "${values[@]}"
helm template web web --namespace web "${values[@]}" | kubeconform -strict -summary -kubernetes-version 1.36.0 \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

# A missing Azure value must stop the render, not produce a broken manifest.
if helm template web web >/dev/null 2>&1; then
  echo "chart rendered without its required values" >&2
  exit 1
fi

python3 - <<'PY'
import json, pathlib, sys, tempfile, threading, urllib.request
sys.path.insert(0, "web")
sys.dont_write_bytecode = True
import app

app.Handler.log_message = lambda *args: None
server = app.ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
get = lambda path: json.load(urllib.request.urlopen(f"http://127.0.0.1:{server.server_port}{path}"))

secret = pathlib.Path(tempfile.mkdtemp(), "demo")
app.SECRET_FILE = str(secret)
assert get("/healthz") == {"status": "ok"}
assert get("/")["secret_loaded"] is False
secret.write_text("s3cret-value")
body = get("/")
assert body["secret_loaded"] is True and "s3cret-value" not in json.dumps(body)
print("app ok")
PY
