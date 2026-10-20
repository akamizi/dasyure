#!/usr/bin/env python3
"""Record how real peers federate, once, into corpus/<peer>/.

For each of snac2, Honk and GoToSocial: start the peer in a container on
its own loopback address behind an http/https proxy pair, put the stub peer
in front of it, then drive one relationship + one conversation both ways:

  S2S  the stub follows the peer's user, posts a note, and the peer's user
       follows back, posts, likes, boosts, replies, edits, deletes,
       unlikes, unboosts, unfollows and blocks.  Every activity the peer
       delivers to the stub is saved verbatim (headers + body + signature
       verdict): that is how the peer talks to Stabbypossum.
  C2S  every request the stub makes as a Mastodon client (or Honk's own
       API) and its response are saved too: that is what a client expects.

  python3 smoketest/record_peers.py [snac|honk|gts ...]
"""
import http.client
import json
import os
import re
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import peer_stub  # noqa: E402
from peer_stub import PeerStub  # noqa: E402
from vjm_runner import make_certificate, tls_fixture  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
CORPUS = ROOT / "corpus"
SNAC_SRC = ROOT.parents[1] / "c" / "snac2"
PEERS = {
    "snac": {"host": "snac.localhost.localdomain", "addr": "127.0.0.3", "uid": "alice",
             "password": "alice-smoke-password", "image": "snac2-fed-test:latest"},
    "honk": {"host": "honk.localhost.localdomain", "addr": "127.0.0.5", "uid": "carol",
             "password": "carol-smoke-password", "image": "honk:fed-test", "port": 31337},
    "gts": {"host": "gts.localhost.localdomain", "addr": "127.0.0.6", "uid": "alice",
            "password": "alice-smoke-password", "email": "alice@gts.localhost.localdomain",
            "image": "superseriousbusiness/gotosocial:latest"},
}
T0 = time.monotonic()


def phase(label):
    print(f"ok {label} +{time.monotonic() - T0:.1f}s", flush=True)


def run(cmd, input_text=None, check=True, **kw):
    return subprocess.run(cmd, check=check, text=True, input=input_text, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, **kw).stdout


class PinnedHTTPS(http.client.HTTPSConnection):
    """TLS to a loopback address while presenting and verifying the real hostname."""

    def __init__(self, addr, port, hostname, context):
        super().__init__(hostname, port, context=context, timeout=20)
        self._addr = addr

    def connect(self):
        sock = socket.create_connection((self._addr, self.port), self.timeout)
        self.sock = self._context.wrap_socket(sock, server_hostname=self.host)


def parsed(text):
    try:
        return json.loads(text)
    except ValueError:
        return text


class PeerClient:
    """Requests to a peer by IP with the peer's Host, recording every exchange."""

    def __init__(self, name, spec, record):
        self.name, self.spec, self.record = name, spec, record
        self.context = ssl.create_default_context(cafile=os.environ["SSL_CERT_FILE"])
        self.cookies = {}

    def request(self, method, path, headers=None, body=None, *, https=True, label=None):
        headers = dict(headers or {})
        headers.setdefault("Host", self.spec["host"])
        headers.setdefault("User-Agent", "stabbypossum-smoke/1")
        if self.cookies:
            headers.setdefault("Cookie", "; ".join(f"{k}={v}" for k, v in self.cookies.items()))
        if https:
            conn = PinnedHTTPS(self.spec["addr"], 443, self.spec["host"], self.context)
        else:
            conn = http.client.HTTPConnection(self.spec["addr"], 80, timeout=20)
        conn.request(method, path, body=body, headers=headers)
        response = conn.getresponse()
        data = response.read()
        conn.close()
        for key, value in response.getheaders():
            if key.lower() == "set-cookie":
                pair = value.split(";", 1)[0]
                if "=" in pair:
                    k, v = pair.split("=", 1)
                    self.cookies[k] = v
        if label:
            text = data.decode("utf-8", "replace")
            self.record.append({"t": time.time(), "label": label, "method": method, "path": path,
                                "request_headers": {k: v for k, v in headers.items() if k.lower() not in ("authorization", "cookie")},
                                "request_body": body.decode("utf-8", "replace") if isinstance(body, bytes) else body,
                                "status": response.status, "response_headers": dict(response.getheaders()),
                                "response": parsed(text)})
        return response.status, dict(response.getheaders()), data

    def json(self, method, path, headers=None, body=None, label=None):
        status, _, data = self.request(method, path, headers, body, label=label)
        try:
            return status, json.loads(data)
        except ValueError:
            return status, data.decode("utf-8", "replace")

    def form(self, path, fields, token, label):
        body = urllib.parse.urlencode(fields).encode()
        return self.json("POST", path, {"Content-Type": "application/x-www-form-urlencoded",
                                        "Authorization": f"Bearer {token}", "Accept": "application/json"},
                         body, label=label)


