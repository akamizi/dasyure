"""Fake ActivityPub peer for the smoke test (S2S only).

Serves discovery (webfinger, nodeinfo 2.0/2.1, host-meta), actors,
collections and objects; signs its own requests; verifies the HTTP
Signature of everything posted to its inboxes against the sender's
published key; auto-accepts Follow; records every request it serves and
every activity it receives.  It never serves a C2S API: Dasyure is the
C2S server under test and VJM is the client.
"""
import base64
import hashlib
import http.client
import http.server
import json
import os
import re
import socket
import ssl
import subprocess
import tempfile
import threading
import time
from email.utils import formatdate
from pathlib import Path
from urllib.parse import urlsplit, parse_qs

IMPLEMENTS_RFC9421 = {"href": "https://datatracker.ietf.org/doc/html/rfc9421", "name": "RFC-9421: HTTP Message Signatures"}

PUBLIC = "https://www.w3.org/ns/activitystreams#Public"
PINNED: dict[str, str] = {}


def sha256_digest(body: bytes) -> str:
    return "SHA-256=" + base64.b64encode(hashlib.sha256(body).digest()).decode()


def sign_headers(private_key: Path, key_id: str, method: str, path: str, host: str,
                 body: bytes, signed_names: str = "(request-target) host date digest",
                 content_type: str = "application/activity+json", extra: dict | None = None) -> dict:
    """Signature headers in the shape GTS/snac/Dasyure exchange; a recorded
    peer's header list and content type can be replayed verbatim."""
    date = formatdate(usegmt=True)
    digest = sha256_digest(body)
    values = {"host": host, "date": date, "digest": digest, "content-type": content_type,
              **{k.lower(): v for k, v in (extra or {}).items()}}
    lines = []
    for name in signed_names.split():
        lines.append(f"(request-target): {method.lower()} {path}" if name == "(request-target)"
                     else f"{name}: {values.get(name, '')}")
    signature = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", str(private_key)],
        input="\n".join(lines).encode(), check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout
    return {"Host": host, "Date": date, "Digest": digest,
            "Content-Type": content_type, **(extra or {}),
            "Signature": f'keyId="{key_id}",algorithm="rsa-sha256",'
                         f'headers="{signed_names}",'
                         f'signature="{base64.b64encode(signature).decode()}"'}


def http_json(method: str, url: str, headers: dict | None = None, body: bytes | None = None,
              timeout: float = 10):
    parts = urlsplit(url)
    # Hosts the recorder pins to loopback addresses (the host resolver sends
    # *.localhost.localdomain to ::1); TLS still verifies the real hostname.
    addr = PINNED.get(parts.hostname, parts.hostname)
    if parts.scheme == "https":
        # The smoke TLS fixture's certificate, as production trusts its ingress.
        context = ssl.create_default_context(cafile=os.environ.get("SSL_CERT_FILE"))
        conn = http.client.HTTPSConnection(parts.hostname, parts.port or 443, timeout=timeout, context=context)
        if addr != parts.hostname:
            sock = socket.create_connection((addr, parts.port or 443), timeout)
            conn.sock = context.wrap_socket(sock, server_hostname=parts.hostname)
    else:
        conn = http.client.HTTPConnection(addr, parts.port or 80, timeout=timeout)
    path = parts.path + ("?" + parts.query if parts.query else "")
    headers = {"User-Agent": "dasyure-smoke/1", **(headers or {})}  # GTS answers 418 without one
    conn.request(method, path, body=body, headers=headers)
    response = conn.getresponse()
    data = response.read()
    conn.close()
    return response.status, dict(response.getheaders()), data


