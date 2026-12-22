#!/usr/bin/env python3
"""Who may do what: forged federation, hidden posts, OAuth, size limits.

    XENO_IMAGE=dasyure:some-tag python3 smoketest/authz.py

Starts a fake peer (two hosts) and one instance on a docker network of
their own, then checks each rule through the real interfaces.  Every
check is printed; the exit status is 1 when any of them fails.
Needs docker and openssl.
"""
import base64
import email.utils
import hashlib
import http.client
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path

IMAGE = os.environ.get("XENO_IMAGE", "dasyure:latest")
PEER_IMAGE = os.environ.get("PEER_IMAGE", "python:3.12-slim")
RUN = f"dasyure-authz-{os.getpid()}"
# Not a private range: the server refuses to fetch from those.
SUBNET = "11.98.0.0/24"
HOST = "probe.example"
PUBLIC = "https://www.w3.org/ns/activitystreams#Public"
ACTORS = {
    "mallory": "https://evil.example/users/mallory",
    "bob": "https://good.example/users/bob",
    "anna.rossi-b": "https://good.example/users/anna.rossi-b",
}
EVIL, BOB = ACTORS["mallory"], ACTORS["bob"]
ALICE = f"https://{HOST}/alice"
OOB = "urn:ietf:wg:oauth:2.0:oob"

PEER = r'''
import http.client, http.server, json, os, ssl, sys, urllib.parse
INSTANCE = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def reply(s, code, body=b""):
        s.send_response(code)
        s.send_header("content-type", "application/activity+json")
        s.send_header("content-length", str(len(body)))
        s.end_headers()
        s.wfile.write(body)
    def forward(s, body=None):
        # The instance's reverse proxy, so it can deliver to itself.
        conn = http.client.HTTPConnection(INSTANCE, 8001, timeout=30)
        conn.putrequest(s.command, s.path, skip_host=True, skip_accept_encoding=True)
        for name, value in s.headers.items():
            conn.putheader(name, value)
        conn.endheaders(body)
        response = conn.getresponse()
        data = response.read()
        s.send_response(response.status)
        s.send_header("content-type", response.headers.get("content-type", "text/plain"))
        s.send_header("content-length", str(len(data)))
        s.end_headers()
        s.wfile.write(data)
    def do_GET(s):
        host = s.headers.get("host", "").split(":")[0]
        if host == "probe.example":
            return s.forward()
        path, _, query = s.path.partition("?")
        if path == "/.well-known/webfinger":
            acct = urllib.parse.parse_qs(query)["resource"][0]
            path = "/users/" + acct.removeprefix("acct:").split("@")[0]
            if not os.path.exists("/peer/%s%s.json" % (host, path)):
                return s.reply(404)
            return s.reply(200, json.dumps({"subject": acct, "links": [
                {"rel": "self", "type": "application/activity+json",
                 "href": "https://" + host + path}]}).encode())
        try:
            body = open("/peer/%s%s.json" % (host, path), "rb").read()
        except OSError:
            return s.reply(404)
        s.reply(200, body)
    def do_POST(s):
        body = s.rfile.read(int(s.headers.get("content-length", 0)))
        if s.headers.get("host", "").split(":")[0] == "probe.example":
            return s.forward(body)
        s.reply(202)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/peer/tls.crt", "/peer/tls.key")
server = http.server.ThreadingHTTPServer(("0.0.0.0", 443), H)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
'''

failures: list[str] = []


def check(name: str, passed: bool, detail: object = "") -> None:
    print(f"{'ok  ' if passed else 'FAIL'} {name}" + ("" if passed else f"  [{str(detail)[:200]}]"), flush=True)
    if not passed:
        failures.append(name)


def run(*cmd: str, **kw) -> str:
    done = subprocess.run(cmd, check=True, capture_output=True, **kw)
    return done.stdout.decode()


def mid(uri: str) -> str:
    return hashlib.md5(uri.encode()).hexdigest()