# ----------------------------------------------------------------------------
# peers
# ----------------------------------------------------------------------------
class Peer:
    def __init__(self, name, spec, work, certificate, key, ca_bundle):
        self.name, self.spec, self.work = name, spec, work
        self.certificate, self.key, self.ca_bundle = certificate, key, ca_bundle
        self.containers = []
        self.data = work / f"{name}-data"
        self.host, self.addr = spec["host"], spec["addr"]

    def docker(self, name, *args):
        self.containers.append(name)
        run(["docker", "run", "-d", "--name", name, "--network", "host",
             "--add-host", "localhost.localdomain:127.0.0.1",
             *[a for h, s in PEERS.items() for a in ("--add-host", f"{s['host']}:{s['addr']}")],
             *args])

    def proxies(self, upstream_port):
        certs = self.work
        self.docker(f"rec-{self.name}-http", "alpine/socat:latest",
                    f"TCP-LISTEN:80,bind={self.addr},fork,reuseaddr", f"TCP:{self.addr}:{upstream_port}")
        self.docker(f"rec-{self.name}-tls", "-v", f"{certs}:/certs:ro", "alpine/socat:latest",
                    f"OPENSSL-LISTEN:443,bind={self.addr},fork,reuseaddr,cert=/certs/{self.certificate.name},"
                    f"key=/certs/{self.key.name},verify=0", f"TCP:{self.addr}:{upstream_port}")

    def wait_http(self, path, host=None, expect=(200,), timeout=90):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                conn = http.client.HTTPConnection(self.addr, 80, timeout=3)
                conn.request("GET", path, headers={"Host": host or self.host, "Accept": "application/json",
                                                   "User-Agent": "stabbypossum-smoke/1"})
                status = conn.getresponse().status
                conn.close()
                if status in expect:
                    return
            except OSError:
                pass
            time.sleep(0.5)
        raise AssertionError(f"{self.name} did not answer {path}")

    def wait_tls(self, timeout=30):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                with socket.create_connection((self.addr, 443), timeout=1):
                    return
            except OSError:
                time.sleep(0.3)
        raise AssertionError(f"{self.name}: nothing listens on {self.addr}:443")

    def logs(self):
        return "".join(f"===== {c}\n" + subprocess.run(["docker", "logs", c], text=True, stdout=subprocess.PIPE,
                                                        stderr=subprocess.STDOUT).stdout for c in self.containers)

    def stop(self):
        subprocess.run(["docker", "rm", "-f", *self.containers], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class Snac(Peer):
    def start(self):
        binary = SNAC_SRC / "snac"  # snac init creates the directory itself
        run([str(binary), "init", str(self.data)], cwd=SNAC_SRC,
            input_text="\n".join([self.addr, "80", self.host, "", "", ""]) + "\n")
        server = self.data / "server.json"
        cfg = json.loads(server.read_text())
        cfg.update({"address": self.addr, "port": 80, "host": self.host, "prefix": "",
                    "protocol": "https", "debug": True})
        server.write_text(json.dumps(cfg, indent=4) + "\n")
        run([str(binary), "adduser", str(self.data), self.spec["uid"]], cwd=SNAC_SRC)
        user = self.data / "user" / self.spec["uid"] / "user.json"
        data = json.loads(user.read_text())
        import hashlib
        data["passwd"] = "rec:" + hashlib.sha1(f"rec:{self.spec['uid']}:{self.spec['password']}".encode()).hexdigest()
        user.write_text(json.dumps(data, indent=4) + "\n")
        self.data.chmod(0o777)
        self.docker(f"rec-{self.name}", "-v", f"{self.ca_bundle}:/etc/ssl/certs/ca-certificates.crt:ro",
                    "-v", f"{self.data}:/data/data", self.spec["image"])
        self.docker(f"rec-{self.name}-tls", "-v", f"{self.work}:/certs:ro", "alpine/socat:latest",
                    f"OPENSSL-LISTEN:443,bind={self.addr},fork,reuseaddr,cert=/certs/{self.certificate.name},"
                    f"key=/certs/{self.key.name},verify=0", f"TCP:{self.addr}:80")
        self.wait_tls()
        self.wait_http("/.well-known/nodeinfo")

    def token(self, client):
        return mastodon_token(client, self.spec["uid"], self.spec["password"], snac_login=True)


class Honk(Peer):
    def start(self):
        self.data.mkdir()
        self.data.chmod(0o777)
        listen = f"{self.addr}:{self.spec['port']}"
        run(["docker", "run", "--rm", "-i", "-v", f"{self.data}:/data", self.spec["image"], "init"],
            input_text="\n".join([self.spec["uid"], self.spec["password"], listen, self.host]) + "\n")
        run(["docker", "run", "--rm", "-v", f"{self.data}:/data", self.spec["image"], "devel", "on"])
        self.docker(f"rec-{self.name}", "-v", f"{self.ca_bundle}:/etc/ssl/certs/ca-certificates.crt:ro",
                    "-v", f"{self.data}:/data", self.spec["image"])
        self.proxies(self.spec["port"])
        self.wait_tls()
        self.wait_http("/.well-known/nodeinfo", expect=(200, 404))

    def token(self, client):
        body = urllib.parse.urlencode({"username": self.spec["uid"], "password": self.spec["password"],
                                       "gettoken": "1"}).encode()
        status, _, data = client.request("POST", "/dologin", {"Content-Type": "application/x-www-form-urlencoded"},
                                         body, label="login")
        token = data.decode().strip()
        if status != 200 or not re.fullmatch(r"[0-9a-f]{32}", token):
            raise AssertionError(f"honk login: {status} {token[:200]!r}")
        return token


class GTS(Peer):
    def start(self):
        self.data.mkdir()
        self.data.chmod(0o777)
        env = {"GTS_HOST": self.host, "GTS_ACCOUNT_DOMAIN": self.host, "GTS_PROTOCOL": "https",
               "GTS_BIND_ADDRESS": self.addr, "GTS_PORT": "8080", "GTS_DB_TYPE": "sqlite",
               "GTS_DB_ADDRESS": "/gotosocial/storage/sqlite.db", "GTS_STORAGE_BACKEND": "local",
               "GTS_STORAGE_LOCAL_BASE_PATH": "/gotosocial/storage", "GTS_LETSENCRYPT_ENABLED": "false",
               "GTS_LOG_LEVEL": "info", "GTS_HTTP_CLIENT_TLS_INSECURE_SKIP_VERIFY": "true",
               "GTS_HTTP_CLIENT_ALLOW_IPS": "127.0.0.0/8", "GTS_ADVANCED_RATE_LIMIT_REQUESTS": "0",
               "GTS_TRUSTED_PROXIES": "127.0.0.0/8"}
        self.docker(f"rec-{self.name}", *[a for k, v in env.items() for a in ("-e", f"{k}={v}")],
                    "-v", f"{self.data}:/gotosocial/storage", self.spec["image"])
        self.proxies(8080)
        self.wait_tls()
        self.wait_http("/nodeinfo/2.0", expect=(200, 301, 302, 307, 308))
        base = ["docker", "exec", f"rec-{self.name}", "/gotosocial/gotosocial", "admin", "account"]
        run([*base, "create", "--username", self.spec["uid"], "--email", self.spec["email"],
             "--password", self.spec["password"]])
        run([*base, "confirm", "--username", self.spec["uid"]])

    def token(self, client):
        status, app = client.json("POST", "/api/v1/apps", {"Content-Type": "application/json", "Accept": "application/json"},
                                  json.dumps({"client_name": "recorder", "redirect_uris": "urn:ietf:wg:oauth:2.0:oob",
                                              "scopes": "read write follow"}).encode(), label="apps")
        query = urllib.parse.urlencode({"client_id": app["client_id"], "redirect_uri": "urn:ietf:wg:oauth:2.0:oob",
                                        "response_type": "code", "scope": "read write follow"})
        client.request("GET", f"/oauth/authorize?{query}", {"Accept": "text/html"})
        client.request("POST", "/auth/sign_in", {"Content-Type": "application/x-www-form-urlencoded"},
                       urllib.parse.urlencode({"username": self.spec["email"], "password": self.spec["password"]}).encode())
        status, headers, data = client.request("POST", "/oauth/authorize", {"Content-Type": "application/x-www-form-urlencoded"}, b"")
        location = headers.get("Location", "")
        for _ in range(5):
            if "code=" in location or not location:
                break
            status, headers, data = client.request("GET", urllib.parse.urlsplit(location).path
                                                   + ("?" + urllib.parse.urlsplit(location).query if urllib.parse.urlsplit(location).query else ""),
                                                   {"Accept": "text/html"})
            location = headers.get("Location", "")
        code = (urllib.parse.parse_qs(urllib.parse.urlsplit(location).query).get("code") or [""])[0]
        if not code:
            code = (re.search(r"code=([A-Za-z0-9_-]+)", data.decode("utf-8", "replace")) or [None, ""])[1]
        if not code:
            raise AssertionError(f"gts oauth code missing: {status} {location} {data[:300]!r}")
        status, token = client.json("POST", "/oauth/token", {"Content-Type": "application/json", "Accept": "application/json"},
                                    json.dumps({"grant_type": "authorization_code", "code": code,
                                                "redirect_uri": "urn:ietf:wg:oauth:2.0:oob", "client_id": app["client_id"],
                                                "client_secret": app["client_secret"], "scope": "read write follow"}).encode(),
                                    label="token")
        return token["access_token"]


def mastodon_token(client, uid, password, snac_login=False):
    status, app = client.json("POST", "/api/v1/apps", {"Content-Type": "application/json", "Accept": "application/json"},
                              json.dumps({"client_name": "recorder", "redirect_uris": "urn:ietf:wg:oauth:2.0:oob",
                                          "scope": "read write follow"}).encode(), label="apps")
    query = urllib.parse.urlencode({"client_id": app["client_id"], "redirect_uri": "urn:ietf:wg:oauth:2.0:oob",
                                    "response_type": "code", "state": "rec"})
    status, headers, body = client.request("GET", f"/oauth/authorize?{query}", {"Accept": "text/html"})
    form = {"login": uid, "passwd": password, "redir": "urn:ietf:wg:oauth:2.0:oob", "cid": app["client_id"], "state": "rec"}
    status, _, body = client.request("POST", "/oauth/x-snac-login",
                                     {"Content-Type": "application/x-www-form-urlencoded", "Accept": "text/html"},
                                     urllib.parse.urlencode(form).encode())
    code = body.decode("utf-8", "replace").split("&state=", 1)[0]
    if not re.fullmatch(r"[0-9a-f]{32}", code):
        raise AssertionError(f"oauth code: {status} {code[:200]!r}")
    status, token = client.json("POST", "/oauth/token", {"Content-Type": "application/json", "Accept": "application/json"},
                                json.dumps({"grant_type": "authorization_code", "code": code,
                                            "redirect_uri": "urn:ietf:wg:oauth:2.0:oob", "client_id": app["client_id"],
                                            "client_secret": app["client_secret"], "scope": "read write follow"}).encode(),
                                label="token")
    return token["access_token"]


# ----------------------------------------------------------------------------
# scenarios
# ----------------------------------------------------------------------------
def expect(stub, kind, label, timeout=45, **match):
    items = stub.wait_for(kind, timeout=timeout, **match)
    phase(f"{label}: {kind} received ({items[-1]['signature']})")
    return items[-1]


def mastodon_scenario(peer, client, stub, token):
    """snac2 and GoToSocial: the Mastodon API drives the peer's user."""
    uid, name = peer.spec["uid"], "alice"
    peer_actor = None
    auth = {"Authorization": f"Bearer {token}", "Accept": "application/json"}
    stub_acct = f"{name}@{stub.authority}"
    # the stub follows the peer's user
    status, acct = client.json("GET", f"/api/v1/accounts/verify_credentials", auth, label="verify_credentials")
    if acct.get("locked"):
        client.json("PATCH", "/api/v1/accounts/update_credentials",
                    {**auth, "Content-Type": "application/x-www-form-urlencoded"},
                    urllib.parse.urlencode({"locked": "false"}).encode(), label="update_credentials")
    status, _, data = client.request("GET", f"/.well-known/webfinger?resource=acct:{uid}@{peer.host}",
                                     {"Accept": "application/jrd+json"}, label="webfinger")
    peer_actor = next(l["href"] for l in json.loads(data)["links"] if l.get("rel") == "self")
    # GTS only serves actors to signed (authorized) fetches: ask as the stub.
    signed = stub.signed_headers(name, "GET", urllib.parse.urlsplit(peer_actor).path, peer.host, b"")
    status, _, data = client.request("GET", urllib.parse.urlsplit(peer_actor).path,
                                     {**signed, "Accept": "application/activity+json"}, label="actor")
    if status != 200:
        raise AssertionError(f"actor fetch: {status} {data[:200]!r}")
    inbox = json.loads(data)["inbox"]
    follow = stub.activity(name, "Follow", peer_actor, ident=f"follow-{time.time_ns()}", to=[peer_actor], cc=[])
    status, _ = stub.deliver(name, inbox, follow)
    phase(f"stub follow delivered: {status}")
    expect(stub, "Accept", "follow accepted")
    # the peer's user follows the stub
    account_id = None
    for query in (stub_acct, stub.actor_id(name)):  # GTS finds the actor by URL, not by acct with a port
        status, found = client.json("GET", f"/api/v2/search?q={urllib.parse.quote(query)}&type=accounts&resolve=true",
                                    auth, label="search_account")
        if found.get("accounts"):
            account_id = found["accounts"][0]["id"]
            break
    if not account_id:
        raise AssertionError(f"peer cannot find the stub account: {found!r}")
    client.form(f"/api/v1/accounts/{account_id}/follow", [], token, "follow")
    expect(stub, "Follow", "peer follows stub", actor=peer_actor)
    # the peer's user posts; the stub is a follower
    marker = f"corpus-{peer.name}-{time.time_ns()}"
    status, posted = client.form("/api/v1/statuses", [("status", f"hello {marker}"), ("visibility", "public")], token, "post_status")
    create = expect(stub, "Create", "peer post delivered", actor=peer_actor)
    # the stub posts; the peer's user reacts to it
    note = stub.note(name, f"note from the stub {marker}", ident=f"note-{time.time_ns()}")
    status, _ = stub.deliver(name, inbox, stub.activity(name, "Create", note, ident=f"create-{time.time_ns()}"))
    phase(f"stub note delivered: {status}")
    status, found = client.json("GET", f"/api/v2/search?q={urllib.parse.quote(note['id'])}&type=statuses&resolve=true",
                                auth, label="search_status")
    if not found.get("statuses"):
        time.sleep(3)
        status, found = client.json("GET", f"/api/v2/search?q={urllib.parse.quote(note['id'])}&type=statuses&resolve=true",
                                    auth, label="search_status")
    target = found["statuses"][0]["id"]
    client.form(f"/api/v1/statuses/{target}/favourite", [], token, "favourite")
    expect(stub, "Like", "like", actor=peer_actor)
    client.form(f"/api/v1/statuses/{target}/reblog", [], token, "reblog")
    expect(stub, "Announce", "boost", actor=peer_actor)
    status, reply = client.form("/api/v1/statuses", [("status", f"reply {marker}"), ("in_reply_to_id", target),
                                                     ("visibility", "public")], token, "reply")
    stub.wait_for("Create", count=2, timeout=45, actor=peer_actor)
    phase("reply received")
    client.form(f"/api/v1/statuses/{target}/unfavourite", [], token, "unfavourite")
    expect(stub, "Undo", "unlike", actor=peer_actor)
    client.form(f"/api/v1/statuses/{target}/unreblog", [], token, "unreblog")
    stub.wait_for("Undo", count=2, timeout=45, actor=peer_actor)
    phase("unboost received")
    # edit and delete the peer's own post
    body = urllib.parse.urlencode([("status", f"edited {marker}")]).encode()
    client.json("PUT", f"/api/v1/statuses/{posted['id']}", {**auth, "Content-Type": "application/x-www-form-urlencoded"},
                body, label="edit_status")
    try:
        expect(stub, "Update", "edit", timeout=20, actor=peer_actor)
    except AssertionError as error:
        phase(f"edit: {error}")
    client.json("DELETE", f"/api/v1/statuses/{posted['id']}", auth, label="delete_status")
    expect(stub, "Delete", "delete", actor=peer_actor)
    # unfollow and block the stub
    client.form(f"/api/v1/accounts/{account_id}/unfollow", [], token, "unfollow")
    stub.wait_for("Undo", count=3, timeout=45, actor=peer_actor)
    phase("unfollow received")
    client.form(f"/api/v1/accounts/{account_id}/block", [], token, "block")
    try:
        expect(stub, "Block", "block", timeout=15, actor=peer_actor)
    except AssertionError as error:  # snac does not federate Block
        phase(f"block: {error}")
    client.form(f"/api/v1/accounts/{account_id}/unblock", [], token, "unblock")
    # C2S reads worth keeping as reference shapes
    for path, label in (("/api/v1/timelines/home?limit=5", "home"), ("/api/v1/timelines/public?limit=5", "public"),
                        ("/api/v1/notifications?limit=5", "notifications"), ("/api/v1/instance", "instance"),
                        (f"/api/v1/accounts/{account_id}", "account"), ("/api/v1/accounts/relationships?id[]=" + account_id, "relationships")):
        client.json("GET", path, auth, label=label)


def honk_scenario(peer, client, stub, token):
    """Honk drives its user through its own /api."""
    name = "alice"
    def api(fields, label):
        body = urllib.parse.urlencode([("token", token), *fields]).encode()
        status, _, data = client.request("POST", "/api", {"Content-Type": "application/x-www-form-urlencoded"}, body, label=label)
        return status, data.decode("utf-8", "replace").strip()
    status, _, data = client.request("GET", f"/.well-known/webfinger?resource=acct:{peer.spec['uid']}@{peer.host}",
                                     {"Accept": "application/jrd+json"}, label="webfinger")
    peer_actor = next(l["href"] for l in json.loads(data)["links"] if l.get("rel") == "self")
    status, _, data = client.request("GET", urllib.parse.urlsplit(peer_actor).path, {"Accept": "application/activity+json"}, label="actor")
    inbox = json.loads(data)["inbox"]
    stub.deliver(name, inbox, stub.activity(name, "Follow", peer_actor, ident=f"follow-{time.time_ns()}", to=[peer_actor], cc=[]))
    expect(stub, "Accept", "follow accepted")
    api([("action", "savehonker"), ("url", stub.actor_id(name)), ("name", name), ("flavor", "presub")], "follow")
    expect(stub, "Follow", "peer follows stub", actor=peer_actor)
    marker = f"corpus-honk-{time.time_ns()}"
    status, xid = api([("action", "honk"), ("noise", f"hello {marker}"), ("format", "markdown")], "post")
    expect(stub, "Create", "peer post delivered", actor=peer_actor)
    note = stub.note(name, f"note from the stub {marker}", ident=f"note-{time.time_ns()}")
    stub.deliver(name, inbox, stub.activity(name, "Create", note, ident=f"create-{time.time_ns()}"))
    time.sleep(2)
    api([("action", "honk"), ("noise", f"reply {marker}"), ("format", "markdown"), ("rid", note["id"])], "reply")
    stub.wait_for("Create", count=2, timeout=45, actor=peer_actor)
    phase("reply received")
    # Boost and delete go through Honk's "zonkit" action.
    api([("action", "zonkit"), ("wherefore", "bonk"), ("what", note["id"])], "bonk")
    try:
        expect(stub, "Announce", "boost", timeout=20, actor=peer_actor)
    except AssertionError as error:
        phase(f"boost: {error}")
    api([("action", "zonkit"), ("wherefore", "zonk"), ("what", xid)], "delete")
    expect(stub, "Delete", "delete", actor=peer_actor)
    api([("action", "gethonks"), ("page", "home"), ("after", "0")], "gethonks")


def record(peer_name, work, certificate, key, ca_bundle):
    spec = PEERS[peer_name]
    out = CORPUS / peer_name
    if out.exists():
        shutil.rmtree(out)
    (out / "s2s").mkdir(parents=True)
    c2s = []
    peer = {"snac": Snac, "honk": Honk, "gts": GTS}[peer_name](peer_name, spec, work, certificate, key, ca_bundle)
    with PeerStub() as stub, tls_fixture(work, stub.port, certificate, key) as (stub_tls, _):
        stub.expose("https", stub_tls)
        stub.add_actor("alice")
        try:
            peer.start()
            phase(f"{peer_name} up")
            client = PeerClient(peer_name, spec, c2s)
            token = peer.token(client)
            phase(f"{peer_name} token")
            (honk_scenario if peer_name == "honk" else mastodon_scenario)(peer, client, stub, token)
        finally:
            (out / "peer.log").write_text(peer.logs())
            peer.stop()
            for index, item in enumerate(stub.inbox):
                kind = item["activity"].get("type", "unknown")
                (out / "s2s" / f"{index:02d}-{kind}.json").write_text(json.dumps(item, indent=1, default=str))
            (out / "c2s.json").write_text(json.dumps(c2s, indent=1, default=str))
            (out / "served.json").write_text(json.dumps(stub.served, indent=1, default=str))
            phase(f"{peer_name}: {len(stub.inbox)} S2S activities, {len(c2s)} C2S exchanges saved under {out}")


def main():
    names = sys.argv[1:] or ["snac", "honk", "gts"]
    work = Path(tempfile.mkdtemp(prefix="stabbypossum-record-", dir=os.environ.get("STABBYPOSSUM_SMOKE_ARTIFACTS", "/dev/shm")))
    certificate, key = make_certificate(work, ("localhost", "localhost.localdomain", *[s["host"] for s in PEERS.values()]))
    ca_bundle = work / "ca-bundle.crt"
    ca_bundle.write_text(Path("/etc/ssl/certs/ca-certificates.crt").read_text() + certificate.read_text())
    os.environ["SSL_CERT_FILE"] = str(certificate)
    peer_stub.PINNED.update({s["host"]: s["addr"] for s in PEERS.values()})
    subprocess.run(["docker", "rm", "-f", *[f"rec-{n}{s}" for n in PEERS for s in ("", "-http", "-tls")]],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    failures = 0
    for name in names:
        try:
            record(name, work, certificate, key, ca_bundle)
        except Exception as error:  # keep going: each peer is independent
            failures += 1
            print(f"FAIL {name}: {error!r}", flush=True)
    print(("PASS" if not failures else "FAIL") + f" recording; work {work}", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
