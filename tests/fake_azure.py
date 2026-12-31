"""A stand-in for Azure's management interface, just enough for lifecycle.sh: it keeps what it is told.

fake_azure.py <port> <certificate> <key>
GET /_store answers with every object and the power state of every machine.
"""
import base64
import json
import re
import ssl
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

PORT = int(sys.argv[1])
BASE = f"https://localhost:{PORT}"
store, power, lock = {}, {}, threading.RLock()


def token():
    def part(value):
        return base64.urlsafe_b64encode(json.dumps(value).encode()).rstrip(b"=").decode()

    claims = {"oid": str(uuid.UUID(int=1)), "tid": "t", "appid": "a", "sub": "s", "exp": int(time.time()) + 3600}
    return f"{part({'alg': 'none'})}.{part(claims)}.x"


def metadata():
    return {
        "name": "AzureCloud",
        "authentication": {"loginEndpoint": BASE, "audiences": [BASE], "tenant": "common", "identityProvider": "AAD"},
        "resourceManager": BASE,
        "microsoftGraphResourceId": BASE,
        "graph": BASE,
        "portal": BASE,
        "suffixes": {"storage": "core.windows.net", "keyVaultDns": "vault.azure.net"},
    }


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def out(self, code, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_call(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        url = urlsplit(self.path)
        path = url.path.rstrip("/")
        key, method = path.lower(), self.command
        if key == "/_store":
            return self.out(200, {"objects": store, "power": power})
        if key == "/metadata/endpoints":
            return self.out(200, [metadata()] if "2019" in url.query or "2020" in url.query else metadata())
        if "/oauth2/" in key:
            return self.out(200, {"token_type": "Bearer", "expires_in": 3600, "access_token": token()})
        with lock:
            if method == "POST":
                action = re.match(r"(.*/virtualmachines/[^/]+)/(start|deallocate)$", key)
                if not action:
                    return self.out(404, {"error": {"code": "NotFound", "message": path}})
                power[action[1]] = "running" if action[2] == "start" else "deallocated"
                return self.out(200)
            if method in ("PUT", "PATCH"):
                return self.write(path, json.loads(raw or b"{}"))
            if method == "DELETE":
                # As Azure does: an address that a network card still holds cannot be deleted
                if "/publicipaddresses/" in key and any(
                        ip["properties"].get("publicIPAddress", {}).get("id", "").lower() == key
                        for card in store.values()
                        for ip in card["properties"].get("ipConfigurations", [])):
                    return self.out(400, {"error": {"code": "PublicIPAddressCannotBeDeleted", "message": path}})
                store.pop(key, None)
                power.pop(key, None)
                return self.out(200)
            if key.endswith("/instanceview"):
                state = power.get(key.removesuffix("/instanceview"), "unknown")
                return self.out(200, {"statuses": [{"code": "PowerState/" + state}]})
            if key.endswith("/vmsizes"):  # asked before a change of size
                return self.out(200, {"value": [{"name": f"Standard_{size}"} for size in ("E2as_v5", "E4as_v5", "D8as_v5")]})
            if key in store:
                return self.out(200, store[key])
            return self.out(404, {"error": {"code": "ResourceNotFound", "message": path}})

    def write(self, path, body):
        key = path.lower()
        old = store.get(key, {})
        properties = {**old.get("properties", {}), **body.get("properties", {}), "provisioningState": "Succeeded"}
        new = {**old, **body, "properties": properties, "id": old.get("id", path), "name": path.rsplit("/", 1)[1]}
        if "/virtualmachines/" in key:
            properties.setdefault("vmId", str(uuid.uuid4()))
            power.setdefault(key, "running")
            disk = properties["storageProfile"]["osDisk"]
            disk_id = path.split("/providers/")[0] + "/providers/Microsoft.Compute/disks/" + disk["name"]
            disk["managedDisk"] = {**disk.get("managedDisk", {}), "id": disk_id}
            store.setdefault(disk_id.lower(), {"id": disk_id, "name": disk["name"], "location": new.get("location"),
                                               "properties": {"diskSizeGB": disk.get("diskSizeGB")}})
        if "/publicipaddresses/" in key:
            properties["ipAddress"] = "203.0.113.9"  # reserved for documentation
        if "/networkinterfaces/" in key:
            for ip in properties.get("ipConfigurations", []):
                ip["id"] = f"{path}/ipConfigurations/{ip['name']}"
                ip["properties"]["privateIPAddress"] = "192.0.2.4"  # reserved for documentation
        store[key] = new
        return self.out(200 if old else 201, new)

    do_GET = do_PUT = do_POST = do_DELETE = do_PATCH = do_HEAD = handle_call


server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(sys.argv[2], sys.argv[3])
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