class Instance:
    def __init__(self, work: Path):
        self.work = work
        self.peer = work / "peer"
        self.data = work / "data"
        self.addr = ""
        self.counter = 0

    # -- set-up ----------------------------------------------------------

    def certificates(self) -> None:
        self.peer.mkdir()
        w = self.work
        run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
            "-subj", "/CN=authz test CA", "-keyout", str(w / "ca.key"), "-out", str(w / "ca.pem"))
        run("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=evil.example",
            "-keyout", str(self.peer / "tls.key"), "-out", str(w / "tls.csr"))
        (w / "ext").write_text("subjectAltName=DNS:evil.example,DNS:good.example,DNS:probe.example\nextendedKeyUsage=serverAuth\n")
        run("openssl", "x509", "-req", "-in", str(w / "tls.csr"), "-CA", str(w / "ca.pem"),
            "-CAkey", str(w / "ca.key"), "-CAcreateserial", "-days", "2", "-extfile", str(w / "ext"),
            "-out", str(self.peer / "tls.crt"))

    def actors(self) -> None:
        for name, uri in ACTORS.items():
            key = self.work / f"{name}.key"
            run("openssl", "genrsa", "-out", str(key), "2048")
            public = run("openssl", "rsa", "-in", str(key), "-pubout")
            host, path = uri.removeprefix("https://").split("/", 1)
            document = {
                "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/security/v1"],
                "id": uri, "type": "Person", "preferredUsername": name, "inbox": uri + "/inbox",
                "publicKey": {"id": uri + "#main-key", "owner": uri, "publicKeyPem": public},
            }
            target = self.peer / host / (path + ".json")
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(json.dumps(document))
        (self.peer / "peer.py").write_text(PEER)

    def start(self) -> None:
        self.data.mkdir()
        me = f"{os.getuid()}:{os.getgid()}"
        run("docker", "network", "create", "--subnet", SUBNET, RUN)
        run("docker", "run", "-d", "--name", f"{RUN}-peer", "--network", RUN,
            "--network-alias", "evil.example", "--network-alias", "good.example",
            "--network-alias", HOST,
            "-v", f"{self.peer}:/peer:ro", PEER_IMAGE, "python", "-I", "/peer/peer.py", RUN)
        volume = f"{self.data}:/var/lib/dasyure"
        run("docker", "run", "-i", "--rm", "--user", me, "-v", volume, IMAGE, "init", "/var/lib/dasyure/data",
            input=f"0.0.0.0\n8001\n{HOST}\n\n\n".encode())
        self.passwords = {}
        for uid in ("alice", "carol", "dave"):
            out = run("docker", "run", "--rm", "--user", me, "-v", volume, IMAGE,
                      "adduser", "/var/lib/dasyure/data", uid)
            self.passwords[uid] = re.search(r"User password is (\S+)", out).group(1)
        # Actors made a moment ago would be held back by the maturity gate.
        settings = self.data / "data" / "user" / "alice" / "user.json"
        user = json.loads(settings.read_text())
        user["disable_follow_maturity_gate"] = True
        settings.write_text(json.dumps(user))
        shutil.rmtree(settings.parent / "policy", ignore_errors=True)
        run("docker", "run", "-d", "--name", RUN, "--user", me, "--network", RUN, "-v", volume,
            "-v", f"{self.work / 'ca.pem'}:/etc/ssl/certs/ca-certificates.crt:ro", IMAGE)
        self.addr = run("docker", "inspect", "-f",
                        "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}", RUN).strip()
        for _ in range(60):
            try:
                self.request("GET", "/api/v1/instance")
                return
            except OSError:
                time.sleep(0.5)
        raise RuntimeError("instance did not start")

    def stop(self) -> None:
        log = subprocess.run(["docker", "logs", RUN], capture_output=True)
        Path(os.environ.get("AUTHZ_LOG", self.work.parent / "dasyure-authz.log")).write_bytes(
            log.stdout + log.stderr)
        subprocess.run(["docker", "rm", "-f", RUN, f"{RUN}-peer"], capture_output=True)
        subprocess.run(["docker", "network", "rm", RUN], capture_output=True)

    # -- HTTP ------------------------------------------------------------

    def request(self, method: str, path: str, headers: dict | None = None,
                body: bytes | None = None, timeout: float = 30):
        conn = http.client.HTTPConnection(self.addr, 8001, timeout=timeout)
        conn.request(method, path, body=body, headers={"Host": HOST, **(headers or {})})
        response = conn.getresponse()
        data = response.read()
        conn.close()
        return response.status, response.headers, data

    def api(self, method: str, path: str, token: str = "", data: dict | None = None,
            timeout: float = 30):
        headers = {"Accept": "application/json"}
        body = None
        if token:
            headers["Authorization"] = f"Bearer {token}"
        if data is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(data).encode()
        status, _, raw = self.request(method, path, headers, body, timeout)
        try:
            return status, json.loads(raw)
        except ValueError:
            return status, raw.decode("utf-8", "replace")

    # -- OAuth -----------------------------------------------------------

    def app(self, scopes: str | None = "read write follow push") -> dict:
        data = {"client_name": "authz", "redirect_uris": OOB}
        if scopes is not None:
            data["scopes"] = scopes
        return self.api("POST", "/api/v1/apps", data=data)[1]

    def code(self, app: dict, uid: str, scope: str = "") -> str:
        query = {"client_id": app["client_id"], "redirect_uri": OOB, "response_type": "code"}
        if scope:
            query["scope"] = scope
        status, headers, page = self.request("GET", "/oauth/authorize?" + urllib.parse.urlencode(query))
        guard = headers.get("Set-Cookie", "").split(";")[0]
        form = {"login": uid, "passwd": self.passwords[uid], "redir": OOB,
                "cid": app["client_id"], "state": ""}
        for name, value in re.findall(r'type="hidden" name="(xeno_ui_nonce|scope)" value="([^"]*)"',
                                      page.decode()):
            form[name] = value
        status, _, body = self.request(
            "POST", "/oauth/x-snac-login",
            {"Content-Type": "application/x-www-form-urlencoded", "Cookie": guard,
             "Origin": f"https://{HOST}"}, urllib.parse.urlencode(form).encode())
        if status != 200:
            raise RuntimeError(f"login as {uid}: {status} {body[:200]}")
        return body.decode().split("&state=", 1)[0].strip()

    def token_request(self, app: dict, **fields: str):
        return self.api("POST", "/oauth/token", data={
            "client_id": app["client_id"], "client_secret": app["client_secret"],
            "redirect_uri": OOB, **fields})

    def token(self, app: dict, uid: str, scope: str = "") -> str:
        code = self.code(app, uid, scope)
        return self.token_request(app, grant_type="authorization_code", code=code)[1]["access_token"]

    def who(self, token: str) -> str:
        status, body = self.api("GET", "/api/v1/accounts/verify_credentials", token)
        return body.get("username", "") if status == 200 else ""

    # -- federation ------------------------------------------------------

    def activity(self, kind: str, actor: str, obj, **extra) -> dict:
        self.counter += 1
        return {"@context": "https://www.w3.org/ns/activitystreams",
                "id": f"{actor}/activities/{self.counter}-{os.getpid()}", "type": kind,
                "actor": actor, "object": obj, "to": [PUBLIC], "cc": [ALICE], **extra}

    def note(self, who: str, name: str, text: str, ident: str = "") -> dict:
        return {"id": ident or f"{ACTORS[who]}/notes/{name}", "type": "Note",
                "attributedTo": ACTORS[who], "content": text, "published": "2026-01-01T10:00:00Z",
                "to": [PUBLIC], "cc": [ALICE],
                "tag": [{"type": "Mention", "href": ALICE, "name": f"@alice@{HOST}"}]}

    def deliver(self, signer: str, activity: dict, path: str = "/alice/inbox") -> int:
        body = json.dumps(activity).encode()
        digest = "SHA-256=" + base64.b64encode(hashlib.sha256(body).digest()).decode()
        date = email.utils.formatdate(usegmt=True)
        kind = "application/activity+json"
        base = (f"(request-target): post {path}\nhost: {HOST}\ndate: {date}\n"
                f"digest: {digest}\ncontent-type: {kind}")
        signature = base64.b64encode(subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", str(self.work / f"{signer}.key")],
            input=base.encode(), capture_output=True, check=True).stdout).decode()
        status, _, _ = self.request("POST", path, {
            "Date": date, "Digest": digest, "Content-Type": kind,
            "Signature": f'keyId="{ACTORS[signer]}#main-key",algorithm="rsa-sha256",'
                         f'headers="(request-target) host date digest content-type",'
                         f'signature="{signature}"'}, body)
        return status

    def account(self, token: str, acct: str) -> str:
        # Resolving stores the actor, which an action on it needs.
        found = self.api("GET", f"/api/v2/search?q=https://{HOST}/{acct}&resolve=true", token)[1]
        return found["accounts"][0]["id"]

    def status_of(self, token: str, uri: str) -> str:
        status, body = self.api("GET", f"/api/v1/statuses/{mid(uri)}", token)
        return body.get("content", "") if status == 200 else ""