class PeerStub:
    def __init__(self, authority_host: str = "localhost.localdomain", port: int = 0):
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", port), self._handler())
        self.port = self.server.server_address[1]
        self.authority = f"{authority_host}:{self.port}"
        self.base = f"http://{self.authority}"
        self.authority_host = authority_host
        # A server that is there but busy: when not 0, the status every GET
        # gets (503, or 408 for one that times out).
        self.busy = 0
        self.keys = tempfile.TemporaryDirectory(prefix="peer-stub-key-")
        self.private_key = Path(self.keys.name) / "key.pem"
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt",
                        "rsa_keygen_bits:2048", "-out", str(self.private_key)],
                       check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.public_key = subprocess.run(
            ["openssl", "pkey", "-in", str(self.private_key), "-pubout"],
            check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout
        self.actors: dict[str, dict] = {}
        # Actors that sign with a key of their own (rotate_key), not the stub's.
        self.actor_keys: dict[str, Path] = {}
        self.objects: dict[str, dict] = {}
        # What an actor's outbox lists; empty unless a test fills it.
        self.outboxes: dict[str, list] = {}
        self.served: list[dict] = []      # every GET/POST handled
        self.inbox: list[dict] = []       # activities received, with signature verdict
        self.key_cache: dict[str, str] = {}
        self.inbox_status: dict[str, int] = {}  # actor name -> status its inbox answers instead of 202
        self.gone: set[str] = set()  # actor names whose actor document answers 410 Gone
        # Inbox owner -> seconds its inbox takes to answer: a slow server.
        # Each received item gets "t_end", when the answer was sent.
        self.inbox_delay: dict[str, float] = {}
        # Paths this peer serves only to a signed GET, 401 otherwise, as a
        # server in authorized fetch does.
        self.signed_only: set[str] = set()
        # Paths whose GET gets no answer: the connection is closed.
        self.mute: set[str] = set()
        # Paths answered as given, (status, content type, body): a peer
        # that answers with something other than ActivityPub.
        self.raw: dict[str, tuple] = {}
        #  What the three instance-policy probes say about us.  "clear"
        #  means this peer is not blocking us; "silence" and "suspend"
        #  are the two measures it can have taken; "opaque" answers
        #  nothing at all, which is a different state entirely and is
        #  judged by time rather than by refusal.
        self.policy_stance: str = "clear"
        #  Hosts this peer says it has measures against -- ours, when a
        #  scenario wants to be on the receiving end of one.
        self.policy_subjects: list[str] = []
        #  RFC 9421 signatures: this peer says it verifies them (FEP-844e,
        #  on its Application) and does; "refuse" makes it answer 401 to
        #  one, as a peer that declared what it cannot do.
        self.rfc9421: str = "accept"
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)

    def expose(self, scheme: str, port: int) -> None:
        """Public identity of the stub when a TLS proxy fronts it (call before add_actor)."""
        self.authority = f"{self.authority_host}:{port}"
        self.base = f"{scheme}://{self.authority}"
        # Actors that never answer a Follow, neither Accept nor Reject.
        self.silent_follow: set[str] = set()
        # FEP-8fcf: per actor, the followers on the receiving server that
        # its /followers_synchronization/<name> lists.
        self.sync_lists: dict[str, list[str]] = {}

    # ----- identities -------------------------------------------------
    def add_actor(self, name: str, shared_inbox: bool = True) -> str:
        """An actor; without shared_inbox every delivery lands in /inbox/<name>,
        which is what a per-actor inbox status (inbox_status) needs."""
        actor = f"{self.base}/actors/{name}"
        self.actors[name] = {
            "@context": ["https://www.w3.org/ns/activitystreams",
                         "https://w3id.org/security/v1"],
            "id": actor, "type": "Person", "preferredUsername": name, "name": name,
            "inbox": f"{self.base}/inbox/{name}", "outbox": f"{self.base}/outbox/{name}",
            "followers": f"{self.base}/followers/{name}",
            "following": f"{self.base}/following/{name}",
            # GoToSocial aborts the whole actor dereference when "featured" is missing.
            "featured": f"{self.base}/featured/{name}",
            "publicKey": {"id": actor + "#main-key", "owner": actor,
                          "publicKeyPem": self.public_key},
        }
        if shared_inbox:
            self.actors[name]["endpoints"] = {"sharedInbox": f"{self.base}/inbox"}
        return actor

    def add_instance_actor(self) -> str:
        """The server's own actor, an Application, as Mastodon has one."""
        actor = self.add_actor("instance")
        self.actors["instance"]["type"] = "Application"
        self.actors["instance"]["implements"] = [IMPLEMENTS_RFC9421]
        return actor

    def actor_id(self, name: str) -> str:
        return f"{self.base}/actors/{name}"

    def add_object(self, obj: dict) -> str:
        self.objects[obj["id"]] = obj
        return obj["id"]

    def note(self, name: str, content: str, *, ident: str, in_reply_to: str | None = None) -> dict:
        actor = self.actor_id(name)
        obj = {"id": f"{self.base}/objects/{ident}", "type": "Note", "attributedTo": actor,
               "content": f"<p>{content}</p>", "published": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
               "to": [PUBLIC], "cc": [f"{self.base}/followers/{name}"]}
        if in_reply_to:
            obj["inReplyTo"] = in_reply_to
        self.add_object(obj)
        return obj

    def activity(self, name: str, kind: str, obj, *, ident: str, to=None, cc=None) -> dict:
        actor = self.actor_id(name)
        act = {"@context": "https://www.w3.org/ns/activitystreams",
               "id": f"{self.base}/activities/{ident}", "type": kind, "actor": actor, "object": obj,
               "to": to if to is not None else [PUBLIC],
               "cc": cc if cc is not None else [f"{self.base}/followers/{name}"]}
        return act

    # ----- client side --------------------------------------------------
    def signed_headers(self, name: str, method: str, path: str, host: str, body: bytes, **shape) -> dict:
        return sign_headers(self.actor_keys.get(name, self.private_key), self.actor_id(name) + "#main-key",
                            method, path, host, body, **shape)

    def rotate_key(self, name: str, *, publish: bool = True) -> None:
        """A new key for one actor, as a server that rotated it; with
        publish=False the actor document keeps the old one (a forger)."""
        key = Path(self.keys.name) / f"key-{name}-{time.time_ns()}.pem"
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt",
                        "rsa_keygen_bits:2048", "-out", str(key)],
                       check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.actor_keys[name] = key
        if publish:
            self.actors[name]["publicKey"]["publicKeyPem"] = subprocess.run(
                ["openssl", "pkey", "-in", str(key), "-pubout"],
                check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout

    def deliver(self, name: str, inbox_url: str, activity: dict,
                extra: dict | None = None) -> tuple[int, bytes]:
        """Extra headers go inside the signature, as Mastodon signs its
        Collection-Synchronization."""
        body = json.dumps(activity).encode()
        parts = urlsplit(inbox_url)
        host = parts.netloc
        shape = ({"extra": extra,
                  "signed_names": "(request-target) host date digest " + " ".join(k.lower() for k in extra)}
                 if extra else {})
        headers = self.signed_headers(name, "POST", parts.path, host, body, **shape)
        status, _, data = http_json("POST", inbox_url, headers, body)
        return status, data

    # ----- verification -------------------------------------------------
    def public_key_for(self, key_id: str) -> str | None:
        if key_id in self.key_cache:
            return self.key_cache[key_id]
        actor_url = key_id.split("#", 1)[0]
        try:
            status, _, data = http_json("GET", actor_url, {"Accept": "application/activity+json",
                                                          "Host": urlsplit(actor_url).netloc})
            if status != 200:
                return None
            doc = json.loads(data)
            pem = doc.get("publicKey", {}).get("publicKeyPem")
            if pem:
                self.key_cache[key_id] = pem
            return pem
        except (OSError, ValueError):
            return None

    def verify_rfc9421(self, method: str, path: str, headers: dict, body: bytes) -> tuple[bool, str]:
        """The RFC 9421 profile Dasyure signs with: @method, @authority,
        @path and content-digest, rsa-v1_5-sha256."""
        if self.rfc9421 == "refuse":
            return False, "refused-rfc9421"
        sig_input = re.fullmatch(r'sig1=\((.*?)\)(.*)', headers.get("signature-input", ""))
        signature = re.fullmatch(r'sig1=:(.*):', headers.get("signature", ""))
        if not sig_input or not signature:
            return False, "no-signature"
        params = {k: v.strip('"') for k, v in re.findall(r';([a-z]+)=("[^"]*"|[^;]*)', sig_input.group(2))}
        if params.get("alg") != "rsa-v1_5-sha256":
            return False, "bad-algorithm"
        if headers.get("content-digest") != "sha-256=:" + base64.b64encode(hashlib.sha256(body).digest()).decode() + ":":
            return False, "digest-mismatch"
        values = {"@method": method.upper(), "@authority": headers.get("host", "").lower(),
                  "@path": path, "content-digest": headers.get("content-digest", "")}
        names = re.findall(r'"([^"]+)"', sig_input.group(1))
        # A header field is signed as its value, as Collection-Synchronization is.
        values.update({name: headers.get(name, "").strip() for name in names
                       if not name.startswith("@") and name not in values})
        if any(name not in values for name in names):
            return False, "unknown-component"
        base = "\n".join([f'"{name}": {values[name]}' for name in names]
                         + [f'"@signature-params": ({sig_input.group(1)}){sig_input.group(2)}'])
        pem = self.public_key_for(params.get("keyid", ""))
        if not pem:
            return False, "key-unavailable"
        with tempfile.TemporaryDirectory(prefix="peer-stub-verify-") as tmp:
            Path(tmp, "pub.pem").write_text(pem)
            Path(tmp, "sig.bin").write_bytes(base64.b64decode(signature.group(1)))
            Path(tmp, "signed.txt").write_text(base)
            if subprocess.run(["openssl", "dgst", "-sha256", "-verify", f"{tmp}/pub.pem",
                               "-signature", f"{tmp}/sig.bin", f"{tmp}/signed.txt"],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode == 0:
                return True, "ok"
        return False, "bad-signature"

    def verify(self, method: str, path: str, headers: dict, body: bytes) -> tuple[bool, str]:
        if "signature-input" in headers:
            return self.verify_rfc9421(method, path, headers, body)
        signature = headers.get("signature", "")
        params = {}
        for part in signature.split(","):
            if "=" in part:
                key, value = part.split("=", 1)
                params[key.strip()] = value.strip().strip('"')
        if not params.get("keyId") or not params.get("signature"):
            return False, "no-signature"
        if headers.get("digest") != sha256_digest(body):
            return False, "digest-mismatch"
        pem = self.public_key_for(params["keyId"])
        if not pem:
            return False, "key-unavailable"
        def signing_string(host_value: str) -> str:
            lines = []
            for name in params.get("headers", "date").split():
                if name == "(request-target)":
                    lines.append(f"(request-target): {method.lower()} {path}")
                elif name == "host":
                    lines.append(f"host: {host_value}")
                else:
                    lines.append(f"{name}: {headers.get(name, '')}")
            return "\n".join(lines)

        host = headers.get("host", "")
        # Honk signs "host" without the port it actually sends: accept that
        # variant too, and say so in the verdict so the corpus records it.
        variants = [("ok", signing_string(host))]
        if ":" in host:
            variants.append(("ok-host-without-port", signing_string(host.split(":", 1)[0])))
        with tempfile.TemporaryDirectory(prefix="peer-stub-verify-") as tmp:
            Path(tmp, "pub.pem").write_text(pem)
            Path(tmp, "sig.bin").write_bytes(base64.b64decode(params["signature"]))
            for verdict, signed in variants:
                Path(tmp, "signed.txt").write_text(signed)
                if subprocess.run(["openssl", "dgst", "-sha256", "-verify", f"{tmp}/pub.pem",
                                   "-signature", f"{tmp}/sig.bin", f"{tmp}/signed.txt"],
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode == 0:
                    return True, verdict
        return False, "bad-signature"

    # ----- server side --------------------------------------------------
    def _collection(self, ident: str, items: list | None = None) -> dict:
        items = items or []
        return {"@context": "https://www.w3.org/ns/activitystreams", "id": ident,
                "type": "OrderedCollection", "totalItems": len(items), "orderedItems": items}

    def _route(self, path: str, query: dict):
        if path in self.raw:
            return self.raw[path]
        base = self.base
        if path == "/.well-known/webfinger":
            resource = (query.get("resource") or [""])[0]
            name = resource.removeprefix("acct:").split("@")[0]
            if name in self.actors:
                return 200, "application/jrd+json", {
                    "subject": f"acct:{name}@{self.authority}", "aliases": [self.actor_id(name)],
                    "links": [{"rel": "self", "type": "application/activity+json",
                               "href": self.actor_id(name)}]}
            return 404, "application/json", {}
        if path == "/.well-known/nodeinfo":
            links = [
                {"rel": "http://nodeinfo.diaspora.software/ns/schema/2.0", "href": f"{base}/nodeinfo/2.0"},
                {"rel": "http://nodeinfo.diaspora.software/ns/schema/2.1", "href": f"{base}/nodeinfo/2.1"}]
            # The instance actor, where FEP-2677 says to look for it; until
            # a test adds one, an Application that only lists what this
            # peer implements (FEP-844e).
            links.append({"rel": "https://www.w3.org/ns/activitystreams#Application",
                          "href": self.actor_id("instance") if "instance" in self.actors
                          else f"{base}/application"})
            return 200, "application/json", {"links": links}
        if path == "/application":
            return 200, "application/activity+json", {
                "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/844e"],
                "id": f"{base}/application", "type": "Application", "name": "peer-stub",
                "implements": [IMPLEMENTS_RFC9421]}
        if path in ("/nodeinfo/2.0", "/nodeinfo/2.1"):
            version = path.rsplit("/", 1)[1]
            return 200, "application/json", {
                "version": version, "software": {"name": "peer-stub", "version": "0.1"},
                "protocols": ["activitypub"], "services": {"inbound": [], "outbound": []},
                "openRegistrations": False,
                "usage": {"users": {"total": len(self.actors)}, "localPosts": len(self.objects)},
                "metadata": {}}
        if path == "/api/v1/instance/domain_blocks":
            if self.policy_stance == "opaque":
                return 404, "application/json", {}
            if self.policy_stance in ("silence", "suspend"):
                return 200, "application/json", [
                    {"domain": host, "severity": self.policy_stance}
                    for host in self.policy_subjects]
            return 200, "application/json", []
        if path == "/api/v1/accounts/lookup" or path == "/api/v2/search":
            if self.policy_stance == "opaque":
                return 404, "application/json", {}
            wanted = (query.get("acct") or query.get("q") or [""])[0].lstrip("@")
            account = {
                "acct": wanted,
                "url": f"https://{wanted.split('@')[-1]}/users/{wanted.split('@')[0]}",
                "uri": f"https://{wanted.split('@')[-1]}/users/{wanted.split('@')[0]}",
                #  A silence is "limited" and a suspension is "suspended";
                #  a peer with no measure against us reports neither.
                "limited": self.policy_stance == "silence",
                "suspended": self.policy_stance == "suspend"}
            if path == "/api/v2/search":
                return 200, "application/json", {"accounts": [account]}
            return 200, "application/json", account
        if path == "/.well-known/host-meta":
            xml = (f'<?xml version="1.0" encoding="UTF-8"?><XRD xmlns="http://docs.oasis-open.org/ns/xri/xrd-1.0">'
                   f'<Link rel="lrdd" template="{base}/.well-known/webfinger?resource={{uri}}"/></XRD>')
            return 200, "application/xrd+xml", xml
        for prefix, maker in (("/actors/", lambda n: self.actors.get(n)),
                              ("/followers/", lambda n: self._collection(f"{base}/followers/{n}") if n in self.actors else None),
                              ("/following/", lambda n: self._collection(f"{base}/following/{n}") if n in self.actors else None),
                              ("/outbox/", lambda n: self._collection(f"{base}/outbox/{n}", self.outboxes.get(n))
                               if n in self.actors else None),
                              ("/featured/", lambda n: self._collection(f"{base}/featured/{n}") if n in self.actors else None)):
            if path.startswith(prefix):
                doc = maker(path[len(prefix):])
                return (200, "application/activity+json", doc) if doc else (404, "application/json", {})
        if path.startswith("/followers_synchronization/"):
            name = path.rsplit("/", 1)[1]
            if name in self.sync_lists:
                return 200, "application/activity+json", self._collection(f"{base}{path}", self.sync_lists[name])
            return 404, "application/json", {}
        if path.startswith("/emoji/") and path.endswith(".png"):
            # A 1x1 PNG, the same for every name: an emoji to cache.
            return 200, "image/png", base64.b64decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")
        if path.startswith("/objects/") or f"{base}{path}" in self.objects:
            doc = self.objects.get(f"{base}{path}")
            # Served standalone, an object is a JSON-LD document: GTS drops
            # one without @context without logging anything.
            doc = {"@context": "https://www.w3.org/ns/activitystreams", **doc} if doc else None
            return (200, "application/activity+json", doc) if doc else (404, "application/json", {})
        return 404, "application/json", {}

    def _handler(self):
        stub = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def _send(self, status: int, content_type: str, payload):
                body = (payload if isinstance(payload, bytes)
                        else payload.encode() if isinstance(payload, str)
                        else json.dumps(payload).encode())
                self.send_response(status)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                parts = urlsplit(self.path)
                if parts.path in stub.mute:
                    self.close_connection = True
                    return
                status, content_type, payload = (
                    (stub.busy, "text/plain", "Temporarily unavailable.") if stub.busy
                    else (401, "text/plain", "Signature required.")
                    if parts.path in stub.signed_only and not self.headers.get("Signature")
                    else (410, "application/json", {"error": "gone"})
                    if parts.path.startswith("/actors/") and parts.path.split("/")[2] in stub.gone
                    else stub._route(parts.path, parse_qs(parts.query)))
                with stub.lock:
                    stub.served.append({"t": time.time(), "method": "GET", "path": self.path,
                                        "status": status,
                                        "headers": {k.lower(): v for k, v in self.headers.items()}})
                self._send(status, content_type, payload)

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length)
                headers = {k.lower(): v for k, v in self.headers.items()}
                parts = urlsplit(self.path)
                if not (parts.path == "/inbox" or parts.path.startswith("/inbox/")):
                    self._send(404, "application/json", {})
                    return
                valid, verdict = stub.verify("POST", parts.path, headers, body)
                try:
                    activity = json.loads(body)
                except ValueError:
                    activity = {"_raw": body.decode("utf-8", "replace")}
                item = {"t": time.time(), "path": parts.path, "headers": headers,
                        "activity": activity, "signature": verdict,
                        "profile": "rfc9421" if "signature-input" in headers else "cavage",
                        "raw": body.decode("utf-8", "replace")}
                with stub.lock:
                    stub.inbox.append(item)
                    stub.served.append({"t": time.time(), "method": "POST", "path": self.path,
                                        "status": 202 if valid else 401, "signature": verdict})
                if not valid:
                    self._send(401, "application/json", {"error": verdict})
                    return
                owner = parts.path.rsplit("/", 1)[1] if parts.path.startswith("/inbox/") else ""
                if owner in stub.inbox_status:
                    with stub.lock:
                        stub.served[-1]["status"] = stub.inbox_status[owner]
                    self._send(stub.inbox_status[owner], "application/json", {"error": "rejected"})
                    return
                if stub.inbox_delay.get(owner):
                    time.sleep(stub.inbox_delay[owner])
                self._send(202, "application/json", {})
                item["t_end"] = time.time()
                if activity.get("type") == "Follow":
                    threading.Thread(target=stub._auto_accept, args=(activity, parts.path), daemon=True).start()

            def log_message(self, format, *args):
                return

        return Handler

    def _auto_accept(self, follow: dict, path: str) -> None:
        name = path.rsplit("/", 1)[1] if path.startswith("/inbox/") else None
        target = follow.get("object")
        if isinstance(target, dict):
            target = target.get("id", "")
        if not name:
            name = str(target).rsplit("/", 1)[-1]
        if name in self.silent_follow:
            return
        if name not in self.actors:
            return
        try:
            _, _, data = http_json("GET", follow["actor"], {"Accept": "application/activity+json",
                                                            "Host": urlsplit(follow["actor"]).netloc})
            inbox = json.loads(data)["inbox"]
            accept = self.activity(name, "Accept", follow, ident=f"accept-{int(time.time_ns())}",
                                   to=[follow["actor"]], cc=[])
            self.deliver(name, inbox, accept)
        except (OSError, ValueError, KeyError):
            return

    # ----- lifecycle ----------------------------------------------------
    def received(self, kind: str, *, actor: str | None = None) -> list[dict]:
        with self.lock:
            return [item for item in self.inbox
                    if item["activity"].get("type") == kind
                    and (actor is None or item["activity"].get("actor") == actor)]

    def wait_for(self, kind: str, count: int = 1, timeout: float = 30, **match) -> list[dict]:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            items = self.received(kind, **match)
            if len(items) >= count:
                return items
            time.sleep(0.2)
        raise AssertionError(f"stub never received {count} x {kind}: got {len(self.received(kind, **match))}")

    def dump(self, directory: Path) -> None:
        directory.mkdir(parents=True, exist_ok=True)
        with self.lock:
            (directory / "stub-served.json").write_text(json.dumps(self.served, indent=1, default=str))
            (directory / "stub-inbox.json").write_text(json.dumps(self.inbox, indent=1, default=str))

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, exc_type, exc, tb):
        self.server.shutdown()
        self.thread.join(timeout=5)
        self.server.server_close()
        self.keys.cleanup()