def until(probe, timeout: float = 30) -> bool:
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if probe():
            return True
        time.sleep(0.5)
    return False


# -- the checks ------------------------------------------------------------

def signer_is_the_actor(it: Instance, token: str) -> None:
    """A delivery speaks only for whoever signed it."""
    def followers() -> list:
        return [a["acct"] for a in it.api("GET", "/api/v1/accounts/alice/followers", token)[1]]

    def follows_bob() -> bool:
        return any(a.startswith("bob@") for a in followers())

    def settle() -> None:
        """A delivery made after the forged one is through: so is that one."""
        it.counter += 1
        note = it.note("mallory", f"marker{it.counter}", "marker")
        it.deliver("mallory", it.activity("Create", EVIL, note))
        until(lambda: it.status_of(token, note["id"]))
        time.sleep(3)

    original = it.note("bob", "1", "bob original")
    it.deliver("bob", it.activity("Create", BOB, original))
    check("control: a signed post arrives", until(lambda: it.status_of(token, original["id"])))

    for path in ("/alice/inbox", "/inbox"):
        it.deliver("mallory", it.activity("Follow", BOB, ALICE), path)
        settle()
        check(f"a forged Follow is dropped ({path})", not follows_bob(), followers())

    follow = it.activity("Follow", BOB, ALICE)
    it.deliver("bob", follow)
    check("control: a signed Follow is accepted", until(follows_bob), followers())
    it.deliver("mallory", it.activity("Undo", BOB, follow))
    settle()
    check("a forged Undo Follow is dropped", follows_bob(), followers())

    status, mine = it.api("POST", "/api/v1/statuses", token, {"status": "alice says"})
    mine_uri = mine["uri"]

    def interactions() -> list:
        notes = it.api("GET", "/api/v1/notifications", token)[1]
        return [n["type"] for n in notes
                if n["account"]["acct"].startswith("bob@") and n["type"] in ("favourite", "reblog")]

    it.deliver("mallory", it.activity("Like", BOB, mine_uri))
    it.deliver("mallory", it.activity("Announce", BOB, mine_uri))
    settle()
    check("a forged Like and Announce are dropped", not interactions(), interactions())

    it.deliver("mallory", it.activity("Delete", BOB, {"id": original["id"], "type": "Tombstone"}))
    settle()
    check("a forged Delete is dropped", "bob original" in it.status_of(token, original["id"]))

    it.deliver("bob", it.activity("Delete", BOB, {"id": original["id"], "type": "Tombstone"}))
    check("control: the author's Delete works", until(lambda: not it.status_of(token, original["id"])))


def forwarded_edits(it: Instance, token: str) -> None:
    """Somebody else's word that a post changed: ask its server, believe that."""
    def serve(note: dict) -> None:
        target = it.peer / (note["id"].removeprefix("https://") + ".json")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps({"@context": "https://www.w3.org/ns/activitystreams", **note}))

    for number, path in enumerate(("/alice/inbox", "/inbox")):
        post = it.note("bob", f"forwarded{number}", "first words")
        uri = post["id"]
        serve(post)
        it.deliver("bob", it.activity("Create", BOB, post))
        check(f"control: the post arrives ({path})", until(lambda: it.status_of(token, uri)))
        serve({**post, "content": "edited words", "updated": "2026-01-02T10:00:00Z"})
        lie = {**post, "content": "words bob never wrote", "updated": "2026-01-02T10:00:00Z"}
        it.deliver("mallory", it.activity("Update", BOB, lie), path)
        check(f"a forwarded edit is read from the author's server ({path})",
              until(lambda: "edited words" in it.status_of(token, uri)), it.status_of(token, uri))
        # Signed by one, said by another, about the signer's own post.
        own = it.note("mallory", f"mixed{number}", "mallory first")
        it.deliver("mallory", it.activity("Create", EVIL, own))
        until(lambda: it.status_of(token, own["id"]))
        it.deliver("mallory", it.activity("Update", BOB, {**own, "content": "mallory as bob"}), path)
        # A post with no document at its address: nothing confirms the edit.
        bare = it.note("bob", f"unserved{number}", "bare words")
        it.deliver("bob", it.activity("Create", BOB, bare))
        until(lambda: it.status_of(token, bare["id"]))
        it.deliver("mallory", it.activity("Update", BOB, {**bare, "content": "never wrote this"}), path)
        after = it.note("mallory", f"aftermixed{number}", "after")
        it.deliver("mallory", it.activity("Create", EVIL, after))
        until(lambda: it.status_of(token, after["id"]))
        time.sleep(3)
        check(f"an edit in another's name is dropped ({path})",
              "mallory first" in it.status_of(token, own["id"]), it.status_of(token, own["id"]))
        check(f"an edit its server does not confirm changes nothing ({path})",
              "bare words" in it.status_of(token, bare["id"]), it.status_of(token, bare["id"]))
        check(f"the forwarder's own words are never shown ({path})",
              "never wrote" not in it.status_of(token, uri), it.status_of(token, uri))


def reply_mentions(it: Instance, token: str) -> None:
    """A reply that names its thread in the text: each one tagged once, addressed, linked."""
    anna = ACTORS["anna.rossi-b"]
    parent = it.note("bob", "thread", "a thread")
    it.deliver("bob", it.activity("Create", BOB, parent))
    until(lambda: it.status_of(token, parent["id"]))
    text = "@bob@good.example @anna.rossi-b@good.example hello."
    for kind in ("text/plain", "text/markdown"):
        status, posted = it.api("POST", "/api/v1/statuses", token, {
            "status": text, "in_reply_to_id": mid(parent["id"]), "visibility": "public",
            "content_type": kind})
        if status != 200:
            check(f"a reply that names two people is taken ({kind})", False, (status, posted))
            continue
        _, _, raw = it.request("GET", urllib.parse.urlparse(posted["uri"]).path,
                               {"Accept": "application/activity+json"})
        note = json.loads(raw)
        tagged = sorted(tag["href"] for tag in note["tag"] if tag["type"] == "Mention")
        check(f"each one is tagged once ({kind})", tagged == sorted([BOB, anna]), tagged)
        check(f"each one is addressed ({kind})",
              {BOB, anna} <= {*note["to"], *note["cc"]}, (note["to"], note["cc"]))
        content = it.status_of(token, posted["uri"]).replace(' class="u-url mention"', "")
        check(f"each one is linked ({kind})",
              f'<a href="{BOB}">@bob@good.example</a>' in content
              and f'<a href="{anna}">@anna.rossi-b@good.example</a>' in content
              and "mailto:" not in content, content)


def own_domain_ids(it: Instance, token: str) -> None:
    """Nobody makes objects under another server's name."""
    planted = f"{BOB}/notes/planted"
    it.deliver("mallory", it.activity("Create", EVIL, it.note("mallory", "x", "planted", planted)))
    control = it.note("mallory", "own", "own domain")
    it.deliver("mallory", it.activity("Create", EVIL, control))
    check("control: an id on the author's host is stored",
          until(lambda: it.status_of(token, control["id"])))
    time.sleep(3)
    check("an id on another host is not stored", not it.status_of(token, planted),
          it.status_of(token, planted))
    # A boost may carry the boosted note: it speaks for no other server.
    boosted = f"{BOB}/notes/boosted"
    carried = it.note("bob", "boosted", "words bob never wrote", boosted)
    it.deliver("mallory", it.activity("Announce", EVIL, carried))
    after = it.note("mallory", "after", "after the boost")
    it.deliver("mallory", it.activity("Create", EVIL, after))
    until(lambda: it.status_of(token, after["id"]))
    time.sleep(3)
    check("a note carried by another server's boost is not believed",
          "never wrote" not in it.status_of(token, boosted), it.status_of(token, boosted))
    real = it.note("bob", "planted", "bob real")
    real["id"] = planted
    it.deliver("bob", it.activity("Create", BOB, real))
    check("its real owner can still publish it",
          until(lambda: "bob real" in it.status_of(token, planted)), it.status_of(token, planted))


def visibility(it: Instance, app: dict) -> None:
    """A status is shown only to those it is addressed to."""
    alice, carol, dave = (it.token(app, uid) for uid in ("alice", "carol", "dave"))
    status, body = it.api("POST", f"/api/v1/accounts/{it.account(carol, 'alice')}/follow", carol, {})

    def carol_follows() -> bool:
        listed = it.api("GET", "/api/v1/accounts/alice/followers", alice)[1]
        return any(a["acct"].split("@")[0] == "carol" for a in listed)

    check("control: carol follows alice", until(carol_follows), (status, body))

    def post(text: str, how: str, **extra) -> dict:
        status, body = it.api("POST", "/api/v1/statuses", alice,
                              {"status": text, "visibility": how, **extra})
        if status != 200:
            raise RuntimeError(f"post {how}: {status} {body}")
        until(lambda: it.api("GET", f"/api/v1/statuses/{body['id']}", alice)[0] == 200)
        return body

    public = post("public words", "public")
    unlisted = post("unlisted words", "unlisted")
    private = post("followers words", "private")
    direct = post("@carol direct words", "direct")
    reply = post("private reply", "private", in_reply_to_id=public["id"])

    def get(status: dict, token: str, suffix: str = "") -> int:
        return it.api("GET", f"/api/v1/statuses/{status['id']}{suffix}", token)[0]

    for name, item in (("public", public), ("unlisted", unlisted)):
        check(f"{name}: a stranger reads it", get(item, dave) == 200, get(item, dave))
        check(f"{name}: no token reads it", get(item, "") == 200, get(item, ""))
    for name, item in (("followers-only", private), ("direct", direct)):
        check(f"{name}: the author reads it", get(item, alice) == 200, get(item, alice))
        check(f"{name}: carol reads it", get(item, carol) == 200, get(item, carol))
        for who, token in (("a stranger", dave), ("no token", "")):
            for suffix in ("", "/context", "/favourited_by", "/reblogged_by"):
                code = get(item, token, suffix)
                wanted = (404,) if token else (401, 404)
                check(f"{name}: {who} cannot read {suffix or 'the status'}", code in wanted, code)
        for action in ("favourite", "reblog", "bookmark"):
            status, body = it.api("POST", f"/api/v1/statuses/{item['id']}/{action}", dave, {})
            check(f"{name}: a stranger cannot {action} it", status == 404, (status, body))

    for name, item in (("followers-only", private), ("direct", direct)):
        path = item["uri"].removeprefix(f"https://{HOST}")
        for accept in ("application/activity+json", "text/html"):
            code, _, body = it.request("GET", path, {"Accept": accept})
            check(f"{name}: its own address does not give it away ({accept})",
                  b"words" not in body, (code, body[:100]))

    def descendants(token: str) -> list:
        body = it.api("GET", f"/api/v1/statuses/{public['id']}/context", token)[1]
        return [s["id"] for s in body["descendants"]]

    check("context: a follower sees the private reply",
          until(lambda: reply["id"] in descendants(carol)), descendants(carol))
    check("context: a stranger does not", reply["id"] not in descendants(dave), descendants(dave))
    body = it.api("GET", f"/api/v1/statuses/{reply['id']}/context", dave)
    check("context: nothing hangs off a hidden status", body[0] == 404, body)


def scopes(it: Instance) -> None:
    """A token does what its scopes say."""
    app = it.app()
    reader = it.token(app, "dave", "read")
    follow = f"/api/v1/accounts/{it.account(reader, 'alice')}/follow"
    check("control: a read token reads", it.who(reader) == "dave")
    for method, path, data in (
            ("POST", "/api/v1/statuses", {"status": "no"}),
            ("PATCH", "/api/v1/accounts/update_credentials", {"note": "no"}),
            ("POST", follow, {}),
            ("DELETE", "/api/v1/statuses/1", None)):
        status, body = it.api(method, path, reader, data)
        check(f"a read token cannot {method} {path}", status == 403, (status, body))
    follower = it.token(app, "dave", "read follow")
    status, body = it.api("POST", follow, follower, {})
    check("a follow token follows", status == 200, (status, body))
    status, body = it.api("POST", "/api/v1/statuses", follower, {"status": "no"})
    check("a follow token does not post", status == 403, (status, body))
    writer = it.token(app, "dave", "read write")
    status, body = it.api("POST", "/api/v1/statuses", writer, {"status": "yes"})
    check("a write token posts", status == 200, (status, body))
    status, body = it.api("POST", "/api/v1/statuses", it.token(app, "dave"), {"status": "app scopes"})
    check("with no scope asked, the app's scopes apply", status == 200, (status, body))

    narrow = it.app("read")
    code = it.code(narrow, "dave", "read write")
    body = it.token_request(narrow, grant_type="authorization_code", code=code,
                            scope="read write")[1]
    token = body.get("access_token", "") if isinstance(body, dict) else ""
    status, _ = it.api("POST", "/api/v1/statuses", token, {"status": "no"})
    check("an app cannot be granted more than it registered", status in (401, 403), (status, body))
    plain = it.app(None)
    status, body = it.api("POST", "/api/v1/statuses", it.token(plain, "dave"), {"status": "no"})
    check("an app that names no scopes can only read", status == 403, (status, body))


def token_grants(it: Instance) -> None:
    """A token names a user only when that user's code was redeemed."""
    app = it.app()
    carol_code = it.code(app, "carol")
    dave_code = it.code(app, "dave")
    for fields in ({"grant_type": "authorization_code"}, {"grant_type": "whatever"}):
        status, body = it.token_request(app, **fields)
        check(f"{fields['grant_type']} without a code is refused", status in (400, 401), (status, body))
    status, body = it.token_request(app, grant_type="client_credentials")
    token = body.get("access_token", "") if isinstance(body, dict) else ""
    check("client_credentials gives a token", status == 200 and token != "", (status, body))
    check("...that is nobody's", it.who(token) == "", it.who(token))
    status, _ = it.api("POST", "/api/v1/statuses", token, {"status": "no"})
    check("...and cannot post", status in (401, 403, 422), status)
    for name, code in (("carol", carol_code), ("dave", dave_code)):
        status, body = it.token_request(app, grant_type="authorization_code", code=code)
        token = body.get("access_token", "") if isinstance(body, dict) else ""
        check(f"two sign-ins at once: {name}'s code gives {name}", it.who(token) == name,
              (status, it.who(token)))
    status, body = it.token_request(app, grant_type="authorization_code", code=dave_code)
    check("a code works once", status in (400, 401), (status, body))


def long_posts(it: Instance, app: dict, alice: str) -> None:
    """The advertised limit is enforced, and reaching it costs little."""
    limit = it.api("GET", "/api/v2/instance")[1]["configuration"]["statuses"]["max_characters"]
    dave = it.token(app, "dave")

    def post(text: str):
        start = time.monotonic()
        try:
            status, body = it.api("POST", "/api/v1/statuses", dave, {"status": text}, timeout=60)
        except OSError as error:
            status, body = 0, str(error)
        return status, body, time.monotonic() - start

    status, body, seconds = post("word " * (limit // 5))
    check(f"a post of {limit} characters is taken in under 2s", status == 200 and seconds < 2,
          (status, f"{seconds:.1f}s"))
    if status == 200:
        start = time.monotonic()
        code, _ = it.api("GET", f"/api/v1/statuses/{body['id']}", dave, timeout=60)
        check("...and read back in under 2s", code == 200 and time.monotonic() - start < 2,
              (code, f"{time.monotonic() - start:.1f}s"))
    status, body, seconds = post("[" * 40000)
    check("unclosed brackets cost little", status == 200 and seconds < 2, (status, f"{seconds:.1f}s"))
    status, body, seconds = post("x" * (limit + 1))
    check(f"a post of {limit + 1} characters is refused", status == 422 and seconds < 2,
          (status, f"{seconds:.1f}s"))

    status, body, seconds = post("\u00e9" * 30000)
    check("the limit counts characters, not bytes", status == 200, (status, f"{seconds:.1f}s"))

    # Within the character limit, but too big to be stored once rendered:
    # a refusal the client must not retry, never a 429 or an emptied post.
    for what, text in (("two-byte letters", "\u00e9" * limit), ("line breaks", "a\n" * 20000),
                       ("quote marks", '"' * 12000)):
        status, body, seconds = post(text)
        check(f"a post of {what} too big to store is refused with 422", status == 422,
              (status, str(body)[:120]))

    status, body, _ = post("to be edited")
    if status == 200:
        for text, wanted in (("x" * (limit + 1), "too long"), ('"' * 12000, "too big to store")):
            code, answer = it.api("PUT", f"/api/v1/statuses/{body['id']}", dave, {"status": text})
            check(f"an edit {wanted} is refused with 422", code == 422, (code, str(answer)[:120]))

    legal = it.note("bob", "large", "word " * 12000)
    start = time.monotonic()
    it.deliver("bob", it.activity("Create", BOB, legal))
    arrived = until(lambda: it.status_of(alice, legal["id"]), timeout=60)
    check("a 60k-character post from a peer is served in under 15s",
          arrived and time.monotonic() - start < 15, f"{time.monotonic() - start:.1f}s")

    huge = it.note("bob", "huge", "word " * 40000)
    status = it.deliver("bob", it.activity("Create", BOB, huge))
    check("a peer post over the document limit is refused", status >= 400, status)


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="dasyure-authz-") as tmp:
        it = Instance(Path(tmp))
        it.certificates()
        it.actors()
        try:
            it.start()
            app = it.app()
            alice = it.token(app, "alice")
            wanted = sys.argv[1:]
            for name, step in (
                    ("signer", lambda: signer_is_the_actor(it, alice)),
                    ("forwarded", lambda: forwarded_edits(it, alice)),
                    ("mentions", lambda: reply_mentions(it, alice)),
                    ("domain", lambda: own_domain_ids(it, alice)),
                    ("visibility", lambda: visibility(it, app)),
                    ("scopes", lambda: scopes(it)),
                    ("grants", lambda: token_grants(it)),
                    ("length", lambda: long_posts(it, app, alice))):
                if wanted and name not in wanted:
                    continue
                print(f"-- {name}", flush=True)
                try:
                    step()
                except Exception as error:  # one broken group must not hide the rest
                    check(f"{name}: ran to the end", False, repr(error))
        finally:
            it.stop()
    print(f"{len(failures)} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
