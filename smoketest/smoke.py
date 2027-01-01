#!/usr/bin/env python3
"""The smoke test: peer stub + Dasyure (amd64 image) + VJM + operf.

Use cases are VJM sessions: a signed S2S delivery to Dasyure's inbox, as
GTS/snac would send it, followed by a C2S read that proves the effect.  All
sessions run in parallel; the stub records what Dasyure delivers back and
the log is checked once at the end.  operf samples Dasyure for the whole
VJM run and the per-library report lands in the artifacts.

  XENO_IMAGE=dasyure:counters-amd64 python3 smoketest/smoke.py
"""
import argparse
import base64
import concurrent.futures
import email.utils
import hashlib
import html
import uuid
import http.client
import json
import random
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from datetime import date, datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lemmy_shape  # noqa: E402
from peer_stub import PeerStub, http_json, sign_headers, PUBLIC  # noqa: E402
from testbook import ROOT, compile_book, expand_cases  # noqa: E402
from vjm_runner import check_results, make_certificate, tls_fixture  # noqa: E402
import urllib.parse  # noqa: E402

XENO_IMAGE = os.environ.get("XENO_IMAGE", "dasyure:counters-amd64")
UID = "loginuser"
SECOND_UID = "dasyure"
# Another name lets another run go at the same time.
CONTAINER = os.environ.get("XENO_CONTAINER", "xeno-smoke")
T0 = time.monotonic()


def fnv_lane(host: str) -> int:
    """The lane of a host, as V2_Lane_Of_Host computes it: FNV-1a of the
    host in lower case, modulo eight."""
    value = 2166136261
    for byte in host.lower().encode():
        value = ((value ^ byte) * 16777619) & 0xFFFFFFFF
    return value % 8


def pick_lane_hosts(count: int) -> list[str]:
    """Names for servers in lanes of their own, none in the lane of the
    stub's host: each is another server to Dasyure, resolved to the
    stub by the container's hosts file."""
    taken = {fnv_lane("localhost.localdomain")}
    hosts = []
    for index in range(1000):
        host = f"lane-{index}.smoke.localdomain"
        if fnv_lane(host) not in taken:
            taken.add(fnv_lane(host))
            hosts.append(host)
            if len(hosts) == count:
                return hosts
    raise AssertionError("no hosts in distinct lanes")


LANE_HOSTS = pick_lane_hosts(7)


def phase(label: str) -> None:
    print(f"ok {label} +{time.monotonic() - T0:.1f}s", flush=True)


AS_ME = ["--user", f"{os.getuid()}:{os.getgid()}"]


def run(cmd: list[str], **kw) -> str:
    return subprocess.run(cmd, check=True, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, **kw).stdout


# What an idle server may ask of its filesystem's metadata.  On NFS each of
# these is a round trip to the NAS: the folders were made again, chmod'ed
# and fsync'ed on every pass of every folder thread, and the timed folders
# were listed every second, which kept a NAS busy with nothing to do.
IDLE_SYSCALLS = ("openat,open,creat,chmod,fchmod,fchmodat,access,faccessat,faccessat2,"
                 "stat,lstat,newfstatat,statx,getdents64,fsync,fdatasync,"
                 "mkdir,mkdirat,rename,renameat,renameat2,unlink,unlinkat,rmdir")
IDLE_WINDOW_S = 30
IDLE_SETTLE_S = 10
# Measured on this smoke's idle server: 1.4.28 made 373,091 calls in the
# window (34,578 chmod, 69,168 fsync), 1.4.29 between 4,098 and 12,542,
# none a chmod.  The ceiling leaves room for the maintenance loop, the
# final folders' sweeps and the once-a-minute look of each folder
# thread, not for a pass that remakes the layout.
IDLE_CEILING = 40_000


def idle_metadata_ops(seconds: int = IDLE_WINDOW_S) -> tuple[int | None, str]:
    """Counts the server's metadata syscalls for `seconds`: strace -c -f,
    attached from a sidecar in the server's pid namespace.  None when the
    image carries no strace (the minima)."""
    probe = subprocess.run(["docker", "exec", CONTAINER, "/usr/bin/strace", "-V"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if probe.returncode != 0:
        return None, "no strace in the image"
    traced = subprocess.run(
        # As root: a capability added to a container whose user is not
        # root never becomes effective, and Yama lets a plain user trace
        # only its own children.  It writes nothing but its report.
        ["docker", "run", "--user", "0", "--rm", "--pid", f"container:{CONTAINER}",
         "--cap-add", "SYS_PTRACE", "--entrypoint", "/usr/bin/timeout", XENO_IMAGE,
         "-s", "INT", str(seconds), "/usr/bin/strace", "-c", "-f", "-p", "1",
         "-e", f"trace={IDLE_SYSCALLS}"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    report = traced.stdout
    total = None
    for line in report.splitlines():
        fields = line.split()
        if fields and fields[-1] == "total":
            # % time, seconds, usecs/call, calls, [errors,] total
            total = int(fields[3])
    if total is None:
        raise AssertionError(f"strace gave no summary (exit {traced.returncode}):\n{report}")
    return total, report


def metadata_trace_start() -> subprocess.Popen | None:
    """Starts counting the server's metadata syscalls, as the idle gate
    does, until metadata_trace_stop; None when the image has no strace."""
    probe = subprocess.run(["docker", "exec", CONTAINER, "/usr/bin/strace", "-V"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if probe.returncode != 0:
        return None
    return subprocess.Popen(
        ["docker", "run", "--user", "0", "--rm", "--name", f"{CONTAINER}-strace",
         "--pid", f"container:{CONTAINER}", "--cap-add", "SYS_PTRACE",
         "--entrypoint", "/usr/bin/strace", XENO_IMAGE,
         "-c", "-f", "-p", "1", "-e", f"trace={IDLE_SYSCALLS}"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)


def metadata_trace_stop(traced: subprocess.Popen | None) -> tuple[int | None, str]:
    if traced is None:
        return None, "no strace in the image"
    subprocess.run(["docker", "kill", "-s", "INT", f"{CONTAINER}-strace"],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    report, _ = traced.communicate(timeout=60)
    total = None
    for line in report.splitlines():
        fields = line.split()
        if fields and fields[-1] == "total":
            total = int(fields[3])
    return total, report


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Dasyure:
    """Dasyure from the amd64 image, plain HTTP on `port`, advertised as
    https behind the TLS fixture on `canonical_host` (as in production)."""

    def __init__(self, artifacts: Path, port: int, canonical_host: str, certificate: Path):
        self.port = port
        self.host = canonical_host
        self.base = f"https://{self.host}"
        self.data = artifacts / "dasyure-data"
        self.data.mkdir(parents=True)
        # libcurl trusts the system bundle only: hand the container the
        # image's bundle plus the smoke certificate, mounted over it read-only.
        # Copied out, not cat'ed: the production image has no shell and no cat.
        image_bundle = artifacts / "image-ca-bundle.crt"
        holder = run(["docker", "create", XENO_IMAGE]).strip()
        try:
            run(["docker", "cp", f"{holder}:/etc/ssl/certs/ca-certificates.crt", str(image_bundle)])
        finally:
            subprocess.run(["docker", "rm", holder], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # The hosts file the host network lends, and the lane servers'
        # names, which all lead to the stub.  Not --add-host: that writes
        # a file of its own, where localhost is ::1 first.
        self.hosts = artifacts / "hosts"
        self.hosts.write_text(Path("/etc/hosts").read_text() + "".join(
            f"127.0.0.1 {host}\n" for host in LANE_HOSTS))
        self.ca_bundle = artifacts / "ca-bundle.crt"
        self.ca_bundle.write_text(image_bundle.read_text() + certificate.read_text())
        (self.data / "server.json").write_text(json.dumps({
            "address": "127.0.0.1", "port": self.port, "host": self.host, "prefix": "",
            "protocol": "https", "debug": True, "queue_timeout": 5, "queue_timeout_2": 10,
            "title": "Smoke Dasyure", "short_description": "Smoke nodeinfo description",
            "admin_email": "accounts@smoke.example", "admin_account": UID,
            "http_headers": {"x-smoke-config-header": "snac-http-headers"},
            "vkey": "configured-vapid-key"}, indent=1))
        self.data.chmod(0o777)
        output = run(["docker", "run", *AS_ME, "--rm", "-v", f"{self.data}:/var/lib/dasyure/data",
                      XENO_IMAGE, "adduser", "/var/lib/dasyure/data", UID])
        match = re.search(r"User password is (\S+)", output)
        if not match:
            raise AssertionError(f"adduser printed no password: {output}")
        self.password = match.group(1)
        # The response-only cases in http_cases.json also expect a "dasyure" user.
        output = run(["docker", "run", *AS_ME, "--rm", "-v", f"{self.data}:/var/lib/dasyure/data",
                      XENO_IMAGE, "adduser", "/var/lib/dasyure/data", SECOND_UID])
        self.second_password = re.search(r"User password is (\S+)", output).group(1)
        # Edited here, not by a sed in the image: the production image has none.
        user_json = self.data / "user" / UID / "user.json"
        user_json.write_text(user_json.read_text().replace(
            '"disable_follow_maturity_gate":false', '"disable_follow_maturity_gate":true'))
        self.actor = f"{self.base}/{UID}"
        self.inbox = f"{self.base}/inbox"
        # The log of a container this run replaced (restart).
        self.earlier_log = ""
        # Extra docker run arguments for the next start only (the stall test).
        self.extra_env: list[str] = []

    def start(self) -> None:
        subprocess.run(["docker", "rm", "-f", CONTAINER], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # DASYURE_SMOKE_STRACE=1 runs Dasyure under strace (file opens
        # only) to see which files the process keeps touching; the image must
        # carry strace (e.g. a derived one: FROM <image>; apt-get install strace).
        # The trace lands in the artifacts as strace.txt.
        tracer = ["--cap-add", "SYS_PTRACE", "--entrypoint", "/usr/bin/strace"] \
            if os.environ.get("DASYURE_SMOKE_STRACE") == "1" else []
        # DASYURE_SMOKE_TWIN=1 runs the unstripped twin instead: the same
        # code with its symbols, which memleak-bpfcc -O needs to find malloc.
        twin = ["--entrypoint", "/usr/local/lib/dasyure/dasyure"] \
            if not tracer and os.environ.get("DASYURE_SMOKE_TWIN") == "1" else []
        command = (["-f", "-e", "trace=openat", "-o", "/var/lib/dasyure/data/strace.txt",
                    "/usr/local/bin/dasyure"] if tracer else []) + ["httpd", "/var/lib/dasyure/data"]
        run(["docker", "run", *AS_ME, "-d", "--name", CONTAINER, "--network", "host",
             "-e", "DASYURE_CONFIG=/var/lib/dasyure/data/server.json",
             "-e", "DASYURE_ALLOW_LOOPBACK_OUTBOUND=1",
             # The leak rounds read the heap row at the moment they ask.
             "-e", "DASYURE_FRESH_HEAP=1", *self.extra_env,
             "-v", f"{self.hosts}:/etc/hosts:ro",
             "-v", f"{self.ca_bundle}:/etc/ssl/certs/ca-certificates.crt:ro",
             "-v", f"{self.data}:/var/lib/dasyure/data", *tracer, *twin, XENO_IMAGE, *command])
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            try:
                status, _, _ = http_json("GET", f"http://127.0.0.1:{self.port}/api/v1/instance",
                                         {"Host": self.host, "Accept": "application/json"}, timeout=2)
                if status == 200:
                    return
            except OSError:
                pass
            time.sleep(0.3)
        raise AssertionError("dasyure did not come up")

    def pid(self) -> int:
        return int(run(["docker", "inspect", "-f", "{{.State.Pid}}", CONTAINER]).strip())

    def log(self) -> str:
        return self.earlier_log + subprocess.run(
            ["docker", "logs", CONTAINER], text=True, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT).stdout

    def shutdown(self) -> None:
        """Stopped as a deploy stops it, its log kept for the checks."""
        began = time.monotonic()
        subprocess.run(["docker", "stop", "-t", "20", CONTAINER],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        took = time.monotonic() - began
        self.earlier_log = self.log()
        # A SIGTERM must end the process: 137 is Docker's SIGKILL after the
        # grace period, what every deploy did while a task was left running.
        code = run(["docker", "inspect", "-f", "{{.State.ExitCode}}", CONTAINER]).strip()
        if code == "137":
            raise AssertionError(f"SIGTERM did not stop the server: killed after {took:.0f} s")
        subprocess.run(["docker", "rm", "-f", CONTAINER],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        # The host network is shared: the next start binds the same port,
        # and libmicrohttpd binds without SO_REUSEADDR, so the connections
        # the stop closed hold it in TIME_WAIT for up to a minute.  A
        # deploy starts in a network of its own and never meets this.
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            with socket.socket() as probe:
                try:
                    probe.bind(("127.0.0.1", self.port))
                    return
                except OSError:
                    pass
            time.sleep(1)
        raise AssertionError(f"port {self.port} still taken after the stop")

    def stop(self) -> None:
        subprocess.run(["docker", "rm", "-f", CONTAINER], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    # An OAuth bearer token, the way a Mastodon client (Tusky) obtains it.
    def oauth_token(self, uid: str = "", password: str = "") -> str:
        def call(method, path, headers, body=None):
            return http_json(method, self.base + path, {"Host": self.host, **headers}, body)
        _, _, data = call("POST", "/api/v1/apps", {"Content-Type": "application/json", "Accept": "application/json"},
                          json.dumps({"client_name": "smoke", "redirect_uris": "urn:ietf:wg:oauth:2.0:oob",
                                      "scope": "read write follow"}).encode())
        app = json.loads(data)
        query = urllib.parse.urlencode({"client_id": app["client_id"], "redirect_uri": "urn:ietf:wg:oauth:2.0:oob",
                                        "response_type": "code", "state": "smoke"})
        status, headers, body = call("GET", f"/oauth/authorize?{query}", {"Accept": "text/html"})
        if status != 200:
            raise AssertionError(f"authorize: {status}")
        text = body.decode("utf-8", "replace")
        nonce = re.search(r'name="xeno_ui_nonce" value="([0-9a-f]{32})"', text)
        guard = re.search(r"instance_gate=[0-9a-f]+", "; ".join(v for k, v in headers.items() if k.lower() == "set-cookie"))
        if not guard:
            raise AssertionError("authorize set no guard cookie")
        # Basic auth on the web UI is checked against this guard as well,
        # so a form post needs both.  The API path never did.
        if not uid:
            self.guard = guard.group(0)
        form = {"login": uid or UID, "passwd": password or self.password, "redir": "urn:ietf:wg:oauth:2.0:oob",
                "cid": app["client_id"], "state": "smoke"}
        if nonce:
            form["xeno_ui_nonce"] = nonce.group(1)
        status, _, body = call("POST", "/oauth/x-snac-login",
                               {"Content-Type": "application/x-www-form-urlencoded", "Accept": "text/html",
                                "Cookie": guard.group(0)}, urllib.parse.urlencode(form).encode())
        if status != 200:
            raise AssertionError(f"login: {status}")
        code = body.decode("utf-8", "replace").split("&state=", 1)[0]
        _, _, data = call("POST", "/oauth/token", {"Content-Type": "application/json", "Accept": "application/json"},
                          json.dumps({"grant_type": "authorization_code", "code": code,
                                      "redirect_uri": "urn:ietf:wg:oauth:2.0:oob", "client_id": app["client_id"],
                                      "client_secret": app["client_secret"], "scope": "read write follow"}).encode())
        return json.loads(data)["access_token"]

    def api(self, method: str, path: str, token: str, body: str | None = None):
        headers = {"Host": self.host, "Accept": "application/json", "Authorization": f"Bearer {token}"}
        if body is not None:
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        status, _, data = http_json(method, self.base + path, headers, body.encode() if body else None)
        return status, (json.loads(data) if data.strip().startswith((b"{", b"[")) else data)


def s2s_step(xeno: Dasyure, stub: PeerStub, name: str, activity: dict, status: int = 202) -> dict:
    body = json.dumps(activity)
    headers = stub.signed_headers(name, "POST", "/inbox", xeno.host, body.encode())
    return {"path": "/inbox", "method": "POST", "status": status, "body": body,
            "accept": "application/activity+json", "headers": headers}


BEARER = {"Authorization": "Bearer ${__P(token)}"}


def home_contains(marker: str, status: int = 200, present: bool = True) -> dict:
    """The marker is (or is not) in Home.  A text check on the body, not
    jq: jq takes the response as one argument, and eighty entries of Home
    pass the 128 KB Linux allows one argument."""
    return {"path": "/api/v1/timelines/home?limit=80", "accept": "application/json", "status": status,
            "headers": BEARER, ("body_contains" if present else "body_excludes"): [marker]}


ACCOUNT = {"id": ""}  # the local user's account id, set once Dasyure is up


def home_entry(uri: str, check: str) -> dict:
    """A local status with its counters, read from the user's own (authored)
    timeline: Home fills up with everything the parallel sessions post and a
    40-item window soon loses the older targets."""
    return {"path": f"/api/v1/accounts/{ACCOUNT['id']}/statuses?limit=80", "accept": "application/json", "status": 200,
            "headers": BEARER, "json_args": {"uri": uri},
            "json_check": f'[$response[] | select(.uri == $uri)] | length == 1 and ({check})'}


def no_notification_from(handle_fragment: str, already: int = 0) -> dict:
    """No new notification from that actor: `already` were there before the
    block (e.g. the follow that made eve a follower) and may remain."""
    return {"path": "/api/v1/notifications?limit=80", "accept": "application/json", "status": 200,
            "headers": BEARER, "json_args": {"who": handle_fragment, "already": str(already)},
            "json_check": '[$response[] | select((.account.acct // "") | contains($who))] | length == ($already | tonumber)'}


def notification_count(check: str, count: int, **args: str) -> dict:
    """How many notifications match `check` (a jq filter over one
    notification, with `args` bound as $-variables)."""
    return {"path": "/api/v1/notifications?limit=80", "accept": "application/json", "status": 200,
            "headers": BEARER, "json_args": args,
            "json_check": f'[$response[] | select({check})] | length == {count}'}


def ui_notification_types() -> list[str]:
    """The types the web UI asks /api/v1/notifications for: a type left
    out of that list is filtered away by the server and never shown."""
    source = (ROOT / "static" / "dasyure" / "ui.js").read_text()
    listing = re.search(r"const notificationTypes = \[(.*?)\];", source, re.S)
    return re.findall(r'\["([a-z_]+)",', listing.group(1)) if listing else []


def ui_notification_count(check: str, count: int, **args: str) -> dict:
    """notification_count, through the query the web UI sends."""
    query = urllib.parse.urlencode([("limit", "80")] + [("types[]", t) for t in ui_notification_types()])
    return notification_count(check, count, **args) | {"path": f"/api/v1/notifications?{query}"}


# The smallest PNG there is: one grey pixel.
PNG_1X1 = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVQI12No"
    "AAAAggCB3UNq9AAAAABJRU5ErkJggg==")


def profile_images(xeno: Dasyure) -> None:
    """The profile settings page sends a chosen avatar and header as
    files; the actor must then show those pictures, and they must be
    there to fetch.  Its two file fields were sent and never read."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    boundary = f"smoke{time.time_ns()}"
    parts = [("display_name", None, b"Smoke Profile"),
             ("bio", None, b"Line one<br>line two <script>alert(1)</script>")]
    parts += [("avatar_file", "avatar.png", PNG_1X1), ("header_file", "header.png", PNG_1X1)]
    body = b""
    for name, filename, value in parts:
        disposition = f'form-data; name="{name}"' + (f'; filename="{filename}"' if filename else "")
        body += f"--{boundary}\r\nContent-Disposition: {disposition}\r\n".encode()
        if filename:
            body += b"Content-Type: image/png\r\n"
        body += b"\r\n" + value + b"\r\n"
    body += f"--{boundary}--\r\n".encode()
    status, _, answer = http_json(
        "POST", f"{xeno.base}/{UID}/admin/settings/profile",
        {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
         "x-instance-ui": "1", "Content-Type": f"multipart/form-data; boundary={boundary}"}, body)
    if status not in (200, 303):
        raise AssertionError(f"profile save: {status} {answer[:200]!r}")

    status, _, data = http_json("GET", xeno.actor, {"Host": xeno.host, "Accept": "application/activity+json"})
    if status != 200:
        raise AssertionError(f"actor after profile save: {status}")
    actor = json.loads(data)
    for field in ("icon", "image"):
        url = (actor.get(field) or {}).get("url", "")
        if f"{xeno.base}/{UID}/s/" not in url:
            raise AssertionError(f"the actor's {field} is not the uploaded picture: {url!r}")
        status, _, picture = http_json("GET", url, {"Host": xeno.host, "Accept": "image/*"})
        if status != 200 or picture != PNG_1X1:
            raise AssertionError(f"the uploaded {field} does not serve: {status} {len(picture)} bytes")
    # A client's broken srcset asked for the picture with ", url" glued
    # on: the '/' in that name raised Name_Error, a 500 and an ERR line.
    status, _, _ = http_json("GET", f"{url}%20undefinedw,%20https:/{xeno.host}/{UID}/s/x.png",
                             {"Host": xeno.host, "Accept": "image/*"})
    if status != 404:
        raise AssertionError(f"a media name holding a '/' answers {status}, not 404")

    # The bio is the owner's HTML: the public profile shows it as HTML,
    # through the sanitizer -- a <br> breaks the line, a script is gone.
    status, _, page = http_json("GET", xeno.actor, {"Host": xeno.host, "Accept": "text/html"})
    text = page.decode("utf-8", "replace")
    if status != 200 or "Line one<br" not in text:
        raise AssertionError(f"the public profile does not render the bio as HTML: {status}")
    if "&lt;br&gt;" in text or "<script>alert" in text:
        raise AssertionError("the public profile shows the bio's markup as text, or keeps its script")


def markdown_mention(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A post written in Markdown that mentions someone: cmark-gfm's
    autolink took "@alice@host" for an @ before an e-mail address and
    showed the local reader a broken mailto link, the first @ left out."""
    body = urllib.parse.urlencode({
        "status": f"hello @alice@{stub.authority} from markdown",
        "content_type": "text/markdown", "visibility": "public"})
    status, posted = xeno.api("POST", "/api/v1/statuses", token, body)
    if status != 200 or not isinstance(posted, dict):
        raise AssertionError(f"markdown post: {status} {posted!r}")
    status, shown = xeno.api("GET", f"/api/v1/statuses/{posted['id']}", token)
    content = shown.get("content", "") if isinstance(shown, dict) else ""
    if status != 200 or "mailto:" in content or f"@alice@{stub.authority}" not in content:
        raise AssertionError(f"the mention was split into a mailto link: {content!r}")

    # A Markdown post from elsewhere that carries its Mention tag: the
    # local reader's copy is rendered from its Markdown source, and the
    # mention must come out linked to the actor the tag names.
    marker = f"md-mention-{time.time_ns()}"
    name = f"@{UID}@xeno.example"
    note = stub.note("alice", f"hi {name} {marker}", ident=marker)
    note["source"] = {"content": f"hi {name} {marker}", "mediaType": "text/markdown"}
    note["sourceContent"] = f"hi {name} {marker}"
    note["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
    note["to"] = [PUBLIC, xeno.actor]
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", note, ident=f"{marker}-create",
                                         to=[PUBLIC, xeno.actor]))
    if code not in (200, 202):
        raise AssertionError(f"markdown note delivery: {code}")
    deadline = time.monotonic() + 30
    content = ""
    while time.monotonic() < deadline and marker not in content:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        content = next((item.get("content", "") for item in (home if status == 200 else [])
                        if marker in item.get("content", "")), "")
        if marker not in content:
            time.sleep(0.5)
    if marker not in content:
        raise AssertionError("the Markdown note never reached Home")
    # The sanitizer keeps the link and drops the class attributes, as it
    # does for every other piece of content.
    if "mailto:" in content or f'<a href="{xeno.actor}">{name}</a>' not in content:
        raise AssertionError(f"the Markdown mention is not linked to its actor: {content!r}")

def status_search(xeno: Dasyure, token: str) -> None:
    """Search reads post names newest first and matches words, not a
    regex: words in any order, "c++" as written, a missing word finds
    nothing, and offset pages on through the matches."""
    marker = f"srch{time.time_ns()}"
    for text in (f"alpha {marker} c++ first", f"{marker} beta second"):
        body = urllib.parse.urlencode({"status": text, "visibility": "public"})
        status, posted = xeno.api("POST", "/api/v1/statuses", token, body)
        if status != 200 or not isinstance(posted, dict):
            raise AssertionError(f"search post: {status} {posted!r}")

    def found(query: str, **args: str) -> list[str]:
        params = urllib.parse.urlencode({"q": query, "type": "statuses", **args})
        status, answer = xeno.api("GET", f"/api/v2/search?{params}", token)
        if status != 200 or not isinstance(answer, dict):
            raise AssertionError(f"search {query!r}: {status} {answer!r}")
        return [item.get("content", "") for item in answer.get("statuses", [])]

    deadline = time.monotonic() + 30
    while len(found(marker)) < 2:
        if time.monotonic() > deadline:
            raise AssertionError(f"search never found both posts: {found(marker)!r}")
        time.sleep(0.5)
    checks = [
        (found(f"FIRST {marker}"), ["first"]),
        (found(f"c++ {marker}"), ["first"]),
        (found(f"{marker} nowhere"), []),
        (found(marker, limit="1"), ["second"]),
        (found(marker, limit="1", offset="1"), ["first"]),
    ]
    for got, want in checks:
        if len(got) != len(want) or any(w not in g for g, w in zip(got, want)):
            raise AssertionError(f"search answered {got!r}, expected posts with {want!r}")

    # Search is for signed-in people only: no token, or one that is not
    # ours, gets no answer at all.
    for path in (f"/api/v2/search?q={marker}&type=statuses", f"/api/v1/accounts/search?q={UID}"):
        for bad in ("", "not-a-token"):
            status, answer = xeno.api("GET", path, bad)
            if status == 200 or marker in str(answer):
                raise AssertionError(f"{path} answered {status} without a login: {answer!r}")

def share_intent(xeno: Dasyure) -> None:
    """FEP-3b86 Create: the WebFinger names /share, and /share answers.
    It asks who the visitor is, then opens their Home with the text in
    the compose box; it never posts."""
    status, _, data = http_json("GET", f"{xeno.base}/.well-known/webfinger?resource=acct:{UID}@{xeno.host}",
                                {"Host": xeno.host})
    links = {link.get("rel"): link.get("template", "") for link in json.loads(data).get("links", [])}
    template = links.get("https://w3id.org/fep/3b86/Create", "")
    if status != 200 or "/share?" not in template:
        raise AssertionError(f"the WebFinger has no Create intent: {status} {links!r}")
    text = f"shared <b>{time.time_ns()}</b>"
    path = "/share?" + urllib.parse.urlencode({"text": text})
    status, _, page = http_json("GET", xeno.base + path, {"Host": xeno.host})
    if status != 200 or b"&lt;b&gt;" not in page or b"<b>" in page:
        raise AssertionError(f"/share did not ask who is sharing: {status} {page[:300]!r}")
    status, headers, _ = http_json("GET", f"{xeno.base}{path}&login={UID}", {"Host": xeno.host})
    location = dict((k.lower(), v) for k, v in headers.items()).get("location", "")
    if status != 303 or f"/{UID}/admin?share=" not in location \
            or urllib.parse.parse_qs(urllib.parse.urlsplit(location).query).get("share") != [text]:
        raise AssertionError(f"/share did not open Home with the text: {status} {location!r}")
    status, _, _ = http_json("GET", f"{xeno.base}{path}&login=nobody-here", {"Host": xeno.host})
    if status != 400:
        raise AssertionError(f"/share for an unknown login answered {status}")

def activity_intents(xeno: Dasyure, token: str) -> None:
    """FEP-3b86: every intent is named for the account and for the
    instance itself; each page only asks, carries the way back, and the
    way back is shown, never redirected to."""
    def get(path: str):
        return http_json("GET", xeno.base + path, {"Host": xeno.host})

    wanted = {f"https://w3id.org/fep/3b86/{kind}"
              for kind in ("Create", "Follow", "Like", "Announce", "Dislike", "Object")}
    for resource in (f"acct:{UID}@{xeno.host}", f"acct:{xeno.host}@{xeno.host}", f"https://{xeno.host}/"):
        status, _, data = get("/.well-known/webfinger?" + urllib.parse.urlencode({"resource": resource}))
        links = {link.get("rel"): link.get("template", "") for link in json.loads(data).get("links", [])}
        if status != 200 or not wanted <= set(links) \
                or any(not links[rel].startswith(f"https://{xeno.host}/") for rel in wanted):
            raise AssertionError(f"WebFinger {resource}: {status} {links!r}")

    remote = "https://example.org/notes/1"
    back = "https://example.org/thanks"
    status, _, page = get("/authorize_interaction?" + urllib.parse.urlencode(
        {"action": "Dislike", "uri": remote, "on-success": back}))
    if status != 200 or b'value="Dislike" selected' not in page or back.encode() not in page:
        raise AssertionError(f"the Dislike intent did not come chosen: {status} {page[:400]!r}")
    status, headers, _ = get("/auth-int-bridge?" + urllib.parse.urlencode(
        {"login": UID, "id": remote, "action": "Dislike", "on-success": back, "on-cancel": ""}))
    location = dict((k.lower(), v) for k, v in headers.items()).get("location", "")
    query = urllib.parse.parse_qs(urllib.parse.urlsplit(location).query)
    if status != 303 or f"/{UID}/authorize_interaction" not in location \
            or query.get("action") != ["Dislike"] or query.get("on-success") != [back]:
        raise AssertionError(f"the bridge lost the action or the way back: {status} {location!r}")
    status, headers, _ = get("/auth-int-bridge?" + urllib.parse.urlencode(
        {"login": UID, "id": remote, "action": "View"}))
    location = dict((k.lower(), v) for k, v in headers.items()).get("location", "")
    if status != 303 or f"/{UID}/admin/search?q=" not in location:
        raise AssertionError(f"the Object intent did not open the search: {status} {location!r}")

    status, headers, page = get("/leave?" + urllib.parse.urlencode({"to": back}))
    if status != 200 or "location" in {k.lower() for k in headers} or f'href="{back}"'.encode() not in page:
        raise AssertionError(f"/leave did not show the way back: {status} {page[:300]!r}")
    status, _, page = get("/leave?to=(close)")
    if status != 200 or b"window.close()" not in page:
        raise AssertionError(f"/leave did not close: {status} {page[:300]!r}")
    status, _, page = get("/leave?" + urllib.parse.urlencode({"to": "javascript:alert(1)"}))
    if status != 200 or b"javascript:" in page:
        raise AssertionError(f"/leave linked a script: {status} {page[:300]!r}")

    # A pasted address finds the post itself, here or not yet in a timeline.
    body = urllib.parse.urlencode({"status": f"addressed {time.time_ns()}", "visibility": "public"})
    status, posted = xeno.api("POST", "/api/v1/statuses", token, body)
    if status != 200 or not isinstance(posted, dict):
        raise AssertionError(f"addressed post: {status} {posted!r}")
    params = urllib.parse.urlencode({"q": posted["uri"], "resolve": "true"})
    status, found = xeno.api("GET", f"/api/v2/search?{params}", token)
    if status != 200 or [item.get("id") for item in found.get("statuses", [])] != [posted["id"]]:
        raise AssertionError(f"search by address: {status} {found!r}")

def web_client_sign_in(xeno: Dasyure) -> None:
    """What Elk, Phanpy and Pinafore ask before the login page: the app
    registered from a form or from JSON, redirect_uris also as a list,
    scopes kept; /api/v2/instance answers as Mastodon 4 does."""
    headers = {"Host": xeno.host, "Accept": "application/json", "Origin": "https://phanpy.social"}
    status, answer_headers, data = http_json("GET", f"{xeno.base}/api/v2/instance", headers)
    instance = json.loads(data) if status == 200 else {}
    if instance.get("domain") != xeno.host or "vapid" not in instance.get("configuration", {}) \
            or "registrations" not in instance or "contact" not in instance:
        raise AssertionError(f"/api/v2/instance: {status} {instance!r}")
    if {k.lower(): v for k, v in answer_headers.items()}.get("access-control-allow-origin") != "*":
        raise AssertionError("/api/v2/instance is not readable from another site")
    form = urllib.parse.urlencode({"client_name": "Phanpy", "redirect_uris": "https://phanpy.social/",
                                   "scopes": "read write follow push", "website": "https://phanpy.social"})
    listed = json.dumps({"client_name": "Listed", "redirect_uris": ["https://elk.zone/callback"],
                         "scopes": "read write follow push"})
    for content_type, body in (("application/x-www-form-urlencoded", form), ("application/json", listed)):
        status, _, data = http_json("POST", f"{xeno.base}/api/v1/apps",
                                    {**headers, "Content-Type": content_type}, body.encode())
        app = json.loads(data) if status == 200 else {}
        if not app.get("client_id") or not app.get("client_secret"):
            raise AssertionError(f"apps from {content_type}: {status} {data[:200]!r}")
        stored = list((xeno.data / "app").glob(f"{app['client_id']}*.json"))
        if not stored or '"scope":"read write follow push"' not in stored[0].read_text():
            raise AssertionError(f"apps from {content_type}: scopes not kept {stored!r}")
        if content_type == "application/x-www-form-urlencoded":
            # The browser checks form-action on the 303 that follows OK too.
            query = urllib.parse.urlencode({"client_id": app["client_id"], "redirect_uri": "https://phanpy.social/",
                                            "response_type": "code", "state": "smoke"})
            status, page_headers, _ = http_json("GET", f"{xeno.base}/oauth/authorize?{query}",
                                                {"Host": xeno.host, "Accept": "text/html"})
            policy = {k.lower(): v for k, v in page_headers.items()}.get("content-security-policy", "")
            if status != 200 or "form-action 'self' https://phanpy.social;" not in policy:
                raise AssertionError(f"the login page cannot send the browser back: {status} {policy!r}")

def declared_capabilities(xeno: Dasyure) -> None:
    """FEP-844e: the actor's generator lists what cannot be told from the
    objects, RFC 9421 signatures, and the context defines the term."""
    status, _, data = http_json("GET", xeno.actor, {"Host": xeno.host, "Accept": "application/activity+json"})
    actor = json.loads(data) if status == 200 else {}
    hrefs = [item.get("href") for item in actor.get("generator", {}).get("implements", [])]
    terms = [item for item in actor.get("@context", []) if isinstance(item, dict)]
    if "https://datatracker.ietf.org/doc/html/rfc9421" not in hrefs \
            or not any(term.get("implements") == "https://w3id.org/fep/844e#implements" for term in terms):
        raise AssertionError(f"the actor declares no capabilities: {status} {actor.get('generator')!r} {terms!r}")

    # The instance's own Application says the same, and is where FEP-2677
    # (NodeInfo) and FEP-d556 (WebFinger) say it is.
    application = f"{xeno.base}/actor"
    status, _, data = http_json("GET", f"{xeno.base}/.well-known/nodeinfo", {"Host": xeno.host})
    links = json.loads(data).get("links", []) if status == 200 else []
    if {"rel": "https://www.w3.org/ns/activitystreams#Application", "href": application} not in links:
        raise AssertionError(f"NodeInfo does not name the Application: {status} {links!r}")
    status, _, data = http_json("GET", f"{xeno.base}/.well-known/webfinger?"
                                + urllib.parse.urlencode({"resource": f"acct:{xeno.host}@{xeno.host}"}),
                                {"Host": xeno.host})
    selfs = [link.get("href") for link in json.loads(data).get("links", []) if link.get("rel") == "self"]
    if status != 200 or selfs != [application]:
        raise AssertionError(f"the instance WebFinger does not name the Application: {status} {selfs!r}")
    status, _, data = http_json("GET", application, {"Host": xeno.host, "Accept": "application/activity+json"})
    app = json.loads(data) if status == 200 else {}
    if app.get("type") != "Application" or app.get("id") != application \
            or "https://datatracker.ietf.org/doc/html/rfc9421" not in [i.get("href") for i in app.get("implements", [])] \
            or app.get("inbox") != f"{xeno.base}/inbox":
        raise AssertionError(f"the Application is not as declared: {status} {app!r}")
    status, _, data = http_json("GET", app["outbox"], {"Host": xeno.host, "Accept": "application/activity+json"})
    if status != 200 or json.loads(data).get("totalItems") != 0:
        raise AssertionError(f"the Application outbox: {status} {data[:200]!r}")

def rfc9421_deliveries(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """FEP-844e, read: the stub's Application declares RFC 9421, so what
    goes there is signed that way and verifies.  When the stub refuses
    one, the same delivery is sent again with the older signature, and
    so is all that follows."""
    def deliveries(marker: str) -> list[dict]:
        with stub.lock:
            return [item for item in stub.inbox if marker in json.dumps(item.get("activity", {}))]

    def mention(marker: str) -> None:
        body = urllib.parse.urlencode({"status": f"@alice@{stub.authority} {marker}", "visibility": "public"})
        status, posted = xeno.api("POST", "/api/v1/statuses", token, body)
        if status != 200:
            raise AssertionError(f"rfc9421 post: {status} {posted!r}")

    first = f"sig-modern-{time.time_ns()}"
    mention(first)
    deadline = time.monotonic() + 30
    while not any(item["signature"] == "ok" for item in deliveries(first)):
        if time.monotonic() > deadline:
            raise AssertionError(f"no delivery verified: {[(i['profile'], i['signature']) for i in deliveries(first)]!r}")
        time.sleep(0.5)
    if [(i["profile"], i["signature"]) for i in deliveries(first)] != [("rfc9421", "ok")]:
        raise AssertionError(f"not signed RFC 9421: {[(i['profile'], i['signature']) for i in deliveries(first)]!r}")

    stub.rfc9421 = "refuse"
    second = f"sig-refused-{time.time_ns()}"
    mention(second)
    deadline = time.monotonic() + 30
    while not any(item["signature"] == "ok" for item in deliveries(second)):
        if time.monotonic() > deadline:
            raise AssertionError(f"the refusal was not answered: {[(i['profile'], i['signature']) for i in deliveries(second)]!r}")
        time.sleep(0.5)
    if [(i["profile"], i["signature"]) for i in deliveries(second)] \
            != [("rfc9421", "refused-rfc9421"), ("cavage", "ok")]:
        raise AssertionError(f"the refusal was not retried the older way: "
                             f"{[(i['profile'], i['signature']) for i in deliveries(second)]!r}")

def followers_sync_sent(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """FEP-8fcf, sent: a post to followers carries, inside the signature,
    the digest of the followers on the stub's server; the list behind it
    answers a signed request from that server with them, and nobody
    unsigned."""
    ids = []
    for f in (xeno.data / "user" / UID / "followers").glob("*.json"):
        try:
            ident = json.loads(f.read_text()).get("id", "")
        except (OSError, ValueError):
            continue
        if ident.startswith(stub.base + "/"):
            ids.append(ident)
    if not ids:
        raise AssertionError("no follower on the stub to synchronize")
    total = bytes(32)
    for one in ids:
        total = bytes(a ^ b for a, b in zip(total, hashlib.sha256(one.encode()).digest()))
    url = f"{xeno.actor}/followers_synchronization"
    expected = (f'collectionId="{xeno.actor}/followers", url="{url}", digest="{total.hex()}"')

    marker = f"syncsent{time.time_ns()}"
    body = urllib.parse.urlencode({"status": marker, "visibility": "public"})
    status, posted = xeno.api("POST", "/api/v1/statuses", token, body)
    if status != 200:
        raise AssertionError(f"sync post: {status} {posted!r}")

    def deliveries() -> list[dict]:
        with stub.lock:
            return [item for item in stub.inbox if marker in json.dumps(item.get("activity", {}))]
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not deliveries():
        time.sleep(0.5)
    if not deliveries():
        raise AssertionError("the post to followers never reached the stub")
    for item in deliveries():
        headers = item["headers"]
        if item["signature"] != "ok" or headers.get("collection-synchronization") != expected:
            raise AssertionError(f"sync header: {item['signature']} {headers.get('collection-synchronization')!r}"
                                 f" expected {expected!r}")
        names = headers.get("signature-input", "") + headers.get("signature", "").split("signature=")[0]
        if "collection-synchronization" not in names:
            raise AssertionError(f"the sync header is not signed: {names!r}")

    path = urllib.parse.urlsplit(url).path
    status, _, _ = http_json("GET", url, {"Host": xeno.host, "Accept": "application/activity+json"})
    if status != 401:
        raise AssertionError(f"unsigned list: {status}")
    signed = stub.signed_headers("alice", "GET", path, xeno.host, b"")
    signed["Accept"] = "application/activity+json"
    status, _, data = http_json("GET", url, signed)
    if status != 200 or sorted(json.loads(data).get("orderedItems", [])) != sorted(ids):
        raise AssertionError(f"signed list: {status} {data[:300]!r} expected {sorted(ids)!r}")

def followers_sync(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """FEP-8fcf, received: a Create carries the digest of the sender's
    followers here, inside the signature.  Where it differs the list is
    read, signed, and the follows mended: one the sender does not count is
    asked again (the graph repair is on), one it counts is written back, a
    Follow still waiting is accepted.  Where it matches nothing is read."""
    following = xeno.data / "user" / UID / "following"

    def state(actor: str) -> str:
        for f in following.glob("*.json"):
            if f.name.endswith("_a.json"):
                continue
            try:
                item = json.loads(f.read_text())
            except (OSError, ValueError):
                continue
            target = item.get("object")
            if isinstance(target, dict):
                target = target.get("object") if item.get("type") == "Accept" else target.get("id")
            if target == actor:
                return item.get("type", "")
        return ""

    def wait(label: str, condition, timeout: float = 30) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline and not condition():
            time.sleep(0.5)
        if not condition():
            raise AssertionError(f"followers sync: {label}")

    def follow(name: str) -> None:
        status, found = xeno.api("GET", f"/api/v2/search?q={name}@{stub.authority}&type=accounts&resolve=true", token)
        if status != 200 or not found.get("accounts"):
            raise AssertionError(f"cannot resolve {name}: {status} {found!r}")
        status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token)
        if status != 200:
            raise AssertionError(f"follow {name}: {status}")

    def digest(ids: list[str]) -> str:
        total = bytes(32)
        for one in ids:
            total = bytes(a ^ b for a, b in zip(total, hashlib.sha256(one.encode()).digest()))
        return total.hex()

    marker = time.time_ns()
    forgotten, restored, waiting, matching = (f"sync{kind}{marker}" for kind in ("lost", "back", "wait", "same"))
    for name in (forgotten, restored, waiting, matching):
        stub.add_actor(name)
    stub.silent_follow.add(waiting)
    for name in (forgotten, matching, waiting):
        follow(name)
    wait("follows answered", lambda: state(stub.actor_id(forgotten)) == "Accept"
         and state(stub.actor_id(matching)) == "Accept" and state(stub.actor_id(waiting)) == "Follow")
    # The header has to be later than the Accept it is compared with.
    time.sleep(1.5)

    stub.sync_lists = {forgotten: [], restored: [xeno.actor], waiting: [xeno.actor], matching: [xeno.actor]}
    for name, counted in ((forgotten, []), (restored, [xeno.actor]), (waiting, [xeno.actor]), (matching, [xeno.actor])):
        header = (f'collectionId="{stub.base}/followers/{name}", '
                  f'url="{stub.base}/followers_synchronization/{name}", digest="{digest(counted)}"')
        note = stub.note(name, f"sync {name}", ident=f"{name}-note")
        code, _ = stub.deliver(name, xeno.inbox, stub.activity(name, "Create", note, ident=f"{name}-create"),
                               extra={"Collection-Synchronization": header})
        if code not in (200, 202):
            raise AssertionError(f"sync delivery {name}: {code}")

    lost = stub.actor_id(forgotten)
    wait("the follow the sender does not count was not asked again",
         lambda: len([r for r in stub.received("Follow", actor=xeno.actor)
                      if r["activity"].get("object") == lost]) >= 2, timeout=100)
    wait("the follow the sender counts was not written back",
         lambda: state(stub.actor_id(restored)) == "Accept")
    wait("the waiting Follow was not accepted", lambda: state(stub.actor_id(waiting)) == "Accept")
    time.sleep(3)
    with stub.lock:
        reads = [s for s in stub.served if s["path"].startswith("/followers_synchronization/")]
    if any(s["path"].endswith(matching) for s in reads):
        raise AssertionError("a matching digest made the list be read")
    # Signed by somebody here: the user who follows them, or any user.
    if not reads or not all(f'keyId="{xeno.base}/' in s["headers"].get("signature", "")
                            or "signature-input" in s["headers"] for s in reads):
        raise AssertionError(f"the list was not read signed: {reads!r}")
    if '"mended"' not in xeno.log():
        raise AssertionError("the sync left no line in the log")

def thread_backfill(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """FEP-f228: a thread opened here is read again from its servers.  A
    post arrives alone; its context lists the replies, which arrive when
    the thread is opened, and opening it again within six hours reads
    nothing.  A thread begun here has <actor>/c/<id> as its context, the
    post and its replies in order."""
    marker = f"thread{time.time_ns()}"
    stub.add_actor(marker)
    context = f"{stub.base}/contexts/{marker}"
    root = stub.note(marker, f"{marker} root", ident=f"{marker}-root")
    first = stub.note(marker, f"{marker} first", ident=f"{marker}-first", in_reply_to=root["id"])
    second = stub.note(marker, f"{marker} second", ident=f"{marker}-second", in_reply_to=first["id"])
    for one in (root, first, second):
        one["context"] = context
        stub.add_object(one)
    stub.add_object({"id": context, "type": "OrderedCollection", "totalItems": 3,
                     "orderedItems": [root["id"], first["id"], second["id"]]})
    code, _ = stub.deliver(marker, xeno.inbox, stub.activity(marker, "Create", root, ident=f"{marker}-create"))
    if code not in (200, 202):
        raise AssertionError(f"thread root delivery: {code}")

    def find() -> str:
        _, federated = xeno.api("GET", "/api/v1/timelines/public?limit=80", token)
        for item in federated if isinstance(federated, list) else []:
            if item.get("uri") == root["id"]:
                return item["id"]
        return ""
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not find():
        time.sleep(0.5)
    status_id = find()
    if not status_id:
        raise AssertionError("the thread root never reached the Federated timeline")

    def thread() -> str:
        _, answer = xeno.api("GET", f"/api/v1/statuses/{status_id}/context", token)
        return json.dumps(answer)
    def reads() -> int:
        with stub.lock:
            return len([s for s in stub.served if s["path"] == f"/contexts/{marker}"])
    thread()
    deadline = time.monotonic() + 40
    while time.monotonic() < deadline and not (f"{marker} first" in thread() and f"{marker} second" in thread()):
        time.sleep(0.5)
    if not (f"{marker} first" in thread() and f"{marker} second" in thread()):
        raise AssertionError(f"the replies were not read: {thread()}")
    seen = reads()
    if seen != 1:
        raise AssertionError(f"the context was read {seen} times, expected once")
    time.sleep(3)
    if reads() != seen:
        raise AssertionError("opening the thread again read it again")

    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"{marker} here", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"post a thread here: {status}")
    status, answer = xeno.api("POST", "/api/v1/statuses", token,
                              urllib.parse.urlencode({"status": f"{marker} answer", "visibility": "unlisted",
                                                      "in_reply_to_id": mine["id"]}))
    if status != 200:
        raise AssertionError(f"answer the thread here: {status}")
    def stored(uri: str) -> dict:
        return json.loads((xeno.data / "object" / (hashlib.md5(uri.encode()).hexdigest() + ".json")).read_text())
    ours = stored(mine["uri"]).get("context", "")
    if ours != mine["uri"].replace("/p/", "/c/", 1) or stored(answer["uri"]).get("context") != ours:
        raise AssertionError(f"the contexts here: {ours!r} {stored(answer['uri']).get('context')!r}")
    headers = {"Host": xeno.host, "Accept": "application/activity+json"}
    status, _, data = http_json("GET", ours, headers)
    collection = json.loads(data) if status == 200 else {}
    if collection.get("type") != "OrderedCollection" or collection.get("totalItems") != 2:
        raise AssertionError(f"the collection here: {status} {collection!r}")
    status, _, data = http_json("GET", collection["first"], headers)
    page = json.loads(data) if status == 200 else {}
    if page.get("orderedItems") != [mine["uri"], answer["uri"]]:
        raise AssertionError(f"the collection page here: {status} {page!r}")

def forwarded_reply(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A reply that the server of the first post forwards, signed by that
    post's author and not by whoever wrote the reply: what it says is not
    taken, the reply is read from its author's server and is in the
    thread.  One that server does not have, one to a post that is not
    here and one that is not public leave nothing."""
    marker = f"fwd{time.time_ns()}"
    host, writer = f"{marker}host", f"{marker}writer"
    for who in (host, writer):
        stub.add_actor(who)
    root = stub.note(host, f"{marker} root", ident=f"{marker}-root")
    code, _ = stub.deliver(host, xeno.inbox, stub.activity(host, "Create", root, ident=f"{marker}-create"))
    if code not in (200, 202):
        raise AssertionError(f"root delivery: {code}")

    def find() -> str:
        _, federated = xeno.api("GET", "/api/v1/timelines/public?limit=80", token)
        return next((item["id"] for item in federated or [] if item.get("uri") == root["id"]), "")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not find():
        time.sleep(0.5)
    status_id = find()
    if not status_id:
        raise AssertionError("the root never reached the Federated timeline")

    def forward(ident: str, inbox: str, parent: str, **shape) -> dict:
        real = stub.note(writer, f"{marker} {ident} real", ident=f"{marker}-{ident}", in_reply_to=parent)
        real.update(shape)
        told = dict(real, content=f"<p>{marker} {ident} forged</p>")
        code, answer = stub.deliver(host, inbox, stub.activity(
            writer, "Create", told, ident=f"{marker}-{ident}-create", to=told["to"], cc=told["cc"]))
        if code not in (200, 202):
            raise AssertionError(f"forward {ident}: {code} {answer!r}")
        return real

    def asked(ident: str) -> bool:
        with stub.lock:
            return any(one["path"] == f"/objects/{marker}-{ident}" for one in stub.served)

    def thread() -> str:
        _, answer = xeno.api("GET", f"/api/v1/statuses/{status_id}/context", token)
        return json.dumps(answer)

    # Refused ones first: once the others are there, these had their time.
    missing = f"{stub.base}/objects/{marker}-invented"
    invented = stub.activity(writer, "Create", {
        "id": missing, "type": "Note", "attributedTo": stub.actor_id(writer), "inReplyTo": root["id"],
        "content": f"<p>{marker} invented</p>", "to": [PUBLIC], "cc": []}, ident=f"{marker}-invented-create")
    code, _ = stub.deliver(host, xeno.inbox, invented)
    if code not in (200, 202):
        raise AssertionError(f"forward of an invented reply: {code}")
    forward("stray", xeno.inbox, f"{stub.base}/objects/{marker}-nowhere")
    forward("private", f"{xeno.actor}/inbox", root["id"], to=[xeno.actor], cc=[])
    forward("shared", xeno.inbox, root["id"])
    forward("own", f"{xeno.actor}/inbox", root["id"])

    # The thread is not opened until the replies were read: opening it
    # would read them too.
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline and not all(asked(one) for one in ("shared", "own", "invented")):
        time.sleep(0.5)
    unread = [one for one in ("shared", "own", "invented") if not asked(one)]
    if unread:
        raise AssertionError(f"forwarded replies never read from their author's server: {unread}")
    time.sleep(3)
    extra = [one for one in ("stray", "private") if asked(one)]
    if extra:
        raise AssertionError(f"forwarded replies read without a reason: {extra}")
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline and not all(f"{marker} {one} real" in thread() for one in ("shared", "own")):
        time.sleep(0.5)
    text = thread()
    if not all(f"{marker} {one} real" in text for one in ("shared", "own")):
        raise AssertionError(f"the forwarded replies are not in the thread: {text}")
    if "forged" in text or f"{marker} invented" in text:
        raise AssertionError(f"the words of whoever forwarded were taken: {text}")


def account_move(xeno: Dasyure, stub: PeerStub) -> None:
    """FEP-7628 from the Resettling card: a second account moves to a
    stub account that names it as also known as.  The follower gets the
    Move, the actor gets movedTo and an Update, the API refuses writes.
    After its 45 days the account is deleted, and its address answers
    410 with a Tombstone that points to the new one."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    admin = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard, "Accept": "text/html"}
    mover = f"mover{time.time_ns() % 100000}"
    status, _, body = http_json("POST", f"{xeno.base}/{UID}/admin/settings/users",
                                {**admin, "Content-Type": "application/x-www-form-urlencoded"},
                                urllib.parse.urlencode({"action": "create", "uid": mover}).encode())
    found = re.search(r"The password is (\S+) --", body.decode("utf-8", "replace"))
    if status != 200 or not found:
        raise AssertionError(f"create the moving account: {status}")
    secret = base64.b64encode(f"{mover}:{html.unescape(found.group(1))}".encode()).decode()
    me = {"Host": xeno.host, "Authorization": f"Basic {secret}", "Cookie": xeno.guard, "Accept": "text/html"}
    home = xeno.data / "user" / mover
    user_json = home / "user.json"
    user_json.write_text(user_json.read_text().replace(
        '"disable_follow_maturity_gate":false', '"disable_follow_maturity_gate":true'))
    actor = f"{xeno.base}/{mover}"

    fan = f"fan{mover}"
    stub.add_actor(fan)
    code, _ = stub.deliver(fan, xeno.inbox, stub.activity(fan, "Follow", actor, ident=f"{fan}-follow",
                                                          to=[actor], cc=[]))
    if code not in (200, 202):
        raise AssertionError(f"follow the moving account: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not list((home / "followers").glob("*.json")):
        time.sleep(0.5)
    if not list((home / "followers").glob("*.json")):
        raise AssertionError("the moving account got no follower")

    target = f"home{mover}"
    stub.add_actor(target)
    stub.actors[target]["alsoKnownAs"] = [actor]

    status, _, page = http_json("GET", f"{xeno.base}/{mover}/admin/settings/identity", me)
    text = page.decode("utf-8", "replace")
    if status != 200 or f"/{mover}/admin/user-setup/advanced/resettle/move" not in text \
            or f"/{mover}/admin/user-setup/advanced/resettle/key" not in text:
        raise AssertionError(f"the Resettling card has no move: {status}")
    status, _, _ = http_json("GET", f"{xeno.base}/{mover}/admin/user-setup/advanced/resettle/key", me)
    if status != 200:
        raise AssertionError(f"the key download of the Resettling card: {status}")

    def move(fields: dict) -> int:
        status, _, _ = http_json("POST", f"{xeno.base}/{mover}/admin/user-setup/advanced/resettle/move",
                                 {**me, "Content-Type": "application/x-www-form-urlencoded"},
                                 urllib.parse.urlencode(fields).encode())
        return status
    if move({"account": f"{target}@{stub.authority}"}) != 400:
        raise AssertionError("a move without the confirmation was taken")
    if move({"account": f"{target}@{stub.authority}", "confirm": "yes"}) != 303:
        raise AssertionError("the move was refused")

    stub.wait_for("Move", actor=actor)
    moved = stub.received("Move", actor=actor)[0]["activity"]
    if moved.get("target") != stub.actor_id(target) or moved.get("object") != actor:
        raise AssertionError(f"the Move: {moved!r}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not any(
            isinstance(r["activity"].get("object"), dict)
            and r["activity"]["object"].get("movedTo") == stub.actor_id(target)
            for r in stub.received("Update", actor=actor)):
        time.sleep(0.5)
    status, _, data = http_json("GET", actor, {"Host": xeno.host, "Accept": "application/activity+json"})
    if status != 200 or json.loads(data).get("movedTo") != stub.actor_id(target):
        raise AssertionError(f"the actor has no movedTo: {status}")
    if not any(isinstance(r["activity"].get("object"), dict)
               and r["activity"]["object"].get("movedTo") == stub.actor_id(target)
               for r in stub.received("Update", actor=actor)):
        raise AssertionError("no Update with movedTo reached the follower")

    status, _, _ = http_json("POST", f"{xeno.base}/api/v1/statuses",
                             {**me, "X-Instance-UI": "1", "Accept": "application/json",
                              "Content-Type": "application/x-www-form-urlencoded"},
                             urllib.parse.urlencode({"status": "after the move"}).encode())
    if status != 403:
        raise AssertionError(f"a moved account could still post: {status}")

    # 46 days on, and the six-hourly sweep due.
    config = json.loads(user_json.read_text())
    config["moved_at"] = int(time.time()) - 46 * 86400
    user_json.write_text(json.dumps(config))
    (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
    (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and home.exists():
        time.sleep(1)
    if home.exists():
        raise AssertionError("the moved account was not deleted after its days")
    status, _, data = http_json("GET", actor, {"Host": xeno.host, "Accept": "application/activity+json"})
    tomb = json.loads(data) if data else {}
    if status != 410 or tomb.get("type") != "Tombstone" or tomb.get("movedTo") != stub.actor_id(target):
        raise AssertionError(f"the tombstone: {status} {tomb!r}")

def problem_details(xeno: Dasyure, stub: PeerStub) -> None:
    """FEP-c180: the inbox refuses in RFC 9457 Problem Details, with the
    status it always answered and a title, nothing that names anybody:
    an unsigned delivery, and one addressed to nobody here."""
    inbox = f"{xeno.actor}/inbox"
    path = urllib.parse.urlsplit(inbox).path

    def problem(status: int, headers: dict, data: bytes) -> dict:
        kind = next((v for k, v in headers.items() if k.lower() == "content-type"), "")
        if not kind.startswith("application/problem+json"):
            raise AssertionError(f"not problem+json: {status} {kind!r} {data[:200]!r}")
        answer = json.loads(data)
        if answer.get("status") != status or not answer.get("title"):
            raise AssertionError(f"problem without status or title: {answer!r}")
        if set(answer) - {"type", "title", "status"}:
            raise AssertionError(f"the problem says more than its kind: {answer!r}")
        return answer

    name = f"problem{time.time_ns() % 100000}"
    stub.add_actor(name)
    note = stub.note(name, "for my followers", ident=f"{name}-note")
    note["to"] = [f"{stub.base}/followers/{name}"]
    note["cc"] = []
    body = json.dumps(stub.activity(name, "Create", note, ident=f"{name}-create",
                                    to=note["to"], cc=[])).encode()

    status, headers, data = http_json("POST", inbox, {
        "Host": xeno.host, "Content-Type": "application/activity+json",
        "Date": email.utils.formatdate(usegmt=True),
        "Digest": "SHA-256=" + base64.b64encode(hashlib.sha256(body).digest()).decode()}, body)
    answer = problem(status, headers, data)
    if status != 401 or answer.get("type") != "about:blank" or "bad signature" not in answer["title"]:
        raise AssertionError(f"unsigned delivery: {status} {answer!r}")

    signed = stub.signed_headers(name, "POST", path, xeno.host, body)
    status, headers, data = http_json("POST", inbox, signed, body)
    answer = problem(status, headers, data)
    if status != 422 or answer.get("type") != "https://w3id.org/fep/c180#no-applicable-addressees":
        raise AssertionError(f"delivery to nobody here: {status} {answer!r}")

def search_consent(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """FEP-5feb and FEP-268d: a post that reached only the Federated
    timeline is found when its author is indexable or it names who may
    search it, and not otherwise; the copy's name says which, so a post
    that may not be found is passed over unread.  Our actor publishes
    indexable, off unless the user turns it on, and its pages then say
    noindex."""
    marker = f"consent{time.time_ns()}"
    names = {kind: f"{kind}{marker}" for kind in ("quiet", "open", "picky")}
    for kind, name in names.items():
        stub.add_actor(name)
        if kind == "open":
            stub.actors[name]["indexable"] = True
        note = stub.note(name, f"{marker} by {kind}", ident=f"{name}-note")
        if kind == "picky":
            note["searchableBy"] = [PUBLIC]
        code, _ = stub.deliver(name, xeno.inbox, stub.activity(name, "Create", note, ident=f"{name}-create"))
        if code not in (200, 202):
            raise AssertionError(f"consent delivery {kind}: {code}")

    def public() -> str:
        status, answer = xeno.api("GET", "/api/v1/timelines/public?limit=80", token)
        return json.dumps(answer) if status == 200 else ""
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not all(f"by {k}" in public() for k in names):
        time.sleep(0.5)
    if not all(f"by {k}" in public() for k in names):
        raise AssertionError("the consent posts never reached the Federated timeline")

    params = urllib.parse.urlencode({"q": marker, "type": "statuses"})
    status, answer = xeno.api("GET", f"/api/v2/search?{params}", token)
    found = sorted(k for k in names if f"by {k}" in json.dumps(answer))
    if status != 200 or found != ["open", "picky"]:
        raise AssertionError(f"search found {found!r}, expected the open and the picky post")

    letters = {}
    for path in (xeno.data / "user" / "federated" / "maildir-v1" / "home").rglob("*.json"):
        text = path.read_text(errors="replace")
        for kind in names:
            if f"{marker} by {kind}" in text:
                letters[kind] = path.name[-7:]
    if letters != {"quiet": "_n.json", "open": "_i.json", "picky": "_i.json"}:
        raise AssertionError(f"the copies' names: {letters!r}")

    def ours() -> tuple[bool, str]:
        _, _, data = http_json("GET", xeno.actor, {"Host": xeno.host, "Accept": "application/activity+json"})
        _, headers, _ = http_json("GET", xeno.actor, {"Host": xeno.host, "Accept": "text/html"})
        robots = next((v for k, v in headers.items() if k.lower() == "x-robots-tag"), "")
        return json.loads(data).get("indexable"), robots
    if ours() != (False, "noindex"):
        raise AssertionError(f"indexable off by default, pages noindex: {ours()!r}")
    user_json = xeno.data / "user" / UID / "user.json"
    config = json.loads(user_json.read_text())
    config["indexable"] = True
    user_json.write_text(json.dumps(config))
    try:
        if ours() != (True, ""):
            raise AssertionError(f"indexable on, pages indexable: {ours()!r}")
    finally:
        config["indexable"] = False
        user_json.write_text(json.dumps(config))

def remote_emoji(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A post from elsewhere with three custom emoji: the three are
    fetched together and each is cached here, in the registry and in the
    post the federated timeline shows, pointing at the local copy."""
    marker = f"emoji{time.time_ns()}"
    names = [f":{marker}{n}:" for n in "abc"]
    note = stub.note("alice", f"hi {' '.join(names)}", ident=marker)
    note["tag"] = [{"type": "Emoji", "name": name, "id": f"{stub.base}/emoji/{name[1:-1]}",
                    "icon": {"type": "Image", "mediaType": "image/png",
                             "url": f"{stub.base}/emoji/{name[1:-1]}.png"}} for name in names]
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", note, ident=f"{marker}-create"))
    if code not in (200, 202):
        raise AssertionError(f"emoji note delivery: {code}")
    deadline = time.monotonic() + 30
    entry = None
    while time.monotonic() < deadline and entry is None:
        # alice is followed: her note is in Home.
        status, public = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        entry = next((item for item in (public if status == 200 else [])
                      if marker in item.get("content", "")), None)
        if entry is None:
            time.sleep(0.5)
    if entry is None:
        raise AssertionError("the emoji note never reached Home")
    shown = {e.get("shortcode"): e.get("url", "") for e in entry.get("emojis") or []}
    registry = json.loads((xeno.data / "remote-emojis.json").read_text())
    for name in names:
        if "/emoji/remote-emoji-" not in shown.get(name[1:-1], ""):
            raise AssertionError(f"{name} is not shown from the local copy: {shown!r}")
        if name not in registry:
            raise AssertionError(f"{name} is not in the registry")


def refused_delivery(xeno: Dasyure, stub: PeerStub) -> None:
    """A peer that answers our delivery with 403 refuses us: one warning,
    "remote-refused", no error and no second try."""
    stub.add_actor("fern", shared_inbox=False)
    stub.inbox_status["fern"] = 403
    start = time.time()
    follow = stub.activity("fern", "Follow", xeno.actor, ident=f"fern-follow-{time.time_ns()}",
                           to=[xeno.actor], cc=[])
    stub.deliver("fern", xeno.inbox, follow)

    def failed() -> list[dict]:
        return [item for item in log_lines_since(start - 1)
                if item.get("context") == "queue.output" and item.get("info") == "delivery-failed"
                and str(item.get("inbox", "")).endswith("/inbox/fern")]

    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not failed():
        time.sleep(0.5)
    time.sleep(3)
    said = [(item.get("level"), item.get("reason"), str(item.get("status")), str(item.get("retry")).lower())
            for item in failed()]
    if said != [("warn", "remote-refused", "403", "false")]:
        raise AssertionError(f"a delivery refused with 403 is not one warning: {said!r}")
    stub.inbox_status.pop("fern")
    stub.deliver("fern", xeno.inbox,
                 stub.activity("fern", "Undo", follow, ident=f"fern-undo-{time.time_ns()}",
                               to=[xeno.actor], cc=[]))


def quotes(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A post that quotes one of the same author, which needs no permission.
    One from elsewhere names the quoted post under Mastodon's "quote": the
    reader's Home shows it with the quoted post inside.  One written here
    with quoted_status_id goes to the author's followers only, carries the
    three names of the quote, a Link tag and the "RE:" line, and shows the
    quoted post too.  A post that is not public cannot be quoted."""
    marker = f"quote-{time.time_ns()}"
    quoted = stub.note("alice", f"quoted {marker}", ident=f"{marker}-quoted")
    name = f"@{UID}@xeno.example"
    note = stub.note("alice", f"hi {name} quoting {marker}", ident=marker)
    note["quote"] = quoted["id"]
    note["content"] = (f'<p class="quote-inline">RE: <a href="{quoted["id"]}">{quoted["id"]}</a></p>'
                       + note["content"])
    note["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
    note["to"] = [PUBLIC, xeno.actor]
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", note, ident=f"{marker}-create",
                                         to=[PUBLIC, xeno.actor]))
    if code not in (200, 202):
        raise AssertionError(f"quoting note delivery: {code}")
    deadline = time.monotonic() + 30
    entry = None
    while time.monotonic() < deadline and entry is None:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        entry = next((item for item in (home if status == 200 else [])
                      if f"quoting {marker}" in item.get("content", "")), None)
        if entry is None:
            time.sleep(0.5)
    if entry is None:
        raise AssertionError("the quoting note never reached Home")
    quote = entry.get("quote") or {}
    shown = quote.get("quoted_status") or {}
    if quote.get("state") != "accepted" or f"quoted {marker}" not in shown.get("content", ""):
        raise AssertionError(f"Home does not show the quoted post: {quote!r}")
    # A second post quoting the same one finds it stored: it is taken at
    # once, not refused by the store and retried until given up.
    again = stub.note("alice", f"hi {name} quoting again {marker}", ident=f"{marker}-again")
    again["quote"] = quoted["id"]
    again["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
    again["to"] = [PUBLIC, xeno.actor]
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", again, ident=f"{marker}-again-create",
                                         to=[PUBLIC, xeno.actor]))
    if code not in (200, 202):
        raise AssertionError(f"second quoting note delivery: {code}")
    deadline = time.monotonic() + 30
    found = False
    while time.monotonic() < deadline and not found:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        found = any(f"quoting again {marker}" in item.get("content", "")
                    for item in (home if status == 200 else []))
        if not found:
            time.sleep(0.5)
    if not found:
        raise AssertionError("a second post quoting a stored post never reached Home")

    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"original {marker}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"post to be quoted: {status}")
    status, posted = xeno.api("POST", "/api/v1/statuses", token,
                              urllib.parse.urlencode({"status": f"my quote {marker}", "visibility": "public",
                                                      "quoted_status_id": mine["id"]}))
    if status != 200 or not isinstance(posted, dict):
        raise AssertionError(f"quote post: {status} {posted!r}")
    status, shown = xeno.api("GET", f"/api/v1/statuses/{posted['id']}", token)
    quote = shown.get("quote") or {} if isinstance(shown, dict) else {}
    if (status != 200 or shown.get("visibility") != "private" or quote.get("state") != "accepted"
            or (quote.get("quoted_status") or {}).get("uri") != mine["uri"]):
        raise AssertionError(f"the quote is not followers-only with the quoted post: {status} {shown!r}")
    stored = json.loads((xeno.data / "object" / (hashlib.md5(posted["uri"].encode()).hexdigest()
                                                  + ".json")).read_text())
    links = [t for t in stored.get("tag", []) if t.get("type") == "Link" and t.get("href") == mine["uri"]]
    if (any(stored.get(k) != mine["uri"] for k in ("quote", "quoteUri", "_misskey_quote")) or not links
            or PUBLIC in stored.get("to", []) + stored.get("cc", [])
            or f'RE: <a href="{mine["uri"]}">' not in stored.get("content", "")):
        raise AssertionError(f"the quote does not federate as one: {stored!r}")

    status, private = xeno.api("POST", "/api/v1/statuses", token,
                               urllib.parse.urlencode({"status": f"secret {marker}", "visibility": "private"}))
    if status != 200:
        raise AssertionError(f"followers-only post: {status}")
    status, _ = xeno.api("POST", "/api/v1/statuses", token,
                         urllib.parse.urlencode({"status": f"leak {marker}", "quoted_status_id": private["id"]}))
    if status != 422:
        raise AssertionError(f"quoting a followers-only post answers {status}, not 422")


def quote_consent(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """FEP-044f, both ways.  Somebody else's quote shows the quoted post
    only with its author's stamp, and no longer once that is deleted.  Ours
    asks the author, carries the stamp it is given, and hands the deletion
    of that stamp on to its own readers.  A quote of our post is answered
    as the account's setting says; the stamp is served until the post is
    withdrawn from the quote, and is not given again."""
    marker = f"consent-{time.time_ns()}"
    name = f"@{UID}@xeno.example"
    for who in ("quoted", "quoter", "quotefan"):
        stub.add_actor(who, shared_inbox=False)

    def deliver(who: str, kind: str, obj, ident: str, **extra) -> None:
        act = stub.activity(who, kind, obj, ident=f"{marker}-{ident}", to=[PUBLIC, xeno.actor])
        act.update(extra)
        code, answer = stub.deliver(who, xeno.inbox, act)
        if code not in (200, 202):
            raise AssertionError(f"{ident}: {code} {answer!r}")

    def until(what: str, check, timeout: float = 45):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            got = check()
            if got:
                return got
            time.sleep(0.5)
        raise AssertionError(f"quote consent: {what}")

    def in_home(text: str):
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        return next((i for i in (home if status == 200 else []) if text in i.get("content", "")), None)

    def state_is(text: str, state: str, shown: bool):
        quote = (in_home(text) or {}).get("quote") or {}
        return quote.get("state") == state and bool(quote.get("quoted_status")) == shown

    def stamp_for(ident: str, quote: str, target: str) -> str:
        return stub.add_object({"id": f"{stub.base}/objects/{marker}-{ident}", "type": "QuoteAuthorization",
                                "attributedTo": stub.actor_id("quoted"),
                                "interactingObject": quote, "interactionTarget": target})

    def mentioning(who: str, text: str, ident: str) -> dict:
        note = stub.note(who, f"hi {name} {text} {marker}", ident=f"{marker}-{ident}")
        note["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
        note["to"] = [PUBLIC, xeno.actor]
        return note

    def answers(kind: str, quote: str) -> list[dict]:
        return [i["activity"] for i in stub.received(kind, actor=xeno.actor)
                if isinstance(i["activity"].get("object"), dict)
                and i["activity"]["object"].get("instrument") == quote]

    def stored(uri: str) -> dict:
        return json.loads((xeno.data / "object" / (hashlib.md5(uri.encode()).hexdigest() + ".json")).read_text())

    # Read here: no stamp, somebody else's stamp, the right one, deleted.
    target = mentioning("quoted", "original", "target")
    deliver("quoted", "Create", target, "target-create")
    until("the post to quote never reached Home", lambda: in_home(f"original {marker}"))
    for ident in ("bare", "forged", "right"):
        note = mentioning("quoter", ident, ident)
        note["quote"] = target["id"]
        if ident == "forged":
            note["quoteAuthorization"] = stamp_for("stamp-forged", f"{stub.base}/objects/another", target["id"])
        elif ident == "right":
            note["quoteAuthorization"] = stamp_for("stamp-right", note["id"], target["id"])
        deliver("quoter", "Create", note, f"{ident}-create")
    until("a stamped quote is not shown", lambda: state_is(f"right {marker}", "accepted", True))
    until("a stamp for another quote is not refused", lambda: state_is(f"forged {marker}", "rejected", False))
    if not state_is(f"bare {marker}", "pending", False):
        raise AssertionError(f"a quote without a stamp is not pending: {in_home(f'bare {marker}')!r}")
    stamp = f"{stub.base}/objects/{marker}-stamp-right"
    stub.objects.pop(stamp)
    deliver("quoted", "Delete", stamp, "stamp-delete")
    until("a deleted stamp still shows the post", lambda: state_is(f"right {marker}", "revoked", False))

    # Written here.
    deliver("quotefan", "Follow", xeno.actor, "follow")
    until("the follower was not accepted", lambda: stub.received("Accept", actor=xeno.actor)
          and any(i["path"] == "/inbox/quotefan" for i in stub.received("Accept", actor=xeno.actor)))
    status, mine = xeno.api("POST", "/api/v1/statuses", token, urllib.parse.urlencode(
        {"status": f"my view {marker}", "quoted_status_id": in_home(f"original {marker}")["id"]}))
    if status != 200:
        raise AssertionError(f"quoting a remote post: {status} {mine!r}")
    asked = until("no QuoteRequest was sent", lambda: next(
        (i["activity"] for i in stub.received("QuoteRequest", actor=xeno.actor)
         if (i["activity"].get("instrument") or {}).get("id") == mine["uri"]), None))
    if asked.get("object") != target["id"] or asked["instrument"].get("quote") != target["id"]:
        raise AssertionError(f"the QuoteRequest does not say what it asks: {asked!r}")
    if not state_is(f"my view {marker}", "pending", False):
        raise AssertionError(f"our quote is not pending before the answer: {in_home(f'my view {marker}')!r}")
    given = stamp_for("stamp-given", mine["uri"], target["id"])
    deliver("quoted", "Accept", asked, "accept", result=given)
    until("the Accept does not show the post", lambda: state_is(f"my view {marker}", "accepted", True))
    until("our quote does not carry the stamp", lambda: stored(mine["uri"]).get("quoteAuthorization") == given)
    until("the follower was not sent the stamp", lambda: any(
        i["path"] == "/inbox/quotefan" and i["activity"]["object"].get("quoteAuthorization") == given
        for i in stub.received("Update", actor=xeno.actor) if isinstance(i["activity"].get("object"), dict)))
    stub.objects.pop(given)
    deliver("quoted", "Delete", given, "given-delete")
    until("our quote still shows the withdrawn post", lambda: state_is(f"my view {marker}", "revoked", False))
    until("our quote still carries the stamp", lambda: "quoteAuthorization" not in stored(mine["uri"]))
    until("the Delete of the stamp was not handed on", lambda: any(
        i["path"] == "/inbox/quotefan" and i["activity"].get("object") == given
        for i in stub.received("Delete", actor=stub.actor_id("quoted"))))

    # Of a post written here.
    status, own = xeno.api("POST", "/api/v1/statuses", token, urllib.parse.urlencode(
        {"status": f"quote me {marker}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"post to be quoted: {status}")
    policy = until("our post is not stored", lambda: stored(own["uri"])).get("interactionPolicy")
    if (policy or {}).get("canQuote", {}).get("automaticApproval") not in (PUBLIC, [PUBLIC]):
        raise AssertionError(f"our post does not say who may quote it: {policy!r}")

    def ask(ident: str) -> dict:
        note = mentioning("quoter", ident, ident)
        note["quote"] = own["uri"]
        deliver("quoter", "QuoteRequest", own["uri"], f"{ident}-request", instrument=note)
        return note

    quote = ask("quoting-you")
    yes = until("the QuoteRequest was not accepted", lambda: answers("Accept", quote["id"]))[0]
    stamp = yes.get("result", "")

    def served():
        code, _, data = http_json("GET", xeno.base + urllib.parse.urlsplit(stamp).path,
                                  {"Host": xeno.host, "Accept": "application/activity+json"})
        return code, data

    code, data = served()
    said = json.loads(data) if code == 200 else {}
    if (said.get("type"), said.get("id"), said.get("attributedTo"), said.get("interactingObject"),
            said.get("interactionTarget")) != ("QuoteAuthorization", stamp, xeno.actor, quote["id"], own["uri"]):
        raise AssertionError(f"the stamp is not served as one: {code} {said!r}")
    quote["quoteAuthorization"] = stamp
    deliver("quoter", "Create", quote, "quoting-you-create")
    until("the quote of our post does not show it", lambda: state_is(f"quoting-you {marker}", "accepted", True))

    def noticed():
        status, items = xeno.api("GET", "/api/v1/notifications?limit=40", token)
        return any(i.get("type") == "quote" and f"quoting-you {marker}" in (i.get("status") or {}).get("content", "")
                   for i in (items if status == 200 else []))

    until("nobody was told of the quote", noticed)
    shown = in_home(f"quoting-you {marker}")
    path = f"/api/v1/statuses/{own['id']}/quotes/{shown['id']}/revoke"
    status, _ = xeno.api("POST", f"/api/v1/statuses/{own['id']}/quotes/{own['id']}/revoke", token, "")
    if status == 200:
        raise AssertionError("a post that quotes nothing was withdrawn from")
    status, answer = xeno.api("POST", path, token, "")
    if status != 200 or (answer.get("quote") or {}).get("state") != "revoked":
        raise AssertionError(f"withdraw from a quote: {status} {answer!r}")
    until("the quote's author was not told", lambda: any(
        (i["activity"].get("object") or {}).get("id") == stamp
        for i in stub.received("Delete", actor=xeno.actor) if isinstance(i["activity"].get("object"), dict)))
    if served()[0] not in (404, 410):
        raise AssertionError(f"the withdrawn stamp is still served: {served()[0]}")
    until("Home still shows our post in the quote", lambda: state_is(f"quoting-you {marker}", "revoked", False))
    deliver("quoter", "QuoteRequest", own["uri"], "again-request", instrument=quote)
    until("a withdrawn quote was not refused", lambda: answers("Reject", quote["id"]))

    # The account's setting.
    def setting(value: str) -> None:
        # A box left out is a box unticked: the others stay as they are.
        before = json.loads((xeno.data / "user" / UID / "user.json").read_text())
        ticked = {box: "on" for box, unset in (("auto_boost", False), ("repair_follows", True))
                  if before.get(box, unset)}
        status, _, _ = http_json(
            "POST", f"{xeno.base}/{UID}/admin/settings/publishing",
            {"Host": xeno.host,
             "Authorization": "Basic " + base64.b64encode(f"{UID}:{xeno.password}".encode()).decode(),
             "Cookie": xeno.guard, "Content-Type": "application/x-www-form-urlencoded"},
            urllib.parse.urlencode({**ticked, "quote_policy": value}).encode())
        kept = json.loads((xeno.data / "user" / UID / "user.json").read_text()).get("quote_policy")
        if status not in (200, 302, 303) or kept != value:
            raise AssertionError(f"set who may quote: {status}")

    setting("nobody")
    try:
        refused = ask("not-you")
        until("nobody may quote, and one did", lambda: answers("Reject", refused["id"]))
        if answers("Accept", refused["id"]):
            raise AssertionError("a refused quote was accepted too")
    finally:
        setting("everyone")


def gallery(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The posts chosen for the gallery: only those with a picture, a page
    at a time, known to nobody but who chose them.  What the author, a
    block or the administrator takes away is not shown."""
    marker = f"gallery-{time.time_ns()}"
    route = "/api/v1/dasyure/gallery"
    second = xeno.oauth_token(SECOND_UID, xeno.second_password)

    def ask(method: str, path: str, body=None, who: str = token, extra: dict | None = None):
        headers = {"Host": xeno.host, "Accept": "application/json", "x-instance-ui": "1", **(extra or {})}
        if who:
            headers["Authorization"] = f"Bearer {who}"
        if body is not None:
            headers["Content-Type"] = "application/json"
        status, answer, data = http_json(method, xeno.base + path, headers,
                                         json.dumps(body).encode() if body is not None else None)
        parsed = json.loads(data) if data.strip().startswith((b"{", b"[")) else data
        return status, {k.lower(): v for k, v in dict(answer).items()}, parsed

    def expect(what: str, got, wanted) -> None:
        if got != wanted:
            raise AssertionError(f"gallery: {what}: {got!r}, not {wanted!r}")

    def until(what: str, check, timeout: float = 45):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            got = check()
            if got:
                return got
            time.sleep(0.3)
        raise AssertionError(f"gallery: {what}")

    for method, path in (("GET", route), ("POST", f"{route}/add"), ("POST", f"{route}/remove")):
        expect(f"{path} without access", ask(method, path, {"id": "0" * 32} if method == "POST" else None, who="")[0], 401)

    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    status, _, html = http_json("GET", f"{xeno.actor}/admin/gallery", {
        "Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard, "Accept": "text/html"})
    expect("the page", (status, b'data-view="gallery"' in html, f'href="{xeno.actor}/admin/gallery"'.encode() in html),
           (200, True, True))

    people = {}
    for who in ("shutter", "sharer", "stranger"):
        stub.add_actor(who, shared_inbox=False)
        status, found = xeno.api("GET", f"/api/v2/search?q={who}@{stub.authority}&type=accounts&resolve=true", token)
        if status != 200 or not found.get("accounts"):
            raise AssertionError(f"account search: {status} {found!r}")
        people[who] = found["accounts"][0]["id"]
        if who != "stranger":
            expect(f"follow {who}", xeno.api("POST", f"/api/v1/accounts/{people[who]}/follow", token, "")[0], 200)

    def picture(name: str, **size) -> dict:
        return {"type": "Document", "mediaType": "image/jpeg", "name": f"a {name}",
                "url": f"{stub.base}/media/{marker}-{name}.jpg", **size}

    def deliver(who: str, kind: str, obj, ident: str, **shape) -> None:
        code, answer = stub.deliver(who, xeno.inbox, stub.activity(
            who, kind, obj, ident=f"{marker}-{ident}", **shape))
        if code not in (200, 202):
            raise AssertionError(f"gallery: {ident}: {code} {answer!r}")

    def write(who: str, ident: str, pictures: list, age: int = 0) -> dict:
        note = stub.note(who, f"{ident} {marker}", ident=f"{marker}-{ident}")
        note["published"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - age))
        note["attachment"] = pictures
        return note

    def masto(note: dict) -> str:
        return hashlib.md5(note["id"].encode()).hexdigest()

    def at_home(note: dict, extra: dict | None = None):
        status, headers, items = ask("GET", "/api/v1/timelines/home?limit=80", extra=extra)
        if status != 200:
            return status, headers, None
        for item in items:
            for one in (item, item.get("reblog") or {}):
                if one.get("uri") == note["id"]:
                    return status, headers, one
        return status, headers, None

    def listed(who: str = token) -> dict:
        status, _, answer = ask("GET", route, who=who)
        expect("the list", status, 200)
        return answer

    def shown(note: dict) -> bool:
        return note["id"] in [one["status"]["uri"] for one in listed()["items"]]

    def choose(note: dict, action: str = "add", who: str = token, status: int = 200) -> None:
        got, _, answer = ask("POST", f"{route}/{action}", {"id": masto(note)}, who=who)
        expect(f"{action} {note['id']}", got, status)
        if status == 200:
            expect(f"{action} {note['id']}", answer, {"in_gallery": action == "add"})

    folder = xeno.data / "user" / UID / "gallery"

    def on_disk(note: dict) -> bool:
        return (folder / f"{masto(note)}.json").exists()

    # Chosen, and what is not to be.
    both = [picture("wide", width=1600, height=900), picture("unsized")]
    photo = write("shutter", "photo", both, age=3 * 86400)
    words = write("shutter", "words", [])
    deliver("shutter", "Create", photo, "photo-create")
    deliver("shutter", "Create", words, "words-create")
    far = write("stranger", "far", [picture("far")])
    deliver("sharer", "Announce", far["id"], "far-announce")
    for note in (photo, words, far):
        until(f"{note['id']} never came", lambda: at_home(note)[2])
    _, headers, item = at_home(photo)
    expect("a photo not chosen", item.get("in_gallery"), False)
    expect("a post without pictures", "in_gallery" in at_home(words)[2], False)
    choose(words, status=422)
    expect("a post that is not here", ask("POST", f"{route}/add", {"id": "0" * 32})[0], 404)
    expect("nothing chosen", listed(), {"total": 0, "items": []})

    choose(photo)
    choose(photo)
    answer = listed()
    expect("the photos", (answer["total"], len(answer["items"])), (2, 1))
    entry = answer["items"][0]
    expect("the date", time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(entry["published"])), photo["published"])
    expect("the state in the list", entry["status"]["in_gallery"], True)
    expect("the sizes", [(one.get("meta") or {}).get("original") for one in entry["status"]["media_attachments"]],
           [{"width": 1600, "height": 900}, None])

    if not headers.get("etag"):
        raise AssertionError("gallery: Home has no entity tag to ask again with")
    status, _, item = at_home(photo, {"If-None-Match": headers["etag"]})
    expect("Home asked again after the choice", (status, (item or {}).get("in_gallery")), (200, True))
    choose(far)
    expect("a chosen photo inside a boost", at_home(far)[2].get("in_gallery"), True)
    choose(far, "remove")
    choose(far, "remove")
    expect("a photo taken out, inside a boost", at_home(far)[2].get("in_gallery"), False)

    # Nobody else knows; nobody adds what they may not read.
    expect("another user's list", listed(second), {"total": 0, "items": []})
    status, _, seen = ask("GET", f"/api/v1/statuses/{masto(photo)}", who=second)
    expect("another user's view", (status, seen.get("in_gallery")), (200, False))
    secret = write("shutter", "secret", [picture("secret")])
    secret.update({"to": [xeno.actor], "cc": []})
    deliver("shutter", "Create", secret, "secret-create", to=[xeno.actor], cc=[])
    until("the private photo never came", lambda: at_home(secret)[2])
    choose(secret, who=second, status=404)
    choose(secret)
    choose(secret, "remove")

    # Pages.
    many = [write("shutter", f"many-{index}", [picture(f"many-{index}")], age=60 * index) for index in range(40)]
    for index, note in enumerate(many):
        deliver("shutter", "Create", note, f"many-{index}-create")
    for note in many:
        until(f"{note['id']} never came",
              lambda: ask("GET", f"/api/v1/statuses/{masto(note)}")[0] == 200)
        choose(note)
    status, headers, first = ask("GET", route)
    expect("the first page", (status, first["total"], [one["status"]["uri"] for one in first["items"]]),
           (200, 42, [note["id"] for note in many]))
    link = re.search(r'<https?://[^/>]+(/[^>]+)>; rel="next"', headers.get("link", ""))
    if not link:
        raise AssertionError(f"gallery: 41 posts and no next page: {headers!r}")
    status, headers, last = ask("GET", link.group(1))
    expect("the second page", (status, [one["status"]["uri"] for one in last["items"]], "total" in last, "link" in headers),
           (200, [photo["id"]], False, False))
    expect("a wrong cursor", ask("GET", f"{route}?cursor=x")[0], 400)
    for note in many:
        choose(note, "remove")
    expect("the photos after the removals", listed()["total"], 2)

    # The author changes it.
    def update(pictures: list, ident: str) -> None:
        photo["attachment"] = pictures
        photo["updated"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        deliver("shutter", "Update", photo, ident)
    update([], "without")
    until("a post without its pictures is still there", lambda: not shown(photo))
    expect("the entry of a post without its pictures", on_disk(photo), True)
    time.sleep(1.1)
    update(both, "with")
    until("the pictures put back are not there", lambda: shown(photo))

    # A block hides, no more.
    expect("block", xeno.api("POST", f"/api/v1/accounts/{people['shutter']}/block", token, "")[0], 200)
    until("a blocked author's photo is still there", lambda: not shown(photo))
    expect("unblock", xeno.api("POST", f"/api/v1/accounts/{people['shutter']}/unblock", token, "")[0], 200)
    until("the photo did not come back after the block", lambda: shown(photo))

    # The author, or the administrator, deletes it.
    choose(far)
    stub.objects[photo["id"]] = {"id": photo["id"], "type": "Tombstone"}
    deliver("shutter", "Delete", {"id": photo["id"], "type": "Tombstone"}, "delete")
    until("a deleted photo is still there", lambda: not shown(photo))
    expect("the entry of a deleted photo", on_disk(photo), False)
    expect("the other photo", (shown(far), on_disk(far)), (True, True))
    expect("erase", ask("POST", "/api/v1/dasyure/erase", {"id": masto(far), "uri": far["id"]})[0], 200)
    expect("an erased photo", (shown(far), on_disk(far)), (False, False))

    # A photo stays when its post is hidden from Home, and, of one to
    # followers, when its reader no longer follows the author.
    kept = write("sharer", "kept", [picture("kept")])
    kept.update({"to": [f"{kept['attributedTo']}/followers", f"{stub.base}/followers/sharer"], "cc": []})
    deliver("sharer", "Create", kept, "kept-create", to=kept["to"], cc=[])
    until("the photo to followers never came", lambda: at_home(kept)[2])
    choose(kept)
    expect("hide", ask("POST", "/api/v1/dasyure/hide", {"id": masto(kept)})[0], 200)
    expect("a hidden photo", shown(kept), True)
    expect("unfollow", xeno.api("POST", f"/api/v1/accounts/{people['sharer']}/unfollow", token, "")[0], 200)
    expect("a photo to followers, no longer followed", (shown(kept), on_disk(kept)), (True, True))
    expect("its post", ask("GET", f"/api/v1/statuses/{masto(kept)}")[0], 200)
    expect("its post, to another user", ask("GET", f"/api/v1/statuses/{masto(kept)}", who=second)[0], 404)
    choose(kept, "remove")
    expect("its post, once taken out", ask("GET", f"/api/v1/statuses/{masto(kept)}")[0], 404)

    # Nothing of all this left the server.
    time.sleep(3)
    with stub.lock:
        sent = [one["activity"] for one in stub.inbox if marker in json.dumps(one.get("activity", {}))]
    expect("messages sent", sent, [])

    # One's own photo.  On the page of an account, which others read, only
    # the reader's own choice is told.
    boundary = f"smoke{time.time_ns()}"
    status, _, answer = http_json(
        "POST", f"{xeno.base}/api/v2/media",
        {"Host": xeno.host, "Authorization": f"Bearer {token}",
         "Content-Type": f"multipart/form-data; boundary={boundary}"},
        (f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"own.png\"\r\n"
         "Content-Type: image/png\r\n\r\n").encode() + PNG_1X1 + f"\r\n--{boundary}--\r\n".encode())
    expect("the upload", status, 200)
    status, _, posted = ask("POST", "/api/v1/statuses", {
        "status": f"own {marker}", "visibility": "public", "media_ids": [json.loads(answer)["id"]]})
    expect("the post", status, 200)
    mine = {"id": posted["uri"]}
    choose(mine)
    expect("one's own photo", shown(mine), True)

    def on_profile(who: str):
        status, _, items = ask("GET", f"/api/v1/accounts/{ACCOUNT['id']}/statuses?limit=40", who=who)
        return next((one for one in (items if status == 200 else []) if one.get("uri") == mine["id"]), None)
    until("the post is not on the profile", lambda: on_profile(token))
    expect("the profile, to its owner", on_profile(token).get("in_gallery"), True)
    expect("the profile, to another user", on_profile(second).get("in_gallery"), False)
    # A visitor reads the posts of an account only where its user said so.
    settings = xeno.data / "user" / UID / "user.json"
    before = settings.read_text()
    settings.write_text(json.dumps({**json.loads(before), "private": False}))
    try:
        seen = on_profile("")
    finally:
        settings.write_text(before)
    expect("the profile, to a visitor", (seen is not None, "in_gallery" in (seen or {})), (True, False))
    # Deleted, which also keeps the account's posts within what the later
    # scenarios can hand to jq as one argument.
    expect("delete", xeno.api("DELETE", f"/api/v1/statuses/{posted['id']}", token)[0], 200)
    until("one's own deleted photo is still there", lambda: not shown(mine))
    expect("the entry of one's own deleted photo", on_disk(mine), False)


def profile_to_each_reader(xeno: Dasyure, token: str) -> None:
    """The posts of an account say "liked", "boosted" and "hated" of whoever
    reads them: not of the account they belong to, and of nobody to a
    visitor."""
    second = xeno.oauth_token(SECOND_UID, xeno.second_password)
    states = ("favourited", "reblogged", "disliked")
    status, posted = xeno.api("POST", "/api/v1/statuses", token,
                              f"status=reader-{time.time_ns()}&visibility=public")
    if status != 200:
        raise AssertionError(f"profile readers: the post: {status} {posted!r}")

    def act(who: str, operation: str) -> None:
        status, answer = xeno.api("POST", f"/api/v1/statuses/{posted['id']}/{operation}", who, "")
        if status != 200:
            raise AssertionError(f"profile readers: {operation}: {status} {answer!r}")

    def read(who: str, tag: str = ""):
        """The state of the post for who, "same" for a 304, and its tag."""
        headers = {"Host": xeno.host, "Accept": "application/json"}
        if who:
            headers["Authorization"] = f"Bearer {who}"
        if tag:
            headers["If-None-Match"] = tag
        status, answer, data = http_json(
            "GET", f"{xeno.base}/api/v1/accounts/{ACCOUNT['id']}/statuses?limit=40", headers)
        answer = {k.lower(): v for k, v in dict(answer).items()}
        if status == 304:
            return "same", answer.get("etag", "")
        found = next((one for one in (json.loads(data) if status == 200 else [])
                      if one.get("uri") == posted["uri"]), None)
        return found and tuple(bool(found.get(name)) for name in states), answer.get("etag", "")

    def expect(what: str, who: str, wanted: tuple) -> None:
        deadline = time.monotonic() + 20
        got = read(who)[0]
        while got != wanted and time.monotonic() < deadline:
            time.sleep(0.5)
            got = read(who)[0]
        if got != wanted:
            raise AssertionError(f"profile readers: {what}: {states} are {got!r}, not {wanted!r}")

    # A visitor reads the posts of an account only where its user said so.
    settings = xeno.data / "user" / UID / "user.json"
    before = settings.read_text()
    settings.write_text(json.dumps({**json.loads(before), "private": False}))
    try:
        expect("nothing done yet", token, (False, False, False))
        act(token, "dislike")
        expect("the owner's hate, to the owner", token, (False, False, True))
        # A browser that read the page as a visitor sends that tag back once
        # its user has logged in.
        _, tag = read("")
        if not tag:
            raise AssertionError("profile readers: the page has no entity tag")
        if read(token, tag)[0] == "same":
            raise AssertionError("profile readers: the visitor's page was taken for the owner's")
        act(token, "undislike")
        act(token, "favourite")
        act(token, "reblog")
        expect("the owner's like and boost, to the owner", token, (True, True, False))
        expect("the owner's like and boost, to a visitor", "", (False, False, False))
        expect("the owner's like and boost, to another user", second, (False, False, False))
        act(second, "favourite")
        act(token, "unfavourite")
        expect("another user's like, to that user", second, (True, False, False))
        expect("another user's like, to the owner", token, (False, True, False))
    finally:
        settings.write_text(before)
        # See gallery(): the account's own posts are deleted.
        xeno.api("DELETE", f"/api/v1/statuses/{posted['id']}", token)


def hidden_from_home(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A post its reader hid stays out of Home when Home is read again, with
    its replies and with whoever boosts it; another user still has it."""
    marker = f"hidden-{time.time_ns()}"
    second = xeno.oauth_token(SECOND_UID, xeno.second_password)
    friend, stranger = f"friend{marker[7:]}", f"stranger{marker[7:]}"
    for who in (friend, stranger):
        stub.add_actor(who, shared_inbox=False)
    for reader in (token, second):
        status, found = xeno.api(
            "GET", f"/api/v2/search?q={friend}@{stub.authority}&type=accounts&resolve=true", reader)
        if status != 200 or not found.get("accounts"):
            raise AssertionError(f"hidden: account search: {status} {found!r}")
        status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", reader, "")
        if status != 200:
            raise AssertionError(f"hidden: follow: {status}")

    def deliver(who: str, kind: str, obj, ident: str) -> None:
        code, answer = stub.deliver(who, xeno.inbox, stub.activity(who, kind, obj, ident=f"{marker}-{ident}"))
        if code not in (200, 202):
            raise AssertionError(f"hidden: {ident}: {code} {answer!r}")

    def write(who: str, ident: str, **shape) -> dict:
        return stub.note(who, f"{ident} {marker}", ident=f"{marker}-{ident}", **shape)

    def home(reader: str, tag: str = "") -> tuple[int, dict, str]:
        """Home's posts of this check, by name, with their ids; and its tag."""
        headers = {"Host": xeno.host, "Accept": "application/json", "Authorization": f"Bearer {reader}"}
        if tag:
            headers["If-None-Match"] = tag
        status, answer, data = http_json("GET", f"{xeno.base}/api/v1/timelines/home?limit=80", headers)
        seen = {}
        for item in json.loads(data) if status == 200 else []:
            shown = item.get("reblog") or item
            uri = shown.get("uri") or ""
            if marker in uri:
                seen[uri.split(f"{marker}-")[1]] = shown["id"]
        return status, seen, {k.lower(): v for k, v in dict(answer).items()}.get("etag", "")

    def until(reader: str, wanted: set) -> dict:
        deadline = time.monotonic() + 45
        while True:
            _, seen, _ = home(reader)
            if set(seen) == wanted:
                return seen
            if time.monotonic() > deadline:
                raise AssertionError(f"hidden: Home has {sorted(seen)}, not {sorted(wanted)}")
            time.sleep(0.5)

    parent = write(friend, "parent")
    deliver(friend, "Create", parent, "parent-create")
    until(token, {"parent"})
    deliver(friend, "Create", write(friend, "reply", in_reply_to=parent["id"]), "reply-create")
    deliver(friend, "Create", write(friend, "kept"), "kept-create")
    far = write(stranger, "boosted")
    deliver(friend, "Announce", far["id"], "boost")
    every = {"parent", "reply", "kept", "boosted"}
    seen = until(token, every)
    until(second, every)
    _, _, tag = home(token)

    for name in ("parent", "boosted"):
        status, _, answer = http_json(
            "POST", f"{xeno.base}/api/v1/dasyure/hide",
            {"Host": xeno.host, "Accept": "application/json", "x-instance-ui": "1",
             "Content-Type": "application/json", "Authorization": f"Bearer {token}"},
            json.dumps({"id": seen[name]}).encode())
        if status != 200:
            raise AssertionError(f"hidden: hide {name}: {status} {answer!r}")
    status, seen, _ = home(token, tag)
    if (status, set(seen)) != (200, {"kept"}):
        raise AssertionError(f"hidden: Home read again after Hide: {status} {sorted(seen)}, not only ['kept']")
    if set(home(second)[1]) != every:
        raise AssertionError("hidden: a post one user hid went away from another user's Home")


def object_put_off(xeno: Dasyure, stub: PeerStub) -> None:
    """A post asked for again whose server does not answer is tried later,
    and the log says which post and why."""
    marker = f"putoff-{time.time_ns()}"
    note = stub.note("alice", f"put off {marker}", ident=marker)
    code, answer = stub.deliver("alice", xeno.inbox,
                                stub.activity("alice", "Create", note, ident=f"{marker}-create"))
    if code not in (200, 202):
        raise AssertionError(f"put off: delivery: {code} {answer!r}")
    stub.add_object(note)
    stored = xeno.data / "object" / (hashlib.md5(note["id"].encode()).hexdigest() + ".json")

    def until(what: str, seconds: float, done) -> None:
        deadline = time.monotonic() + seconds
        while not done():
            if time.monotonic() > deadline:
                raise AssertionError(f"put off: {what}")
            time.sleep(0.5)

    def said(context: str, field: str, **wanted) -> bool:
        for line in xeno.log().splitlines():
            if note["id"] not in line or not line.startswith("{"):
                continue
            item = json.loads(line)
            if (item.get("context") == context and item.get(field) == note["id"]
                    and all(item.get(name) == value for name, value in wanted.items())):
                return True
        return False

    until("the post was not stored", 30, stored.exists)
    path = urllib.parse.urlsplit(note["id"]).path
    stub.mute.add(path)
    try:
        # The object gone, the consistency run asks its server for it.
        stored.unlink()
        (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
        (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))
        until("no line says why the post was put off", 60,
              lambda: said("queue.object-request", "object-id", reason="fetch-no-answer"))
        until("the deferred line does not name the post", 10,
              lambda: said("queue.worker", "target", type="object_request"))
    finally:
        stub.mute.discard(path)
    until("the post was not asked for again", 180, stored.exists)


def forum(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The discussions of Home and of a hashtag, one row each: a reply
    counts without the hashtag, is new until it is read, and is not
    counted once its author is blocked.  Pages lead to the end, and two
    posts that answer each other stop nothing."""
    marker = f"forum-{time.time_ns()}"
    tag = f"città{time.time_ns()}"
    people = {}
    for who in ("forumfan", "forumfoe"):
        stub.add_actor(who, shared_inbox=False)
        status, found = xeno.api("GET", f"/api/v2/search?q={who}@{stub.authority}&type=accounts&resolve=true", token)
        if status != 200 or not found.get("accounts"):
            raise AssertionError(f"account search: {status} {found!r}")
        people[who] = found["accounts"][0]["id"]
        status, _ = xeno.api("POST", f"/api/v1/accounts/{people[who]}/follow", token, "")
        if status != 200:
            raise AssertionError(f"follow {who}: {status}")

    def ask(method: str, path: str, body=None, signed_in: bool = True):
        headers = {"Host": xeno.host, "Accept": "application/json"}
        if signed_in:
            headers["Authorization"] = f"Bearer {token}"
        if body is not None:
            headers["Content-Type"] = "application/json"
        status, answer, data = http_json(method, xeno.base + path, headers,
                                         json.dumps(body).encode() if body is not None else None)
        parsed = json.loads(data) if data.strip().startswith((b"{", b"[")) else data
        return status, {k.lower(): v for k, v in dict(answer).items()}, parsed

    home, tagged, yours, read = (f"/api/v1/dasyure/forum/{one}" for one in (
        "home", f"tag/{urllib.parse.quote(tag)}", "yours", "read"))
    for method, path in (("GET", home), ("GET", tagged), ("GET", yours), ("POST", read)):
        status, _, _ = ask(method, path, {} if method == "POST" else None, signed_in=False)
        if status != 401:
            raise AssertionError(f"{path} without access answers {status}, not 401")

    def rows(path: str) -> list[dict]:
        status, _, items = ask("GET", path)
        if status != 200 or not isinstance(items, list):
            raise AssertionError(f"{path}: {status} {items!r}")
        return items

    def until(what: str, check, timeout: float = 45):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            got = check()
            if got:
                return got
            time.sleep(0.5)
        raise AssertionError(f"forum: {what}")

    def send(who: str, text: str, ident: str, parent: str = "", tags: bool = False, age: int = 0) -> str:
        note = stub.note(who, f"{text} {marker}", ident=f"{marker}-{ident}")
        if age:
            note["published"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - age))
        if parent:
            note["inReplyTo"] = parent
        if tags:
            note["tag"] = [{"type": "Hashtag", "name": f"#{tag}", "href": f"{stub.base}/tags/{tag}"}]
        code, answer = stub.deliver(who, xeno.inbox, stub.activity(
            who, "Create", note, ident=f"{marker}-{ident}-create", to=[PUBLIC]))
        if code not in (200, 202):
            raise AssertionError(f"{ident}: {code} {answer!r}")
        return note["id"]

    def row(path: str, text: str):
        found = [item for item in rows(path) if text in item.get("title", "")]
        if len(found) > 1:
            raise AssertionError(f"one discussion on {len(found)} rows of {path}")
        return found[0] if found else None

    rows(home)  # the first use: what comes later is new
    time.sleep(1.1)
    question = send("forumfan", "question", "question", tags=True)
    first = until("the discussion of the hashtag never came", lambda: row(tagged, f"question {marker}"))
    if (first["replies_count"], first["new_count"], first["last_account"]) != (0, 0, None):
        raise AssertionError(f"a post without replies: {first!r}")
    for path in (home, tagged):
        if row(f"{path}?answered=1", f"question {marker}"):
            raise AssertionError(f"a post without replies among those with replies of {path}")
    send("forumfoe", "answer", "answer", parent=question)
    got = until("the reply is not counted", lambda: next(
        (one for one in [row(tagged, f"question {marker}")] if one and one["replies_count"]), None))
    if (got["replies_count"], got["new_count"], got["replies_more"]) != (1, 1, False) \
            or got["last_account"]["id"] != people["forumfoe"] or got["account"]["id"] != people["forumfan"]:
        raise AssertionError(f"the row of a post with a new reply: {got!r}")
    at_home = until("the discussion is not in Home", lambda: row(home, f"question {marker}"))
    if at_home["id"] != got["id"] or at_home["replies_count"] != 1:
        raise AssertionError(f"Home and the hashtag differ: {at_home!r}")
    for path in (home, tagged):
        if not row(f"{path}?answered=1", f"question {marker}"):
            raise AssertionError(f"a post with a reply is not among those with replies of {path}")

    status, context = xeno.api("GET", f"/api/v1/statuses/{got['id']}/context", token)
    answers = [one["id"] for one in context["descendants"]] if status == 200 else []
    for expected in (answers, []):
        status, _, said = ask("POST", read, {"id": got["id"], "shown": [got["id"], *answers]})
        if status != 200 or len(answers) != 1 or said != {"new": expected}:
            raise AssertionError(f"reading {answers!r} answers {status} {said!r}, not {expected!r}")
    if row(tagged, f"question {marker}")["new_count"] != 0:
        raise AssertionError("a reply that was read is still new")
    status, _, _ = ask("POST", read, {"id": "0" * 32, "shown": []})
    if status != 404:
        raise AssertionError(f"reading a post that is not here answers {status}, not 404")

    # A discussion opened in the middle, as from a notification: what its page
    # did not show is new only if it was before.
    start = send("forumfan", "early", "early", tags=True, age=7200)
    for index in range(3):
        send("forumfoe", f"early {index}", f"early-{index}", parent=start, age=3600 - index)
    send("forumfoe", "late", "late", parent=start)
    early = until("the replies of an old discussion are not counted", lambda: next(
        (one for one in [row(tagged, f"early {marker}")] if one and one["replies_count"] == 4), None))
    if early["new_count"] != 1:
        raise AssertionError(f"replies older than the first use are new: {early!r}")
    status, context = xeno.api("GET", f"/api/v1/statuses/{early['id']}/context", token)
    middle = next(one["id"] for one in context["descendants"] if f"early 1 {marker}" in one["content"])
    status, _, said = ask("POST", read, {"id": middle, "shown": [early["id"], middle]})
    if status != 200 or said != {"new": []}:
        raise AssertionError(f"reading an old reply answers {status} {said!r}")
    after = row(tagged, f"early {marker}")
    if after["new_count"] != 1:
        raise AssertionError(f"opened in the middle, {after['new_count']} replies are new, not 1")

    # In Home only for the boost of someone followed, until that one is blocked.
    stub.add_actor("forumfar", shared_inbox=False)
    far = stub.note("forumfar", f"boosted {marker}", ident=f"{marker}-boosted")
    code, answer = stub.deliver("forumfoe", xeno.inbox, stub.activity(
        "forumfoe", "Announce", far["id"], ident=f"{marker}-announce", to=[PUBLIC]))
    if code not in (200, 202):
        raise AssertionError(f"announce: {code} {answer!r}")
    boosted = until("a boost never reached the forum", lambda: row(home, f"boosted {marker}"))
    if (boosted["boosted_by"] or {}).get("id") != people["forumfoe"]:
        raise AssertionError(f"the boost does not say whose: {boosted!r}")

    status, _ = xeno.api("POST", f"/api/v1/accounts/{people['forumfoe']}/block", token, "")
    if status != 200:
        raise AssertionError(f"block: {status}")
    until("a blocked person's boost is still in the forum", lambda: not row(home, f"boosted {marker}"))
    until("a blocked author's reply is still counted",
          lambda: row(tagged, f"question {marker}")["replies_count"] == 0)

    many = [f"many-{index}" for index in range(25)]
    for text in many:
        send("forumfan", text, text, tags=True)

    def everything(path: str) -> list[list[dict]]:
        pages, following = [], path
        while following:
            status, headers, items = ask("GET", following)
            if status != 200 or len(pages) > 50:
                raise AssertionError(f"{following}: {status} after {len(pages)} pages")
            pages.append(items)
            link = re.search(r'<([^>]+)>; rel="next"', headers.get("link", ""))
            following = link.group(1).removeprefix(f"https://{xeno.host}") if link else ""
            if not following.isascii():
                raise AssertionError(f"a browser would read this next page as another one: {following}")
            if following and not following.startswith("/"):
                raise AssertionError(f"the next page is elsewhere: {following}")
        return pages

    for path in (home, tagged):
        def all_there() -> bool:
            pages = everything(path)
            titles = [item["title"] for page in pages for item in page]
            return (len(pages[0]) == 20 and len(pages) > 1
                    and all(titles.count(f"{text} {marker}") == 1 for text in many))
        until(f"25 discussions are not all in the pages of {path}", all_there)
        status, _, _ = ask("GET", f"{path}?cursor=xxx")
        if status != 400:
            raise AssertionError(f"a wrong cursor answers {status}, not 400: {path}")

    status, _, _ = ask("GET", f"{yours}?cursor=xxx")
    if status != 400:
        raise AssertionError(f"a wrong cursor answers {status}, not 400: {yours}")

    # Two posts that answer each other.
    ring = [f"{stub.base}/objects/{marker}-ring-{index}" for index in (0, 1)]
    for index in (0, 1):
        note = stub.note("forumfan", f"ring {marker}", ident=f"{marker}-ring-{index}")
        if note["id"] != ring[index]:
            raise AssertionError(f"the id of a post is {note['id']}, not {ring[index]}")
    for index in (0, 1):
        send("forumfan", "ring", f"ring-{index}", parent=ring[1 - index])
    entry = until("the ring never reached the forum", lambda: row(home, f"ring {marker}"))
    began = time.monotonic()
    status, context = xeno.api("GET", f"/api/v1/statuses/{entry['id']}/context", token)
    if status != 200 or time.monotonic() - began > 5 or not (context["ancestors"] or context["descendants"]):
        raise AssertionError(f"a ring of replies: {status} {context!r} in {time.monotonic() - began:.1f} s")

    # Only with replies: one's own stay, and the next page leaves out as well.
    own = [f"own-{index} {marker}" for index in range(21)]
    own_ids = []
    for text in own:
        status, answer = xeno.api("POST", "/api/v1/statuses", token, urllib.parse.urlencode({"status": text}))
        if status != 200:
            raise AssertionError(f"{text}: {status} {answer!r}")
        own_ids.append(answer["id"])

    def filtered() -> bool:
        pages = everything(f"{home}?answered=1")
        titles = [item["title"] for page in pages for item in page]
        if any(f"{text} {marker}" in titles for text in many):
            raise AssertionError("a post without replies on a page of those with replies")
        return len(pages) > 1 and all(titles.count(text) == 1 for text in own)
    until("one's own discussions are not all among those with replies", filtered)

    # One's own discussions: those started and those answered in, even with a
    # reply only its reader sees, each once; not those of others.
    def write(text: str, **more) -> dict:
        status, answer = xeno.api("POST", "/api/v1/statuses", token,
                                  urllib.parse.urlencode({"status": f"{text} {marker}", **more}))
        if status != 200:
            raise AssertionError(f"{text}: {status} {answer!r}")
        own_ids.append(answer["id"])
        return answer

    fan_early = early["id"]
    fan_many = next(item["id"] for page in everything(home) for item in page
                    if item["title"] == f"many-0 {marker}")
    write("mine to early", in_reply_to_id=fan_early)
    write("mine to early again", in_reply_to_id=fan_early)
    write(f"@forumfan@{stub.authority} mine to many", in_reply_to_id=fan_many, visibility="direct")

    def all_mine() -> bool:
        pages = everything(yours)
        titles = [item["title"] for page in pages for item in page]
        if any(f"{text} {marker}" in titles for text in [*many[1:], "question", "ring"]):
            raise AssertionError(f"a discussion of others only is among one's own: {titles!r}")
        return (len(pages) > 1 and all(titles.count(text) == 1 for text in own)
                and titles.count(f"early {marker}") == 1 and titles.count(f"many-0 {marker}") == 1
                and titles.index(f"many-0 {marker}") < titles.index(f"early {marker}") < titles.index(own[-1]))
    until("one's own discussions are not all there, the last written in first", all_mine)

    # A hashtag has its page whatever its letters, and is followed once
    # however it is written.
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()

    def page_of(name: str) -> int:
        status, _, _ = http_json("GET", f"{xeno.base}/{UID}/admin/tag/{urllib.parse.quote(name, safe='')}",
                                 {"Host": xeno.host, "Authorization": f"Basic {login}",
                                  "Cookie": xeno.guard, "Accept": "text/html"})
        return status

    for name, expected in ((tag, 200), ("ada", 200), ("日本", 200), ('a"b', 404), ("a/b", 404), ("a<b", 404)):
        if page_of(name) != expected:
            raise AssertionError(f"the page of {name!r} answers {page_of(name)}, not {expected}")

    # A search finds it with its hash or without, under the name its page has.
    for query in (tag, f"#{tag}", f"##{tag}"):
        status, found = xeno.api("GET", "/api/v2/search?" + urllib.parse.urlencode(
            {"q": query, "type": "hashtags"}), token)
        names = [(one["name"], one["url"]) for one in found["hashtags"]] if status == 200 else status
        expected = [] if query.startswith("##") else [(tag, f"https://{xeno.host}?t={tag}")]
        if names != expected:
            raise AssertionError(f"a search for {query!r} finds {names!r}")

    def followed() -> list[str]:
        status, tags = xeno.api("GET", "/api/v1/followed_tags", token)
        if status != 200:
            raise AssertionError(f"followed tags: {status}")
        return [one["name"] for one in tags if one["name"].lower() == f"forum{tag}".lower()]

    def turn(action: str, name: str) -> None:
        status, _ = xeno.api("POST", f"/api/v1/tags/{urllib.parse.quote(name)}/{action}", token, "")
        if status != 200:
            raise AssertionError(f"{action} {name}: {status}")

    for name in (f"Forum{tag}", f"forum{tag}", f"Forum{tag}"):
        turn("follow", name)
    if followed() != [f"Forum{tag}"]:
        raise AssertionError(f"a hashtag followed three times is there as {followed()!r}")
    # As a list that already has it twice.
    settings = xeno.data / "user" / UID / "user.json"
    kept = json.loads(settings.read_text())
    kept["followed_hashtags"].append(f"#forum{tag}")
    settings.write_text(json.dumps(kept))
    if followed() != [f"Forum{tag}"]:
        raise AssertionError(f"a hashtag kept twice is shown as {followed()!r}")
    turn("unfollow", f"FORUM{tag}")
    if followed():
        raise AssertionError(f"a hashtag no longer followed is still there: {followed()!r}")

    # Taken away again: the scenarios hand the account's posts to jq as one
    # argument, which holds 128 KiB.
    for ident in own_ids:
        status, _ = xeno.api("DELETE", f"/api/v1/statuses/{ident}", token)
        if status != 200:
            raise AssertionError(f"delete an own post: {status}")


def notification_dismiss(xeno: Dasyure, token: str) -> None:
    """Mastodon's dismiss takes one notification away and leaves the rest;
    a second dismiss of it, or of one that never was, is 404."""
    status, items = xeno.api("GET", "/api/v1/notifications?limit=40", token)
    if status != 200 or len(items) < 2:
        raise AssertionError(f"notifications to dismiss from: {status} {len(items or [])}")
    gone, kept = items[0]["id"], items[1]["id"]
    status, body = xeno.api("POST", f"/api/v1/notifications/{gone}/dismiss", token, "")
    if status != 200 or body != {}:
        raise AssertionError(f"dismiss: {status} {body!r}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        status, items = xeno.api("GET", "/api/v1/notifications?limit=40", token)
        ids = [i["id"] for i in (items if status == 200 else [])]
        if gone not in ids:
            break
        time.sleep(0.5)
    else:
        raise AssertionError("the dismissed notification is still listed")
    if kept not in ids:
        raise AssertionError("dismissing one notification took another away")
    for missing in (gone, "1"):
        status, _ = xeno.api("POST", f"/api/v1/notifications/{missing}/dismiss", token, "")
        if status != 404:
            raise AssertionError(f"dismissing {missing} that is not there answers {status}")


def like_once(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """One account liking one post is one notification, though the like
    came twice under two ids; its Undo takes the notification away."""
    marker = f"likeonce-{time.time_ns()}"
    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"liked {marker}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"post to be liked: {status}")
    likes = [stub.activity("alice", "Like", mine["uri"], ident=f"{marker}-like{n}") for n in (1, 2)]

    def favourites() -> list:
        status, items = xeno.api("GET", "/api/v1/notifications?limit=40&types[]=favourite", token)
        return [i for i in (items if status == 200 else [])
                if (i.get("status") or {}).get("uri") == mine["uri"]]

    for like in likes:
        code, _ = stub.deliver("alice", xeno.inbox, like)
        if code not in (200, 202):
            raise AssertionError(f"like delivery: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        status, shown = xeno.api("GET", f"/api/v1/statuses/{mine['id']}", token)
        if favourites() and status == 200 and shown.get("favourites_count", 0) > 0:
            break
        time.sleep(0.5)
    time.sleep(3)
    if len(favourites()) != 1:
        raise AssertionError(f"one account liking one post twice notified {len(favourites())} times")
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Undo", likes[1], ident=f"{marker}-undo"))
    if code not in (200, 202):
        raise AssertionError(f"undo delivery: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and favourites():
        time.sleep(0.5)
    if favourites():
        raise AssertionError("the like was undone and its notification stays")


def follow_again(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A follower who sends its Follow again lost our Accept: it gets one
    more, for the new Follow."""
    marker = f"followagain-{time.time_ns()}"
    stub.add_actor("again")
    follows = [stub.activity("again", "Follow", xeno.actor, ident=f"{marker}-{n}", to=[xeno.actor], cc=[])
               for n in (1, 2)]

    def accepted(follow: dict) -> bool:
        return any(isinstance(r["activity"].get("object"), dict)
                   and r["activity"]["object"].get("id") == follow["id"]
                   for r in stub.received("Accept", actor=xeno.actor))

    for follow in follows:
        code, _ = stub.deliver("again", xeno.inbox, follow)
        if code not in (200, 202):
            raise AssertionError(f"follow delivery: {code}")
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and not accepted(follow):
            time.sleep(0.5)
        if not accepted(follow):
            raise AssertionError(f"no Accept for {follow['id']}")


def remove_follower(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Removing a follower: the owner's one way to drop one whose instance
    closed, which kept every post's receipt short of green.  They leave
    the follower list, their server gets a Reject of their Follow, and
    nothing else: they may follow again."""
    marker = f"leaver-{time.time_ns()}"
    stub.add_actor("leaver")
    leaver = stub.actor_id("leaver")
    follow = stub.activity("leaver", "Follow", xeno.actor, ident=marker, to=[xeno.actor], cc=[])
    code, _ = stub.deliver("leaver", xeno.inbox, follow)
    if code not in (200, 202):
        raise AssertionError(f"leaver follow delivery: {code}")

    me = hashlib.md5(xeno.actor.encode()).hexdigest()

    def follower_ids() -> set:
        status, listed = xeno.api("GET", f"/api/v1/accounts/{me}/followers", token)
        return {item.get("id") for item in (listed if status == 200 else [])}

    their_id = hashlib.md5(leaver.encode()).hexdigest()
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and their_id not in follower_ids():
        time.sleep(0.5)
    if their_id not in follower_ids():
        raise AssertionError("the leaver never became a follower")

    status, relationship = xeno.api("POST", f"/api/v1/accounts/{their_id}/remove_from_followers", token, "")
    if status != 200 or not isinstance(relationship, dict) or relationship.get("followed_by") is not False:
        raise AssertionError(f"remove_from_followers: {status} {relationship!r}")
    if their_id in follower_ids():
        raise AssertionError("a removed follower is still listed")

    #  The Follow itself is not kept: the Reject names it by who asked
    #  and who was asked, as a block's does.
    def rejected() -> bool:
        return any(isinstance(r["activity"].get("object"), dict)
                   and r["activity"]["object"].get("type") == "Follow"
                   and r["activity"]["object"].get("actor") == leaver
                   and r["activity"]["object"].get("object") == xeno.actor
                   for r in stub.received("Reject", actor=xeno.actor))

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not rejected():
        time.sleep(0.5)
    if not rejected():
        raise AssertionError("the removed follower's server got no Reject of its Follow")

    status, _ = xeno.api("POST", f"/api/v1/accounts/{their_id}/remove_from_followers", token, "")
    if status != 404:
        raise AssertionError(f"removing one who no longer follows answers {status}, not 404")


def optional_garbage_quiet(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Counting an actor's collections is a request we can do without:
    when they answer an HTML page, as a Pleroma's internal.fetch does,
    the count is missing and the log says so at debug, not as a warning
    every half hour.  The collections are still asked for, so the check
    is not vacuous."""
    name = f"garbled{time.time_ns()}"
    stub.add_actor(name)
    page = (200, "text/html; charset=utf-8", "<html><body>not here</body></html>")
    for collection in ("outbox", "following", "followers"):
        stub.raw[f"/{collection}/{name}"] = page
    note = stub.note(name, f"garbled collections {name}", ident=f"{name}-note")
    status, _ = xeno.api("GET", "/api/v2/search?resolve=true&limit=1&q="
                         + urllib.parse.quote(note["id"]), token)
    if status != 200:
        raise AssertionError(f"resolving a post of {name}: {status}")

    def asked() -> bool:
        return any(item["method"] == "GET" and item["path"].split("?")[0] == f"/outbox/{name}"
                   for item in list(stub.served))

    deadline = time.monotonic() + 15
    while time.monotonic() < deadline and not asked():
        time.sleep(0.5)
    if not asked():
        raise AssertionError("the actor's collections were not counted at all")
    warned = [line for line in xeno.log().splitlines()
              if name in line and '"untrusted-response-payload"' in line and '"level":"warn"' in line]
    if warned:
        raise AssertionError(f"an optional count's garbage was a warning: {warned[0][:200]}")

def blocked_marked(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Whom the user blocked stays in the federated timeline, marked with a
    warn filter for that user only, and is left out of a thread; who did
    not block them sees the post unmarked (doc/block-rules.md).  The mark
    goes with the unblock."""
    marker = f"pippo-{time.time_ns()}"
    stub.add_actor("pippo")
    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"thread {marker}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"post to be answered: {status}")
    reply = stub.note("pippo", f"{marker}-reply", ident=f"{marker}-reply", in_reply_to=mine["uri"])
    code, _ = stub.deliver("pippo", xeno.inbox, stub.activity("pippo", "Create", reply, ident=f"{marker}-create"))
    if code not in (200, 202):
        raise AssertionError(f"pippo's reply: {code}")

    def anonymous(path: str):
        status, _, data = http_json("GET", xeno.base + path, {"Host": xeno.host, "Accept": "application/json"})
        return json.loads(data) if status == 200 else None

    def warned(items) -> bool | None:
        for item in items or []:
            if f"{marker}-reply" in json.dumps(item):
                return any((one.get("filter") or {}).get("filter_action") == "warn"
                           for one in item.get("filtered") or [])
        return None

    def seen() -> dict:
        _, federated = xeno.api("GET", "/api/v1/timelines/public?limit=40", token)
        _, thread = xeno.api("GET", f"/api/v1/statuses/{mine['id']}/context", token)
        public = anonymous("/api/v1/timelines/public?limit=40")
        return {"federated": f"{marker}-reply" in json.dumps(federated),
                "marked": warned(federated) is True,
                "thread": f"{marker}-reply" in json.dumps(thread),
                "others": f"{marker}-reply" in json.dumps(public),
                "others-marked": warned(public) is True}

    def wait(expected: dict, what: str) -> None:
        # The worker passes every 15 seconds.
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and any(seen()[k] != v for k, v in expected.items()):
            time.sleep(0.5)
        if any(seen()[k] != v for k, v in expected.items()):
            raise AssertionError(f"{what}: {seen()}")

    # The reply names nobody here: it is for nobody, the federated
    # timeline's (doc/federated-user.md), where the viewer's block only
    # marks it for the viewer.
    others = anonymous("/api/v1/timelines/public?limit=1") is not None
    unmarked_others = {"others": True, "others-marked": False} if others else {}
    wait({"federated": True, "marked": False, "thread": True} | unmarked_others, "before the block")
    status, found = xeno.api("GET", f"/api/v2/search?q=pippo@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve pippo: {status} {found!r}")
    pippo = found["accounts"][0]["id"]
    status, _ = xeno.api("POST", f"/api/v1/accounts/{pippo}/block", token)
    if status != 200:
        raise AssertionError(f"block pippo: {status}")
    wait({"federated": True, "marked": True, "thread": False} | unmarked_others, "after the block")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{pippo}/unblock", token)
    if status != 200:
        raise AssertionError(f"unblock pippo: {status}")
    wait({"federated": True, "marked": False, "thread": True} | unmarked_others, "after the unblock")


def block_form(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A Block is applied only in its exact form (doc/block-rules.md,
    invariant 6): signed by its actor, about a local user, with an id on
    the actor's host.  Every other form is refused before anything is
    written, the outcome of each is logged, the same Block twice is
    already there, and an Undo leaves the block standing."""
    ts = time.time_ns()
    for name in ("bfsigner", "bfother", "bfhost", "bfgood"):
        stub.add_actor(name)
    start = time.time() - 1

    def send(signer: str, activity: dict, what: str) -> str:
        code, _ = stub.deliver(signer, xeno.inbox, activity)
        if code not in (200, 202):
            raise AssertionError(f"{what}: {code}")
        return activity["id"]

    # Signed by one actor, claiming another.
    forged = stub.activity("bfother", "Block", xeno.actor, ident=f"bf-forged-{ts}")
    forged_id = send("bfsigner", forged, "forged actor")
    # The id on another host.
    off_host = stub.activity("bfhost", "Block", xeno.actor, ident=f"bf-host-{ts}")
    off_host["id"] = f"https://elsewhere.invalid/activities/bf-host-{ts}"
    off_host_id = send("bfhost", off_host, "id off host")
    # A ban needs a community of the sender's host that the user follows:
    # any other target is refused, and no one leaves anything.
    bogus = stub.activity("bfhost", "Block", xeno.actor, ident=f"bf-target-{ts}")
    bogus["target"] = f"https://elsewhere.invalid/c/forum-{ts}"
    bogus_id = send("bfhost", bogus, "bogus target")
    good_id = send("bfgood", stub.activity("bfgood", "Block", xeno.actor, ident=f"bf-good-{ts}"), "good")

    def outcome(activity_id: str) -> tuple[str, str] | None:
        for item in log_lines_since(start):
            if item.get("context") == "queue.input" and item.get("activity-id") == activity_id \
                    and item.get("info") in ("block", "drop"):
                return item.get("info"), item.get("reason", "")
        return None

    # The second is refused before the branch, by the None the first
    # wrote; either way it is never recorded twice.
    expected = {off_host_id: ("block", "FORM_ID_OFF_HOST"), good_id: ("block", "recorded"),
                bogus_id: ("block", "target-not-a-community-ban")}
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and any(outcome(k) != v for k, v in expected.items()):
        time.sleep(0.5)
    wrong = {k: outcome(k) for k, v in expected.items() if outcome(k) != v}
    if wrong:
        raise AssertionError(f"block outcomes: {wrong}")
    # Sent once the first is recorded: the spool keeps no order between
    # two messages that arrive together.
    again_id = send("bfgood", stub.activity("bfgood", "Block", xeno.actor, ident=f"bf-again-{ts}"), "again")
    # The forged one is refused, never recorded, and told to the user
    # under the signer's name and the name it claimed; one a day each.
    if outcome(forged_id) == ("block", "recorded"):
        raise AssertionError("a Block signed by somebody else was recorded")
    signer, claimed = stub.actor_id("bfsigner"), stub.actor_id("bfother")
    send("bfsigner", stub.activity("bfother", "Block", xeno.actor, ident=f"bf-forged2-{ts}"), "forged again")

    def attempts(who: str) -> list[dict]:
        _, items = xeno.api("GET", "/api/v1/notifications?types[]=block_attempt&limit=80", token)
        return [n for n in items or [] if (n.get("account") or {}).get("uri") == who]

    # The id off host is a forgery too; a bogus target is not.
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not (attempts(signer) and attempts(stub.actor_id("bfhost"))):
        time.sleep(0.5)
    found = attempts(signer)
    # One a day: two only when midnight UTC fell between the two.
    if not 1 <= len(found) <= 2 or any(n.get("instance_claimed_actor") != claimed for n in found):
        raise AssertionError(f"forged Block notification: {found}")
    if not attempts(stub.actor_id("bfhost")):
        raise AssertionError("a Block with its id off host was not told")
    if outcome(again_id) == ("block", "recorded"):
        raise AssertionError("the same Block was recorded twice")

    undo = stub.activity("bfgood", "Undo", {"type": "Block", "actor": stub.actor_id("bfgood"),
                                            "object": xeno.actor}, ident=f"bf-undo-{ts}")
    # Refused at the door (422, for nobody here) or taken in: either way
    # the block stays, as the next Block shows.
    code, _ = stub.deliver("bfgood", xeno.inbox, undo)
    if code not in (200, 202, 422):
        raise AssertionError(f"undo: {code}")
    time.sleep(5)
    if any(item.get("activity-id") == undo["id"] and item.get("reason") == "account-block-record-failed"
           for item in log_lines_since(start)):
        raise AssertionError("the Undo touched the block")
    after = time.time() - 1
    late = stub.activity("bfgood", "Block", xeno.actor, ident=f"bf-late-{ts}")
    late_id = send("bfgood", late, "after the undo")
    time.sleep(10)
    # Still blocked: refused as a None account, or found already there.
    if outcome(late_id) == ("block", "recorded"):
        raise AssertionError(f"the Undo lifted the block: {after}")


def home_filters(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Mastodon 5's Home filters (doc/block-rules.md): exclude_direct,
    exclude_reblogs, exclude_quotes and exclude_replies each leave out
    their kind and nothing else; a reply to oneself is a thread and stays;
    none asked for leaves everything in."""
    stamp = time.time_ns()
    plain = stub.note("alice", f"hf-plain {stamp}", ident=f"hf-plain-{stamp}")
    thread = stub.note("alice", f"hf-thread {stamp}", ident=f"hf-thread-{stamp}",
                       in_reply_to=plain["id"])
    stub.add_actor("hfother")
    elsewhere = stub.note("hfother", f"hf-elsewhere {stamp}", ident=f"hf-elsewhere-{stamp}")
    answer = stub.note("alice", f"hf-answer {stamp}", ident=f"hf-answer-{stamp}",
                       in_reply_to=elsewhere["id"])
    quote = stub.note("alice", f"hf-quote {stamp}", ident=f"hf-quote-{stamp}")
    quote["quoteUri"] = plain["id"]
    quote["quote"] = plain["id"]
    direct = stub.note("alice", f"hf-direct {stamp}", ident=f"hf-direct-{stamp}")
    direct["to"] = [xeno.actor]
    direct["cc"] = []
    direct["tag"] = [{"type": "Mention", "href": xeno.actor}]
    # The parent first: the thread's author is known only once it is stored.
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", plain, ident=f"hf-plain-{stamp}-create"))
    if code not in (200, 202):
        raise AssertionError(f"home filters: delivery of the parent: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        status, items = xeno.api("GET", "/api/v1/timelines/home?limit=40", token)
        if status == 200 and f"hf-plain {stamp}" in json.dumps(items):
            break
        time.sleep(0.5)
    for obj in (thread, answer, quote):
        code, _ = stub.deliver("alice", xeno.inbox,
                               stub.activity("alice", "Create", obj, ident=f"{obj['id'].rsplit('/', 1)[1]}-create"))
        if code not in (200, 202):
            raise AssertionError(f"home filters: delivery of {obj['id']}: {code}")
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", direct, ident=f"hf-direct-{stamp}-create",
                                         to=[xeno.actor], cc=[]))
    if code not in (200, 202):
        raise AssertionError(f"home filters: direct delivery: {code}")
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Announce", elsewhere["id"], ident=f"hf-boost-{stamp}"))
    if code not in (200, 202):
        raise AssertionError(f"home filters: boost delivery: {code}")

    marks = {"plain": f"hf-plain {stamp}", "thread": f"hf-thread {stamp}", "answer": f"hf-answer {stamp}",
             "quote": f"hf-quote {stamp}", "direct": f"hf-direct {stamp}", "boost": f"hf-elsewhere {stamp}"}

    def seen(query: str = "") -> dict:
        status, items = xeno.api("GET", "/api/v1/timelines/home?limit=40" + query, token)
        text = json.dumps(items) if status == 200 else ""
        return {name: mark in text for name, mark in marks.items()}

    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not all(seen().values()):
        time.sleep(1)
    everything = seen()
    if not all(everything.values()):
        raise AssertionError(f"home filters: not all in Home without a filter: {everything}")
    expected = {"exclude_direct": "direct", "exclude_reblogs": "boost",
                "exclude_quotes": "quote", "exclude_replies": "answer"}
    for flag, left_out in expected.items():
        got = seen(f"&{flag}=true")
        want = {name: name != left_out for name in marks}
        if got != want:
            raise AssertionError(f"home filters: {flag}: {got}, wanted {want}")
    got = seen("&exclude_direct=true&exclude_reblogs=true&exclude_quotes=true&exclude_replies=true")
    want = {name: name in ("plain", "thread") for name in marks}
    if got != want:
        raise AssertionError(f"home filters: all four: {got}, wanted {want}")


def only_languages(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """"Show only posts written in these languages": a post in a language
    the list does not take leaves Home; "de" takes de-AT, "de_AT" de-AT
    only; a post naming no language stays, and so does one that names
    the reader.  A remote post's language is the key of its
    contentMap, and one naming none reads null, not "en"."""
    stamp = time.time_ns()
    notes = {}
    for name, lang in (("de", "de"), ("at", "de-AT"), ("fr", "fr"), ("none", None), ("named", "de")):
        note = stub.note("alice", f"xl-{name} {stamp}", ident=f"xl-{name}-{stamp}")
        if lang:
            note["contentMap"] = {lang: note["content"]}
        if name == "named":
            note["tag"] = [{"type": "Mention", "href": xeno.actor, "name": f"@{UID}@{xeno.host}"}]
            note["cc"] = list(note.get("cc", [])) + [xeno.actor]
        notes[name] = note
        code, _ = stub.deliver("alice", xeno.inbox,
                               stub.activity("alice", "Create", note, ident=f"xl-{name}-{stamp}-create"))
        if code not in (200, 202):
            raise AssertionError(f"only languages: delivery of {name}: {code}")

    def home() -> dict:
        status, items = xeno.api("GET", "/api/v1/timelines/home?limit=40", token)
        found = {}
        for item in items if status == 200 else []:
            for name in notes:
                if f"xl-{name} {stamp}" in item.get("content", ""):
                    found[name] = item.get("language")
        return found

    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and len(home()) < len(notes):
        time.sleep(1)
    got = home()
    want = {"de": "de", "at": "de-AT", "fr": "fr", "none": None, "named": "de"}
    if got != want:
        raise AssertionError(f"only languages: Home before any rule, by language: {got}, wanted {want}")

    user_json = xeno.data / "user" / UID / "user.json"

    def only(value: str) -> None:
        code, _, _ = http_json(
            "POST", f"{xeno.base}/{UID}/admin/settings/languages",
            {"Host": xeno.host,
             "Authorization": "Basic " + base64.b64encode(f"{UID}:{xeno.password}".encode()).decode(),
             "Cookie": xeno.guard,
             "Content-Type": "application/x-www-form-urlencoded"},
            urllib.parse.urlencode({"post_langs": json.loads(user_json.read_text()).get("post_langs", ""),
                                    "only_langs": value}).encode())
        if code not in (200, 302, 303):
            raise AssertionError(f"only languages: saving {value!r}: {code}")
        if json.loads(user_json.read_text()).get("only_langs") != value:
            raise AssertionError(f"only languages: {value!r} not saved")

    try:
        for value, left_out in (("it de", {"fr"}),
                                ("fr de_AT", {"de"}),
                                ("fr", {"de", "at"})):
            only(value)
            got = set(home())
            wanted = set(notes) - left_out
            if got != wanted:
                raise AssertionError(f"only languages: {value!r} shows {sorted(got)}, wanted {sorted(wanted)}")
    finally:
        only("")
    if set(home()) != set(notes):
        raise AssertionError("excluded languages: Home not whole again with no language excluded")


def federated_user_rule(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A message reaches either the timelines of the users it is for or the
    federated timeline, never both (doc/federated-user.md).  A post of
    somebody followed is in Home only; one of somebody nobody follows is in
    the federated timeline only; a reply from an account the user holds back
    is in the user's own tarpit and shows nowhere -- not the federated
    timeline, not the thread -- until the user's rule lets it; the system
    user federated is no account."""
    stamp = time.time_ns()

    def timeline(path: str, needle: str, headers_token: str | None = token) -> bool:
        status, items = xeno.api("GET", path, headers_token) if headers_token else (0, [])
        return status == 200 and needle in json.dumps(items)

    followed = stub.note("alice", f"followed {stamp}", ident=f"fed-followed-{stamp}")
    code, _ = stub.deliver("alice", xeno.inbox, stub.activity("alice", "Create", followed,
                                                              ident=f"fed-followed-create-{stamp}"))
    stub.add_actor("erin")
    stranger = stub.note("erin", f"stranger {stamp}", ident=f"fed-stranger-{stamp}")
    code2, _ = stub.deliver("erin", xeno.inbox, stub.activity("erin", "Create", stranger,
                                                              ident=f"fed-stranger-create-{stamp}"))
    if (code, code2) != (202, 202) and not (code in (200, 202) and code2 in (200, 202)):
        raise AssertionError(f"deliveries: {code} {code2}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not (
            timeline("/api/v1/timelines/home?limit=80", f"followed {stamp}")
            and timeline("/api/v1/timelines/public?limit=80", f"stranger {stamp}")):
        time.sleep(0.5)
    where = {"followed in home": timeline("/api/v1/timelines/home?limit=80", f"followed {stamp}"),
             "followed in federated": timeline("/api/v1/timelines/public?limit=80", f"followed {stamp}"),
             "stranger in home": timeline("/api/v1/timelines/home?limit=80", f"stranger {stamp}"),
             "stranger in federated": timeline("/api/v1/timelines/public?limit=80", f"stranger {stamp}")}
    if where != {"followed in home": True, "followed in federated": False,
                 "stranger in home": False, "stranger in federated": True}:
        raise AssertionError(f"either a user's timeline or the federated one: {where}")

    # The user holds an account back (Slow: three days) and it answers.
    stub.add_actor("piada")
    piada = stub.actor_id("piada")
    policy_row(xeno, piada, {"flag": "Slow"})
    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"answer me {stamp}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"the post to answer: {status}")
    name = f"@{UID}@xeno.example"
    reply = stub.note("piada", f"held reply {stamp}", ident=f"fed-held-{stamp}", in_reply_to=mine["uri"])
    reply["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
    reply["to"] = [PUBLIC, xeno.actor]
    code, _ = stub.deliver("piada", xeno.inbox, stub.activity("piada", "Create", reply,
                                                              ident=f"fed-held-create-{stamp}",
                                                              to=[PUBLIC, xeno.actor]))
    if code not in (200, 202):
        raise AssertionError(f"the held reply: {code}")
    tag = f"fed-held-{stamp}"
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not (spool_files_with(xeno, "rate", tag)
                                               or spool_files_with(xeno, "tarpit", tag)):
        time.sleep(0.5)
    if not (spool_files_with(xeno, "rate", tag) or spool_files_with(xeno, "tarpit", tag)):
        raise AssertionError("the held reply is not waiting in the user's rate or tarpit")
    time.sleep(3)
    _, thread = xeno.api("GET", f"/api/v1/statuses/{mine['id']}/context", token)
    shown = {"federated": timeline("/api/v1/timelines/public?limit=80", f"held reply {stamp}"),
             "home": timeline("/api/v1/timelines/home?limit=80", f"held reply {stamp}"),
             "thread": f"held reply {stamp}" in json.dumps(thread)}
    if any(shown.values()):
        raise AssertionError(f"a reply the user holds back shows: {shown}")

    # An instance's flag holds what is for nobody in the federated user's own
    # rate or tarpit.  The sender is on a host of its own, so the row holds
    # nobody else; its actor is written as the server keeps one, key and all.
    host = LANE_HOSTS[6]
    port = stub.authority.rsplit(":", 1)[1]
    far = f"https://{host}:{port}/actors/fedfar"
    (xeno.data / "object" / (hashlib.md5(far.encode()).hexdigest() + ".json")).write_text(json.dumps(
        {"@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/security/v1"],
         "id": far, "type": "Person", "preferredUsername": "fedfar", "inbox": f"https://{host}:{port}/inbox/fedfar",
         "publicKey": {"id": far + "#main-key", "owner": far, "publicKeyPem": stub.public_key}}))
    row = xeno.data / "policy" / (hashlib.md5(host.encode()).hexdigest() + ".json")
    row.parent.mkdir(parents=True, exist_ok=True)
    row.write_text(json.dumps({"schema": 1, "target": host, "flag": "Slow", "origin": "hand",
                               "resurrected": False, "created": int(time.time()), "changed": int(time.time())}))
    try:
        ftag = f"fed-far-{stamp}"
        note = {"@context": "https://www.w3.org/ns/activitystreams", "id": f"{far}/notes/{ftag}",
                "type": "Note", "attributedTo": far, "content": f"<p>far {stamp}</p>",
                "published": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "to": [PUBLIC]}
        create = {"@context": "https://www.w3.org/ns/activitystreams", "id": f"{far}/activities/{ftag}",
                  "type": "Create", "actor": far, "object": note, "to": [PUBLIC]}
        body = json.dumps(create).encode()
        parts = urllib.parse.urlsplit(xeno.inbox)
        headers = sign_headers(stub.private_key, far + "#main-key", "POST", parts.path, parts.netloc, body)
        status, _, _ = http_json("POST", xeno.inbox, headers, body)
        if status not in (200, 202):
            raise AssertionError(f"the far sender's post: {status}")
        # Read as soon as it is found: the minute it waits for may come at
        # once, and it is moved on.
        held = []
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and not held:
            for path in spool_files_with(xeno, "rate", ftag) + spool_files_with(xeno, "tarpit", ftag):
                try:
                    held.append((str(path), json.loads(path.read_text()).get("uid")))
                except FileNotFoundError:
                    pass
            if not held:
                time.sleep(0.05)
        if not held or not all(uid == "federated" for _, uid in held):
            raise AssertionError(f"an instance's flag did not hold a post for nobody in the federated "
                                 f"user's partition: {held}")
        if timeline("/api/v1/timelines/public?limit=80", f"far {stamp}"):
            raise AssertionError("a post an instance's flag holds is in the federated timeline")
    finally:
        row.unlink(missing_ok=True)

    # The system user federated is no account: no WebFinger, no actor, no
    # sign-in, not among the users.
    for path in (f"/.well-known/webfinger?resource=acct:federated@{xeno.host}", "/federated"):
        status, _, _ = http_json("GET", xeno.base + path, {"Host": xeno.host, "Accept": "application/activity+json"})
        if status == 200:
            raise AssertionError(f"the federated user answers {path} with 200")
    fake = base64.b64encode(b"federated:anything").decode()
    status, _, _ = http_json("GET", f"{xeno.base}/federated/admin",
                             {"Host": xeno.host, "Authorization": f"Basic {fake}", "Accept": "text/html"})
    if status == 200:
        raise AssertionError("the federated user signed in")
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    status, _, users = http_json("GET", f"{xeno.base}/{UID}/admin/settings/users",
                                 {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
                                  "Accept": "text/html"})
    if status != 200 or b">federated<" in users:
        raise AssertionError(f"the federated user is listed among the users: {status}")


def long_target(xeno: Dasyure) -> None:
    """A request line longer than the server takes is answered 414 and
    warned about with the client: it used to be closed unanswered, and
    libmicrohttpd logged only an "internal error"."""
    with socket.create_connection(("127.0.0.1", xeno.port), timeout=10) as sock:
        sock.sendall(b"GET /" + b"a" * 5000 + b" HTTP/1.1\r\nHost: " + xeno.host.encode()
                     + b"\r\nConnection: close\r\n\r\n")
        answer = b""
        while chunk := sock.recv(4096):
            answer += chunk
    if not answer.startswith(b"HTTP/1.1 414"):
        raise AssertionError(f"an over-long target answers {answer[:40]!r}, not 414")
    log = xeno.log()
    if '"reason":"target-too-long"' not in log:
        raise AssertionError("the over-long target left no warning")
    if "Application reported internal error" in log:
        raise AssertionError("libmicrohttpd still reports an internal error")


def slow_clients(xeno: Dasyure) -> None:
    """A worker serves one connection at a time, so a client that
    trickles holds one.  Straight to the server, past the TLS fixture:
    a silent connection, headers a line every half second, a body that
    never starts, one at 100 bytes a second are all dropped and warned
    about; a body at 600 bytes a second is served; the hundredth request
    on one connection is answered with Connection: close."""
    import concurrent.futures

    def connect() -> socket.socket:
        return socket.create_connection(("127.0.0.1", xeno.port), timeout=10)

    def closed(sock: socket.socket, start: float, feed=None, limit: float = 10.0):
        """Seconds until the server closed the connection, feeding it
        every half second; None if it was still open after limit, the
        reply's first line if the server answered."""
        sock.settimeout(0.5)
        while time.monotonic() - start < limit:
            if feed:
                try:
                    sock.sendall(feed())
                except OSError:
                    return round(time.monotonic() - start, 1)
            try:
                data = sock.recv(4096)
            except socket.timeout:
                continue
            except OSError:
                return round(time.monotonic() - start, 1)
            if not data:
                return round(time.monotonic() - start, 1)
            return data.split(b"\r\n", 1)[0].decode(errors="replace")
        return None

    def silent():
        with connect() as sock:
            return closed(sock, time.monotonic())

    def trickled_headers():
        with connect() as sock:
            start = time.monotonic()
            sock.sendall(f"GET /api/v1/instance HTTP/1.1\r\nHost: {xeno.host}\r\n".encode())
            return closed(sock, start, lambda: b"X-Slow: x\r\n")

    def body_never():
        with connect() as sock:
            start = time.monotonic()
            sock.sendall(f"POST /inbox HTTP/1.1\r\nHost: {xeno.host}\r\nContent-Type: "
                         f"application/activity+json\r\nContent-Length: 10000\r\n\r\n".encode())
            return closed(sock, start)

    def body(size: int, per_half_second: int):
        with connect() as sock:
            start = time.monotonic()
            sock.sendall(f"POST /inbox HTTP/1.1\r\nHost: {xeno.host}\r\nContent-Type: "
                         f"application/activity+json\r\nContent-Length: {size}\r\n\r\n".encode())
            left = [size]

            def feed() -> bytes:
                chunk = min(left[0], per_half_second)
                left[0] -= chunk
                return b" " * chunk
            return closed(sock, start, feed)

    with concurrent.futures.ThreadPoolExecutor(5) as pool:
        runs = {"silent": pool.submit(silent), "headers": pool.submit(trickled_headers),
                "body-never": pool.submit(body_never), "body-100": pool.submit(body, 100_000, 50),
                "body-600": pool.submit(body, 3_000, 300)}
        got = {name: run.result() for name, run in runs.items()}
    dropped = {"silent": (0.5, 8.0), "headers": (4.5, 7.0), "body-never": (1.5, 4.0),
               "body-100": (2.0, 5.0)}
    for name, (low, high) in dropped.items():
        if not isinstance(got[name], float) or not low <= got[name] <= high:
            raise AssertionError(f"{name}: expected a drop within {low}-{high} s, got {got[name]!r} ({got})")
    if not isinstance(got["body-600"], str) or not got["body-600"].startswith("HTTP/1.1 "):
        raise AssertionError(f"a body at 600 B/s was not served: {got}")

    connection = http.client.HTTPConnection("127.0.0.1", xeno.port, timeout=10)
    try:
        for count in range(1, 101):
            connection.request("GET", "/api/v1/instance", headers={"Host": xeno.host})
            response = connection.getresponse()
            response.read()
            closing = (response.getheader("Connection") or "").lower() == "close"
            if closing != (count == 100):
                raise AssertionError(f"request {count} on one connection: Connection {response.getheader('Connection')!r}")
    finally:
        connection.close()

    log = xeno.log()
    for reason in ("headers_late", "body_late", "body_too_slow"):
        if not re.search(r'"level":"warn".*"info":"slow-client-dropped","reason":"' + reason + '"', log):
            raise AssertionError(f"no warning for {reason} in the log")


def authorized_fetch(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """FEP-d556 and authorized fetch.  /actor has a key and WebFinger
    filters by rel.  With the admin's box ticked an unsigned GET of a
    post is refused 401, with Vary: Signature; an unsigned GET of the
    account gets its key only; a signed one gets everything, unless the
    account's rules block the signer: 403, but the account itself still
    gives its key.  A key behind a peer's
    authorized fetch is asked for signed by /actor.  Unticked, all is as
    before."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    ui = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
          "Accept": "text/html", "Content-Type": "application/x-www-form-urlencoded"}
    plain = {"Host": xeno.host, "Accept": "application/activity+json"}
    stamp = time.time_ns()

    status, _, body = http_json("GET", f"{xeno.base}/actor", plain)
    application = json.loads(body) if status == 200 else {}
    if application.get("publicKey", {}).get("id") != application.get("id", "") + "#main-key" \
            or "PUBLIC KEY" not in application.get("publicKey", {}).get("publicKeyPem", ""):
        raise AssertionError(f"/actor has no key: {status} {body[:300]!r}")
    service = "https://www.w3.org/ns/activitystreams#Service"
    status, _, body = http_json(
        "GET", f"{xeno.base}/.well-known/webfinger?" + urllib.parse.urlencode(
            {"resource": f"https://{xeno.host}/", "rel": service}), {"Host": xeno.host})
    links = json.loads(body).get("links", []) if status == 200 else []
    if not links or any(link.get("rel") != service for link in links) \
            or links[0].get("href") != application["id"]:
        raise AssertionError(f"WebFinger rel filter: {status} {links!r}")

    status, posted = xeno.api("POST", "/api/v1/statuses", token, urllib.parse.urlencode(
        {"status": f"authorized fetch {stamp}", "visibility": "public"}))
    if status != 200 or not isinstance(posted, dict):
        raise AssertionError(f"post: {status} {posted!r}")
    post = posted["uri"]
    post_path = urllib.parse.urlsplit(post).path
    actor_path = urllib.parse.urlsplit(xeno.actor).path

    def toggle(on: bool) -> None:
        form = {"action": "authorized-fetch", **({"on": "1"} if on else {})}
        code, _, page = http_json("POST", f"{xeno.base}/{UID}/admin/settings/remote-instances", ui,
                                  urllib.parse.urlencode(form).encode())
        if code != 200 or (b'id="xeno-af" checked' in page) != on:
            raise AssertionError(f"authorized fetch {'on' if on else 'off'}: {code}")

    def signed_get(name: str, path: str) -> tuple[int, dict, bytes]:
        headers = stub.signed_headers(name, "GET", path, xeno.host, b"",
                                      signed_names="(request-target) host date")
        headers.pop("Digest", None)
        headers.pop("Content-Type", None)
        return http_json("GET", f"{xeno.base}{path}", {**headers, "Accept": "application/activity+json"})

    toggle(True)
    try:
        status, headers, _ = http_json("GET", post, plain)
        vary = " ".join(v for k, v in headers.items() if k.lower() == "vary")
        if status != 401 or "Signature" not in vary:
            raise AssertionError(f"unsigned GET of a post: {status}, Vary {vary!r}")
        status, _, body = http_json("GET", xeno.actor, plain)
        reduced = json.loads(body) if status == 200 else {}
        if "publicKey" not in reduced or not set(reduced) <= {
                "@context", "id", "type", "preferredUsername", "inbox", "outbox", "publicKey"}:
            raise AssertionError(f"unsigned GET of the account: {status} {sorted(reduced)}")
        status, _, body = signed_get("alice", post_path)
        if status != 200 or json.loads(body).get("id") != post:
            raise AssertionError(f"signed GET of a post: {status} {body[:200]!r}")
        status, _, body = signed_get("alice", actor_path)
        if status != 200 or "followers" not in json.loads(body):
            raise AssertionError(f"signed GET of the account: {status} {body[:200]!r}")

        stub.add_actor("afblocked")
        status, _, _ = http_json("POST", f"{xeno.base}/{UID}/admin/settings/remote-users", ui,
                                 urllib.parse.urlencode({"action": "add", "target": stub.actor_id("afblocked"),
                                                         "flag": "None"}).encode())
        if status != 200:
            raise AssertionError(f"blocking the signer: {status}")
        status, _, _ = signed_get("afblocked", post_path)
        if status != 403:
            raise AssertionError(f"a blocked signer's GET: {status}")
        # The key is given out whatever the flags say (doc/authorized-fetch.md).
        status, _, body = signed_get("afblocked", actor_path)
        reduced = json.loads(body) if status == 200 else {}
        if "publicKey" not in reduced or not set(reduced) <= {
                "@context", "id", "type", "preferredUsername", "inbox", "outbox", "publicKey"}:
            raise AssertionError(f"a blocked signer's GET of the account: {status} {sorted(reduced)}")

        stub.add_actor("afkey")
        key_path = urllib.parse.urlsplit(stub.actor_id("afkey")).path
        stub.signed_only.add(key_path)
        note = stub.note("afkey", f"behind authorized fetch {stamp}", ident=f"af-note-{stamp}")
        stub.deliver("afkey", xeno.inbox, stub.activity("afkey", "Create", note, ident=f"af-create-{stamp}"))
        wanted = f'keyId="{application["id"]}#main-key"'
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and not any(
                item["path"] == key_path and wanted in item["headers"].get("signature", "")
                for item in list(stub.served)):
            time.sleep(0.5)
        if not any(item["path"] == key_path and wanted in item["headers"].get("signature", "")
                   for item in list(stub.served)):
            raise AssertionError("the key behind authorized fetch was not asked for signed by /actor: "
                                 + repr([(i["path"], i["headers"].get("signature", "")[:80])
                                         for i in stub.served if i["path"] == key_path]))
    finally:
        toggle(False)
    status, _, _ = http_json("GET", post, plain)
    if status != 200:
        raise AssertionError(f"unsigned GET of a post with authorized fetch off: {status}")


def purge_clears_disk(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A flag with Purge, whatever its reason, clears the disk of its
    account: the post, a boost of it by somebody followed, every copy in
    a timeline; and nothing of theirs is stored after, from the inbox or
    from a search.  What the spool refused waits in terminal for its
    retention only."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    ui = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
          "Accept": "text/html", "Content-Type": "application/x-www-form-urlencoded"}
    stamp = time.time_ns()
    word = f"zxqpurge{stamp}"
    stub.add_actor("illicit")
    actor = stub.actor_id("illicit")

    def holding() -> list[str]:
        found = subprocess.run(["grep", "-rl", word, str(xeno.data)], text=True, stdout=subprocess.PIPE).stdout
        return [line.replace(str(xeno.data) + "/", "") for line in found.split()]

    def deliver(name: str, activity: dict, what: str) -> None:
        code, _ = stub.deliver(name, xeno.inbox, activity)
        if code not in (200, 202):
            raise AssertionError(f"{what}: {code}")

    post = stub.note("illicit", f"{word} post", ident=f"purge-post-{stamp}")
    stub.add_object(post)
    deliver("illicit", stub.activity("illicit", "Create", post, ident=f"purge-create-{stamp}"), "the post")
    time.sleep(3)
    deliver("alice", stub.activity("alice", "Announce", post["id"], ident=f"purge-boost-{stamp}"), "alice's boost")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not any(p.startswith(f"user/{UID}/maildir-v1/home/") for p in holding()):
        time.sleep(0.5)
    if not any(p.startswith(f"user/{UID}/maildir-v1/home/") for p in holding()):
        raise AssertionError(f"the boost never reached Home: {holding()}")

    status, _, page = http_json("POST", f"{xeno.base}/{UID}/admin/settings/remote-users", ui,
                                urllib.parse.urlencode({"action": "add", "target": actor, "flag": "None",
                                                        "purge": "1"}).encode())
    if status != 200 or b'name="purge" value="1" checked' not in page:
        raise AssertionError(f"a flag with Purge: {status}")
    row = xeno.data / "user" / UID / "policy" / (hashlib.md5(actor.encode()).hexdigest() + ".json")
    deadline = time.monotonic() + 150
    while time.monotonic() < deadline and json.loads(row.read_text()).get("purged", 0) == 0:
        time.sleep(1)
    if json.loads(row.read_text()).get("purged", 0) == 0:
        raise AssertionError(f"the purge never ran: {row.read_text()}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and holding():
        time.sleep(0.5)
    if holding():
        raise AssertionError(f"the purge left the post on disk: {holding()}")
    for path in ("/api/v1/timelines/home?limit=40", "/api/v1/timelines/public?limit=40"):
        _, answer = xeno.api("GET", path, token)
        if word in json.dumps(answer):
            raise AssertionError(f"{path} still shows the purged post")

    later = stub.note("illicit", f"{word} later", ident=f"purge-later-{stamp}")
    stub.add_object(later)
    deliver("illicit", stub.activity("illicit", "Create", later, ident=f"purge-later-create-{stamp}"), "a later post")
    searched = stub.note("illicit", f"{word} searched", ident=f"purge-searched-{stamp}")
    stub.add_object(searched)
    xeno.api("GET", "/api/v2/search?" + urllib.parse.urlencode(
        {"q": searched["id"], "type": "statuses", "resolve": "true"}), token)
    time.sleep(8)
    left = [p for p in holding() if "/terminal/" not in p]
    if left:
        raise AssertionError(f"a post after Purge was stored: {left}")


def likes_survive_reload(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A like and a boost the user gives stay shown when Home is read
    again: on a post that came by itself and on a post that came inside
    somebody's boost.  Each Home copy that shows the post carries the
    user in favourited/reblogged and the counts, not only the first
    answer of the action."""
    stamp = time.time_ns()
    friend, other = f"likefriend{stamp % 100000}", f"likeother{stamp % 100000}"
    for name in (friend, other):
        stub.add_actor(name)
    status, found = xeno.api("GET", f"/api/v2/search?q={friend}@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"likes: cannot resolve {friend}: {status}")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token)
    if status != 200:
        raise AssertionError(f"likes: follow {friend}: {status}")
    time.sleep(3)

    direct_word, boosted_word = f"likedirect{stamp}", f"likeboosted{stamp}"
    direct = stub.note(friend, f"{direct_word} post", ident=f"like-direct-{stamp}")
    boosted = stub.note(other, f"{boosted_word} post", ident=f"like-boosted-{stamp}")
    for note in (direct, boosted):
        stub.add_object(note)
    for who, activity in ((friend, stub.activity(friend, "Create", direct, ident=f"like-direct-create-{stamp}")),
                          (friend, stub.activity(friend, "Announce", boosted["id"], ident=f"like-boost-{stamp}"))):
        code, _ = stub.deliver(who, xeno.inbox, activity)
        if code not in (200, 202):
            raise AssertionError(f"likes: deliver {activity['type']}: {code}")

    def shown(item: dict) -> dict:
        return item.get("reblog") or item

    def home_ids() -> dict:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        found = {}
        for item in (home if status == 200 else []):
            inner = shown(item)
            for word in (direct_word, boosted_word):
                if word in (inner.get("content") or "") and word not in found:
                    found[word] = inner.get("id", "")
        return found

    deadline = time.monotonic() + 40
    ids = home_ids()
    while time.monotonic() < deadline and len(ids) < 2:
        time.sleep(0.5)
        ids = home_ids()
    if len(ids) < 2:
        raise AssertionError(f"likes: the posts never reached Home: {ids}")
    # Boost first, keep the page's entity tag, then like: a browser sends
    # the tag back, and the like must not come back as a 304.
    for word, status_id in ids.items():
        status, _ = xeno.api("POST", f"/api/v1/statuses/{status_id}/reblog", token, "")
        if status != 200:
            raise AssertionError(f"likes: reblog {word}: {status}")
    time.sleep(3)
    headers = {"Host": xeno.host, "Accept": "application/json", "Authorization": f"Bearer {token}"}
    status, answered, _ = http_json("GET", xeno.base + "/api/v1/timelines/home?limit=80", headers)
    tag = {k.lower(): v for k, v in answered.items()}.get("etag", "")
    # The post that is in Home only inside boosts first: its like renames
    # no copy, so only the indexes can change the tag.
    for word in (boosted_word, direct_word):
        status, _ = xeno.api("POST", f"/api/v1/statuses/{ids[word]}/favourite", token, "")
        if status != 200:
            raise AssertionError(f"likes: favourite {word}: {status}")
        if word == boosted_word and tag:
            time.sleep(3)
            status, _, _ = http_json("GET", xeno.base + "/api/v1/timelines/home?limit=80",
                                     {**headers, "If-None-Match": tag})
            if status == 304:
                raise AssertionError("likes: Home answered 304 after a like, the browser keeps the old page")

    def marked() -> list[str]:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        missing = []
        for word in (direct_word, boosted_word):
            copies = [shown(item) for item in (home if status == 200 else [])
                      if word in (shown(item).get("content") or "")]
            if not copies:
                missing.append(f"{word}: not in Home")
            for copy in copies:
                if not (copy.get("favourited") and copy.get("reblogged")
                        and copy.get("favourites_count", 0) >= 1 and copy.get("reblogs_count", 0) >= 1):
                    missing.append(f"{word}: favourited={copy.get('favourited')} reblogged={copy.get('reblogged')}"
                                   f" counts={copy.get('favourites_count')}/{copy.get('reblogs_count')}")
        return missing

    deadline = time.monotonic() + 30
    left = marked()
    while time.monotonic() < deadline and left:
        time.sleep(1)
        left = marked()
    if left:
        raise AssertionError(f"likes and boosts lost on reading Home again: {left}")


def erase_from_server(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The administrator's "Delete from the server" of a remote post that
    carries personal data: nothing of it is left on the disk -- the post,
    a boost of it, a quote of it, the mention's notification, the like and
    the bookmark copies -- and it is not written again when it comes back
    by the inbox, boosted, or searched.  Nothing is sent anywhere.  An
    account that is not the administrator is refused, and a post of this
    server is deleted by its author, not erased."""
    stamp = time.time_ns()
    word = f"zxqerase{stamp}"
    name = f"@{UID}@xeno.example"
    stub.add_actor("leaker")

    def holding() -> list[str]:
        found = subprocess.run(["grep", "-rl", word, str(xeno.data)], text=True, stdout=subprocess.PIPE).stdout
        return [line.replace(str(xeno.data) + "/", "") for line in found.split()
                if "/terminal/" not in line]

    def deliver(who: str, activity: dict, what: str) -> None:
        code, _ = stub.deliver(who, xeno.inbox, activity)
        if code not in (200, 202):
            raise AssertionError(f"{what}: {code}")

    def erase(headers: dict, status_id: str, uri: str):
        status, _, data = http_json(
            "POST", f"{xeno.base}/api/v1/dasyure/erase",
            {"Host": xeno.host, "Accept": "application/json", "x-instance-ui": "1",
             "Content-Type": "application/json", **headers},
            json.dumps({"id": status_id, "uri": uri}).encode())
        return status, data

    post = stub.note("leaker", f"hi {name} my phone is {word}", ident=f"erase-post-{stamp}")
    post["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
    post["to"] = [PUBLIC, xeno.actor]
    stub.add_object(post)
    create = stub.activity("leaker", "Create", post, ident=f"erase-create-{stamp}", to=[PUBLIC, xeno.actor])
    deliver("leaker", create, "the post")
    time.sleep(3)
    deliver("alice", stub.activity("alice", "Announce", post["id"], ident=f"erase-boost-{stamp}"), "alice's boost")
    quoting = stub.note("alice", f"hi {name} quoting erase {stamp}", ident=f"erase-quote-{stamp}")
    quoting["quote"] = post["id"]
    quoting["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
    quoting["to"] = [PUBLIC, xeno.actor]
    deliver("alice", stub.activity("alice", "Create", quoting, ident=f"erase-quote-create-{stamp}",
                                   to=[PUBLIC, xeno.actor]), "alice's quote")

    status_id = ""
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not status_id:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        for item in (home if status == 200 else []):
            inner = item.get("reblog") or {}
            if word in (inner.get("content") or ""):
                status_id = inner.get("id", "")
        if not status_id:
            time.sleep(0.5)
    if not status_id:
        raise AssertionError(f"alice's boost never reached Home: {holding()}")
    for action in ("favourite", "bookmark"):
        status, _ = xeno.api("POST", f"/api/v1/statuses/{status_id}/{action}", token, "")
        if status != 200:
            raise AssertionError(f"{action} the post: {status}")
    before = holding()
    for place in (f"user/{UID}/maildir-v1/home/", f"user/{UID}/maildir-v1/notifications/",
                  f"user/{UID}/bookmark/", f"user/{UID}/admire/", "object/"):
        if not any(p.startswith(place) for p in before):
            raise AssertionError(f"the post never reached {place}: {before}")

    plain = f"eraseplain{stamp % 100000}"
    admin = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    status, _, answer = http_json(
        "POST", f"{xeno.base}/{UID}/admin/settings/users",
        {"Host": xeno.host, "Authorization": f"Basic {admin}", "Cookie": xeno.guard, "Accept": "text/html",
         "x-instance-ui": "1", "Content-Type": "application/x-www-form-urlencoded"},
        urllib.parse.urlencode({"action": "create", "uid": plain}).encode())
    found = re.search(r"The password is (\S+) --", answer.decode("utf-8", "replace"))
    if status != 200 or not found:
        raise AssertionError(f"create an account that is not the administrator: {status}")
    other = base64.b64encode(f"{plain}:{html.unescape(found.group(1))}".encode()).decode()
    status, _ = erase({"Authorization": f"Basic {other}", "Cookie": xeno.guard}, status_id, post["id"])
    if status != 403:
        raise AssertionError(f"an account that is not the administrator erased a post: {status}")
    if not holding():
        raise AssertionError("the refused erase removed the post")

    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"mine {stamp}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"a post of this server: {status}")
    status, _ = erase({"Authorization": f"Bearer {token}"}, mine["id"], mine["uri"])
    if status != 422:
        raise AssertionError(f"a post of this server was erased, not left to its author: {status}")

    status, data = erase({"Authorization": f"Bearer {token}"}, status_id, post["id"])
    if status != 200 or not json.loads(data).get("complete"):
        raise AssertionError(f"erase: {status} {data!r}")
    # The timeline copies go by the spool's local delivery, and the
    # journal lets go of a segment some seconds after its last line.
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and holding():
        time.sleep(0.5)
    if holding():
        raise AssertionError(f"the erase left the post on disk: {holding()}")
    grave = json.loads((xeno.data / "object" / (hashlib.md5(post["id"].encode()).hexdigest() + ".json")).read_text())
    if grave.get("type") != "Tombstone" or set(grave) - {"id", "type", "formerType", "attributedTo", "deleted",
                                                          "instanceMutationKey"}:
        raise AssertionError(f"what stands for the erased post holds more than its id: {grave!r}")
    for path in ("/api/v1/timelines/home?limit=80", "/api/v1/timelines/public?limit=80",
                 "/api/v1/notifications?limit=80", "/api/v1/bookmarks", "/api/v1/favourites"):
        _, answer = xeno.api("GET", path, token)
        if word in json.dumps(answer):
            raise AssertionError(f"{path} still shows the erased post")
    time.sleep(2)
    if any(post["id"] in json.dumps(item["activity"]) for item in stub.received("Delete")):
        raise AssertionError("the erase sent a Delete")

    deliver("leaker", dict(create, id=f"{create['id']}-again"), "the post again")
    deliver("alice", stub.activity("alice", "Announce", post["id"], ident=f"erase-boost-again-{stamp}"),
            "a boost again")
    xeno.api("GET", "/api/v2/search?" + urllib.parse.urlencode(
        {"q": post["id"], "type": "statuses", "resolve": "true"}), token)
    time.sleep(8)
    if holding():
        raise AssertionError(f"the erased post was written again: {holding()}")
    boosted_again = subprocess.run(["grep", "-rl", f"erase-boost-again-{stamp}", str(xeno.data / "user" / UID)],
                                   text=True, stdout=subprocess.PIPE).stdout.split()
    if any("/maildir-v1/" in path for path in boosted_again):
        raise AssertionError(f"a boost of the erased post made an entry: {boosted_again}")


def object_file(xeno: Dasyure, ident: str) -> Path:
    """Where the server keeps its copy of an object."""
    return xeno.data / "object" / (hashlib.md5(ident.encode()).hexdigest() + ".json")


def hold_placeholder(xeno: Dasyure, actor: str) -> Path:
    """The copy kept of an author shown before being fetched: an account the
    server knows, whose key it has to ask for."""
    path = object_file(xeno, actor)
    path.write_text(json.dumps({"@context": "https://www.w3.org/ns/activitystreams", "id": actor, "type": "Person",
                                "preferredUsername": actor.rsplit("/", 1)[1], "instance_placeholder": True}))
    return path


def gone_self_delete(xeno: Dasyure, stub: PeerStub) -> None:
    """An account deleted at its origin sends a Delete of itself signed with
    a key its server no longer gives (410 Gone).  It is taken, 202, the copy
    held here goes and the sender stops; refused, it came back for days.  A
    Delete of anything else by such an account is still refused."""
    stamp = time.time_ns()
    name = f"goner{stamp % 100000}"
    stub.add_actor(name)
    stub.gone.add(name)
    actor = stub.actor_id(name)
    held = hold_placeholder(xeno, actor)
    code, _ = stub.deliver(name, xeno.inbox, stub.activity(name, "Delete", actor, ident=f"{name}-delete-self"))
    if code != 202:
        raise AssertionError(f"a gone account's Delete of itself answered {code}")
    if held.exists():
        raise AssertionError("the copy of a gone account stayed after its Delete of itself")
    code, _ = stub.deliver(name, xeno.inbox, stub.activity(name, "Delete", f"{stub.base}/objects/{name}-post",
                                                          ident=f"{name}-delete-post"))
    if code != 401:
        raise AssertionError(f"a gone account's Delete of a post answered {code}")
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and '"reason":"gone-actor-self-delete"' not in xeno.log():
        time.sleep(0.5)
    log = xeno.log()
    if '"reason":"gone-actor-self-delete"' not in log or actor not in log:
        raise AssertionError("the gone account's Delete left no line")

    # Forgeries: a gone key whose query names a stored actor, and a gone
    # key whose path is the stored actor's and longer.  Neither is that
    # actor's own key: both refused, and the stored actor stays.
    victim = stub.actor_id("alice")
    stored = xeno.data / "object" / (hashlib.md5(victim.encode()).hexdigest() + ".json")
    if not stored.exists():
        raise AssertionError("alice is not stored, the forgery check has nothing to guard")
    stub.gone.add("alice-old")
    for key_id in (f"{actor}?{victim}#main-key", f"{victim}-old#main-key"):
        forged = {"@context": "https://www.w3.org/ns/activitystreams", "id": f"{key_id}-forged-delete",
                  "type": "Delete", "actor": victim, "object": victim}
        body = json.dumps(forged).encode()
        parts = urllib.parse.urlsplit(xeno.inbox)
        headers = sign_headers(stub.private_key, key_id, "POST", parts.path, parts.netloc, body)
        status, _, _ = http_json("POST", xeno.inbox, headers, body)
        if status != 401 or not stored.exists():
            raise AssertionError(f"a forged gone key {key_id} answered {status}, stored actor kept: {stored.exists()}")


def unknown_self_delete(xeno: Dasyure, stub: PeerStub) -> None:
    """While a server deletes an account the account's page does not answer,
    and its Delete of itself, sent to everybody, got a 503 until it did.
    Of an account nothing is held here there is nothing to delete: 202 at
    once, its key never asked for.  An account held here is verified."""
    def asked_for(name: str) -> list:
        with stub.lock:
            return [item["path"] for item in stub.served
                    if item["method"] == "GET" and item["path"].split("?")[0] == f"/actors/{name}"]

    stamp = time.time_ns() % 1000000
    victim = stub.actor_id("alice")
    stored = object_file(xeno, victim)
    if not stored.exists():
        code, _ = stub.deliver("alice", xeno.inbox, stub.activity(
            "alice", "Create", stub.note("alice", f"known {stamp}", ident=f"known-{stamp}"), ident=f"known-c-{stamp}"))
        if code != 202 or not stored.exists():
            raise AssertionError(f"alice's post answered {code}, alice stored: {stored.exists()}")

    # Unknown, the object written both ways a Delete names an actor.
    for form in ("address", "object"):
        name = f"leaving{form}{stamp}"
        actor = stub.add_actor(name)
        stub.raw[f"/actors/{name}"] = (503, "text/plain", "being deleted")
        code, _ = stub.deliver(name, xeno.inbox, stub.activity(
            name, "Delete", actor if form == "address" else {"id": actor, "type": "Person"}, ident=f"{name}-delete"))
        if code != 202 or asked_for(name):
            raise AssertionError(f"an unknown account's Delete of itself ({form}) answered {code}, "
                                 f"its key was asked for {len(asked_for(name))} times")
        if object_file(xeno, actor).exists():
            raise AssertionError(f"an unknown account's Delete of itself ({form}) left a copy of it")
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and not any(
                '"reason":"unknown-actor-self-delete"' in line and actor in line for line in xeno.log().splitlines()):
            time.sleep(0.5)
        if not any('"reason":"unknown-actor-self-delete"' in line and actor in line
                   for line in xeno.log().splitlines()):
            raise AssertionError(f"an unknown account's Delete of itself ({form}) left no line")

    # The same unknown account about anything but itself: verified, and its
    # page does not answer.
    name = f"leavingother{stamp}"
    stub.add_actor(name)
    stub.raw[f"/actors/{name}"] = (503, "text/plain", "being deleted")
    for target in (f"{stub.base}/objects/{name}-post", victim):
        code, _ = stub.deliver(name, xeno.inbox, stub.activity(name, "Delete", target, ident=f"{name}-{len(target)}"))
        if code != 503 or not asked_for(name):
            raise AssertionError(f"an unknown account's Delete of {target} answered {code}, not verified")

    # Known only by a placeholder: verified, and kept until its server says.
    name = f"leavingheld{stamp}"
    actor = stub.add_actor(name)
    stub.raw[f"/actors/{name}"] = (503, "text/plain", "being deleted")
    held = hold_placeholder(xeno, actor)
    code, _ = stub.deliver(name, xeno.inbox, stub.activity(name, "Delete", actor, ident=f"{name}-delete"))
    if code != 503 or not asked_for(name) or not held.exists():
        raise AssertionError(f"a known account's Delete of itself answered {code}, copy kept: {held.exists()}")

    # A forger naming a known account: refused, and the account stays.
    forger = f"forger{stamp}"
    stub.rotate_key(forger, publish=False)
    body = json.dumps(stub.activity("alice", "Delete", victim, ident=f"forged-{stamp}")).encode()
    parts = urllib.parse.urlsplit(xeno.inbox)
    headers = sign_headers(stub.actor_keys[forger], f"{victim}#main-key", "POST", parts.path, parts.netloc, body)
    code, _, _ = http_json("POST", xeno.inbox, headers, body)
    if code != 401 or not stored.exists():
        raise AssertionError(f"a forged Delete of a known account answered {code}, account kept: {stored.exists()}")


def delete_answered(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A post that was answered, from elsewhere and from here, or liked, is
    deleted like any other: 200, then 404 to whoever asks for it."""
    marker = f"answered-{time.time_ns()}"
    for who in ("remote", "local", "liked"):
        status, mine = xeno.api("POST", "/api/v1/statuses", token,
                                urllib.parse.urlencode({"status": f"{who} {marker}", "visibility": "public"}))
        if status != 200:
            raise AssertionError(f"post to be answered: {status}")
        if who == "remote":
            reply = stub.note("alice", f"answer {marker}", ident=f"{marker}-reply", in_reply_to=mine["uri"])
            code, _ = stub.deliver("alice", xeno.inbox,
                                   stub.activity("alice", "Create", reply, ident=f"{marker}-create"))
            if code not in (200, 202):
                raise AssertionError(f"reply delivery: {code}")
        elif who == "local":
            status, _ = xeno.api("POST", "/api/v1/statuses", token,
                                 urllib.parse.urlencode({"status": f"self answer {marker}", "visibility": "public",
                                                         "in_reply_to_id": mine["id"]}))
            if status != 200:
                raise AssertionError(f"local reply: {status}")
        else:
            code, _ = stub.deliver("alice", xeno.inbox,
                                   stub.activity("alice", "Like", mine["uri"], ident=f"{marker}-like"))
            if code not in (200, 202):
                raise AssertionError(f"like delivery: {code}")
        count = "favourites_count" if who == "liked" else "replies_count"
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            status, shown = xeno.api("GET", f"/api/v1/statuses/{mine['id']}", token)
            if status == 200 and shown.get(count, 0) > 0:
                break
            time.sleep(0.5)
        else:
            raise AssertionError(f"the {who} post never counted its {count}: {shown!r}")
        status, body = xeno.api("DELETE", f"/api/v1/statuses/{mine['id']}", token)
        if status != 200:
            raise AssertionError(f"deleting a post with a {who} answer: {status} {body!r}")
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            status, _ = xeno.api("GET", f"/api/v1/statuses/{mine['id']}", token)
            if status == 404:
                break
            time.sleep(0.5)
        else:
            raise AssertionError(f"the deleted {who} post still reads {status}")


def unfetched_author(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A post shown in a timeline whose author was never fetched -- it came
    in boosted by somebody else -- answered 404 when opened, and so did its
    author's account.  Whatever the API shows must open."""
    marker = f"unfetched-{time.time_ns()}"
    carol = stub.actor_id("carol")  # not registered: her actor answers 404
    note = stub.note("carol", f"by carol {marker}", ident=marker)
    # Boosted by somebody nobody here follows: the federated timeline's.
    stub.add_actor("dora")
    code, _ = stub.deliver("dora", xeno.inbox,
                           stub.activity("dora", "Announce", note["id"], ident=f"{marker}-boost"))
    if code not in (200, 202):
        raise AssertionError(f"boost delivery: {code}")
    deadline = time.monotonic() + 30
    boosted = None
    while time.monotonic() < deadline and boosted is None:
        # The federated timeline is where it shows: Home drops a boost
        # whose author cannot be fetched.
        status, public = xeno.api("GET", "/api/v1/timelines/public?limit=80", token)
        for item in (public if status == 200 else []):
            inner = item.get("reblog") or item
            if marker in (inner.get("content") or ""):
                boosted = inner
        if boosted is None:
            time.sleep(0.5)
    if boosted is None:
        raise AssertionError("the boosted post never reached the federated timeline")

    stub.add_actor("carol")  # from now on her actor can be fetched
    asked_before = len([s for s in stub.served if s["path"].startswith("/actors/carol")])
    status, shown = xeno.api("GET", f"/api/v1/statuses/{boosted['id']}", token)
    if status != 200:
        raise AssertionError(f"a post whose author was never fetched answered {status}")
    account_id = (shown.get("account") or {}).get("id", "") if isinstance(shown, dict) else ""
    status, account = xeno.api("GET", f"/api/v1/accounts/{account_id}", token)
    if status != 200:
        raise AssertionError(f"the account of an author never fetched answered {status}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if len([s for s in stub.served if s["path"].startswith("/actors/carol")
                and s.get("status") == 200]) > 0 and \
           len([s for s in stub.served if s["path"].startswith("/actors/carol")]) > asked_before:
            return
        time.sleep(0.5)
    raise AssertionError(f"nobody asked for the actor {carol} after it was shown")


def boost_shows_booster(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A boost by someone followed shows in Home as theirs, the boosted
    post inside it: it used to show as a post of its author, somebody
    not followed, with nothing saying who brought it.  Taking the boost
    back takes it out of Home."""
    stub.add_actor("dave")
    marker = f"boosted-{time.time_ns()}"
    note = stub.note("dave", f"by dave {marker}", ident=marker)
    boost = stub.activity("alice", "Announce", note["id"], ident=f"{marker}-boost")
    code, _ = stub.deliver("alice", xeno.inbox, boost)
    if code not in (200, 202):
        raise AssertionError(f"boost delivery: {code}")

    def shown() -> list:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        return [item for item in (home if status == 200 else [])
                if marker in ((item.get("reblog") or item).get("content") or "")]

    deadline = time.monotonic() + 30
    items = []
    while time.monotonic() < deadline and not items:
        items = shown()
        time.sleep(0.5)
    if not items:
        raise AssertionError("the boost never reached Home")
    alice = stub.actor_id("alice")
    if len(items) != 1 or (items[0].get("account") or {}).get("uri") != alice \
            or not items[0].get("reblog") \
            or (items[0]["reblog"].get("account") or {}).get("uri") != stub.actor_id("dave"):
        raise AssertionError(f"a boost shows as its author's post, not as alice's boost: {items!r}")

    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Undo", boost, ident=f"{marker}-unboost"))
    if code not in (200, 202):
        raise AssertionError(f"undo delivery: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and shown():
        time.sleep(0.5)
    if shown():
        raise AssertionError("a boost taken back is still in Home")


def unfetchable_boost(xeno: Dasyure, stub: PeerStub) -> None:
    """A boost of a Bluesky post bridged by Bridgy names an object at
    bsky.brid.gy/convert/ap/at://..., which we never fetch.  It used to be
    retried for half an hour, two ERR lines a time; now it is let go at
    once with one INFO line."""
    marker = f"bridgy-{time.time_ns()}"
    bridged = f"https://bsky.brid.gy/convert/ap/at://did:plc:{marker}/app.bsky.feed.post/{marker}"
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Announce", bridged, ident=f"{marker}-boost"))
    if code not in (200, 202):
        raise AssertionError(f"boost delivery: {code}")
    deadline = time.monotonic() + 30
    lines: list[str] = []
    while time.monotonic() < deadline:
        lines = [line for line in xeno.log().splitlines() if marker in line]
        # alice is followed: the boost is the user's and is let go there
        # (announce-object-unavailable); one for nobody is let go by the
        # federated user (announce-skipped).
        if any('"announce-skipped"' in line or '"announce-object-unavailable"' in line for line in lines):
            break
        time.sleep(0.5)
    else:
        raise AssertionError("a boost of an unfetchable object left no line saying it was let go")
    time.sleep(3)
    lines = [line for line in xeno.log().splitlines() if marker in line]
    if any('"level":"error"' in line or '"url-rejected"' in line for line in lines):
        raise AssertionError("a boost of an unfetchable object was fetched or logged as an error")


def reply_to_unfetchable(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A reply to a Bluesky post bridged by Bridgy that mentions the user:
    its parent, bsky.brid.gy/convert/ap/at://..., is an id no timeline can
    hold, so there is no counter to change.  That was taken for a failure:
    the reply was retried for hours, dozens of ERR lines a time, and the
    mention was never notified."""
    marker = f"bridgyreply{time.time_ns()}"
    bridged = f"https://bsky.brid.gy/convert/ap/at://did:plc:{marker}/app.bsky.feed.post/{marker}"
    note = stub.note("alice", f"{marker} for you", ident=marker, in_reply_to=bridged)
    note["tag"] = [{"type": "Mention", "href": xeno.actor, "name": f"@{UID}@{xeno.host}"}]
    note["cc"] = [*note["cc"], xeno.actor]
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", note, ident=f"{marker}-create", cc=note["cc"]))
    if code not in (200, 202):
        raise AssertionError(f"reply delivery: {code}")

    def noticed() -> bool:
        status, items = xeno.api("GET", "/api/v1/notifications?limit=40", token)
        return any(i.get("type") == "mention" and marker in (i.get("status") or {}).get("content", "")
                   for i in (items if status == 200 else []))

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not noticed():
        time.sleep(0.5)
    if not noticed():
        raise AssertionError("a mention in a reply to an unfetchable post was not notified")
    lines = [line for line in xeno.log().splitlines() if marker in line]
    if any('"level":"error"' in line for line in lines):
        raise AssertionError("a reply to an unfetchable post was logged as an error")


def undo_unfetchable_boost(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Someone followed undoes a boost of a post bridged by Bridgy: under an id no
    timeline can hold, bsky.brid.gy/convert/ap/at://..., no notification
    was ever kept, so there is none to delete.  That was taken for a
    failure, and the Undo was retried until given up, with an ERR line a
    time."""
    marker = f"bridgyundo{time.time_ns()}"
    bridged = f"https://bsky.brid.gy/convert/ap/at://did:plc:{marker}/app.bsky.feed.post/{marker}"
    stub.add_actor(marker)
    status, found = xeno.api("GET", f"/api/v2/search?q={marker}@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve {marker}: {status} {found!r}")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token, "")
    if status != 200:
        raise AssertionError(f"cannot follow {marker}: {status}")
    boost = stub.activity(marker, "Announce", bridged, ident=f"{marker}-boost")
    code, _ = stub.deliver(marker, f"{xeno.actor}/inbox",
                           stub.activity(marker, "Undo", boost, ident=f"{marker}-undo"))
    if code not in (200, 202):
        raise AssertionError(f"undo delivery: {code}")

    def said(what: str) -> bool:
        return any(marker in line and what in line for line in xeno.log().splitlines())

    deadline = time.monotonic() + 30
    while (time.monotonic() < deadline and not said('"publish-notification-delete"')
           and not said('"notification-id-not-an-entry"')):
        time.sleep(0.5)
    if said('"publish-notification-delete"') or not said('"notification-id-not-an-entry"'):
        raise AssertionError("the Undo of a boost of an unfetchable post was put off, not done")
    # Done: nothing of it waits in the queue.
    deadline = time.monotonic() + 15
    waiting = [""]
    while waiting and time.monotonic() < deadline:
        time.sleep(0.5)
        waiting = subprocess.run(["grep", "-rlF", f"{marker}-undo", str(xeno.data / "spool")],
                                 text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.split()
        waiting = [path for path in waiting if "/terminal/" not in path]
    if waiting:
        raise AssertionError(f"the Undo of a boost of an unfetchable post stayed in the queue: {waiting}")


def feed_accounts(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A feed is an account here (doc/feed-actors.md).  The administrator
    adds it from a page that names it; it is a Service nobody logs into,
    not on the landing page, with the feed's title, description and image
    and the small RSS sign after its name.  What the feed held is not
    posted; a reading posts the newest unseen entries up to the page's
    limit, oldest first, public, with the entry's language, link and
    picture; a long text is cut near word 300.  It keeps 40 posts.  A
    feeds.json of before becomes a feed account its user follows.  Deleted
    on the Users page, it goes with its posts."""
    stamp = time.time_ns()
    feed_path, page_path = f"/feed-{stamp}.xml", f"/page-{stamp}.html"
    feed_url = f"{stub.base}{feed_path}"
    counter = {"n": 0}

    def item(n: int, body: str = "", image: bool = False) -> str:
        return (f"<item><title>Entry {n} {stamp}</title><link>{stub.base}/article/{stamp}/{n}</link>"
                f"<guid>{stamp}-{n}</guid><pubDate>Tue, 08 Dec 2026 10:{n % 60:02d}:00 +0100</pubDate>"
                f"<description>Summary {n} of entry {stamp}.</description>"
                + (f"<content:encoded><![CDATA[<p>{body}</p>]]></content:encoded>" if body else "")
                + (f'<enclosure url="{stub.base}/emoji/pic-{stamp}-{n}.png" type="image/png" length="68"/>'
                   if image else "")
                + "</item>")

    def publish(numbers, extra: dict | None = None) -> None:
        items = "".join(item(n, **(extra or {}).get(n, {})) for n in sorted(numbers, reverse=True))
        stub.raw[feed_path] = (200, "application/rss+xml", (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">'
            f"<channel><title>Smoke Feed {stamp}</title><link>{stub.base}/site</link>"
            f"<description>What the smoke feed says of itself {stamp}</description>"
            f"<language>it-IT</language><image><url>{stub.base}/emoji/logo-{stamp}.png</url>"
            f"<title>logo</title><link>{stub.base}/site</link></image>"
            + items + "</channel></rss>"))

    def admin(page: str, form: dict) -> str:
        code, _, body = http_json(
            "POST", f"{xeno.base}/{UID}/admin/settings/{page}",
            {"Host": xeno.host,
             "Authorization": "Basic " + base64.b64encode(f"{UID}:{xeno.password}".encode()).decode(),
             "Cookie": xeno.guard,
             "Content-Type": "application/x-www-form-urlencoded"},
            urllib.parse.urlencode(form).encode(), timeout=60)
        if code != 200:
            raise AssertionError(f"feeds: {page} {form.get('action')}: {code}")
        return body.decode("utf-8", "replace")

    def feed_uid(url: str) -> str | None:
        for state in (xeno.data / "user").glob("*/feed.json"):
            if json.loads(state.read_text()).get("url") == url:
                return state.parent.name
        return None

    publish([1, 2])
    stub.raw[page_path] = (200, "text/html", (
        f'<html><head><title>site</title><link rel="alternate" type="application/rss+xml" '
        f'href="{feed_path}"></head><body>news</body></html>'))
    answer = admin("feeds", {"action": "add", "url": f"{stub.base}{page_path}"})
    feed = feed_uid(feed_url)
    if "Added as @" not in answer or not feed:
        raise AssertionError(f"feeds: not added from the page that names it: {answer[-400:]}")
    account = json.loads((xeno.data / "user" / feed / "user.json").read_text())
    wanted = {"kind": "feed", "bot": True, "passwd": "", "post_langs": "it",
              "name": f"Smoke Feed {stamp} :xeno_rss:",
              "bio": f"What the smoke feed says of itself {stamp}"}
    got = {key: account.get(key) for key in wanted}
    if got != wanted or not account.get("header", "").endswith("/static/dasyure/feed-header.jpg") \
            or f"/{feed}/s/avatar-" not in account.get("avatar", ""):
        raise AssertionError(f"feeds: the account is not the feed's: {account}")
    if not feed.startswith("smoke_feed_"):
        raise AssertionError(f"feeds: name {feed} is not the slug of the title")
    code, _, body = http_json("GET", f"{xeno.base}/{feed}",
                              {"Host": xeno.host, "Accept": "application/activity+json"})
    if code != 200 or json.loads(body).get("type") != "Service":
        raise AssertionError(f"feeds: the actor is not a Service: {code}")
    code, _, body = http_json("GET", f"{xeno.base}/", {"Host": xeno.host, "Accept": "text/html"})
    if f"/{feed}\"" in body.decode("utf-8", "replace"):
        raise AssertionError("feeds: the feed account is on the landing page")
    code, _, _ = http_json(
        "GET", f"{xeno.base}/{feed}/admin/settings/profile",
        {"Host": xeno.host, "Cookie": xeno.guard,
         "Authorization": "Basic " + base64.b64encode(f"{feed}:".encode()).decode()})
    if code == 200:
        raise AssertionError("feeds: somebody logged into the feed account")

    status, found = xeno.api("GET", f"/api/v1/accounts/lookup?acct={feed}", token)
    if status != 200:
        raise AssertionError(f"feeds: lookup {feed}: {status}")
    #  Followed from the Feeds page, by the administrator reading it.
    def following() -> bool:
        status, rel = xeno.api("GET", f"/api/v1/accounts/relationships?id={found['id']}", token)
        return status == 200 and bool(rel) and bool(rel[0].get("following"))

    def feed_row(page: str) -> str:
        at = page.find(f'name="uid" value="{feed}"')
        return page[max(0, at - 300):at] if at >= 0 else ""

    code, _, body = http_json(
        "GET", f"{xeno.base}/{UID}/admin/settings/feeds",
        {"Host": xeno.host, "Cookie": xeno.guard,
         "Authorization": "Basic " + base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()})
    if code != 200 or 'value="follow"' not in feed_row(body.decode("utf-8", "replace")):
        raise AssertionError(f"feeds: the Feeds page offers no Follow for {feed}: {code}")
    answer = admin("feeds", {"action": "follow", "uid": feed})
    if f"Following @{feed}" not in answer or 'value="unfollow"' not in feed_row(answer):
        raise AssertionError(f"feeds: follow from the Feeds page: {answer[-400:]}")
    if not following():
        raise AssertionError("feeds: followed from the Feeds page, not following")

    def posts() -> dict:
        status, items = xeno.api("GET", "/api/v1/timelines/home?limit=40", token)
        return {re.search(r"Entry (\d+) " + str(stamp), item.get("content", "")).group(1): item
                for item in (items if status == 200 else [])
                if (item.get("account") or {}).get("acct", "").split("@")[0] == feed
                and re.search(r"Entry (\d+) " + str(stamp), item.get("content", ""))}

    def read_until(count: int) -> dict:
        admin("feeds", {"action": "read"})
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and len(posts()) < count:
            time.sleep(1)
        return posts()

    long_text = " ".join(f"word{i}." if i % 20 == 19 else f"word{i}" for i in range(600))
    admin("feeds", {"action": "settings", "minutes": "240", "entries": "2"})
    publish([1, 2, 3, 4, 5], {5: {"body": long_text}, 4: {"image": True}})
    got = read_until(2)
    if set(got) != {"4", "5"}:
        raise AssertionError(f"feeds: a reading of 3 new with a limit of 2 posted {sorted(got)}, wanted 4 and 5")
    five, four = got["5"], got["4"]
    for post in (five, four):
        if post.get("visibility") != "public" or post.get("language") != "it" \
                or not post["account"].get("bot"):
            raise AssertionError(f"feeds: post not public/it/bot: {post.get('visibility')} {post.get('language')}")
    #  Public so a reader can boost it (owner, 2026-12-26).
    status, boosted = xeno.api("POST", f"/api/v1/statuses/{four['id']}/reblog", token)
    if status != 200 or not (boosted or {}).get("reblogged", (boosted or {}).get("reblog") is not None):
        raise AssertionError(f"feeds: a feed post cannot be boosted: {status} {str(boosted)[:300]}")
    #  The article is the object's url, what other servers link to.
    stored = json.loads((xeno.data / "object" / (hashlib.md5(four["uri"].encode()).hexdigest() + ".json")).read_text())
    if stored.get("url") != f"{stub.base}/article/{stamp}/4" or len(four.get("media_attachments") or []) != 1:
        raise AssertionError(f"feeds: entry 4 lacks its link or picture: {stored.get('url')} {four.get('media_attachments')}")
    if four.get("created_at", "")[:16] != "2026-12-08T09:04":
        raise AssertionError(f"feeds: entry 4 is not dated as the feed says: {four.get('created_at')}")
    text = re.sub(r"<[^>]+>", " ", five.get("content", ""))
    words = len(re.findall(r"word\d+", text))
    #  Word 300 is "word299.", a full stop: the cut is right there.
    if words != 300 or "word299." not in text:
        raise AssertionError(f"feeds: a 600-word text was not cut at the stop of word 300: {words} words")
    if f"{stub.base}/article/{stamp}/5" not in five.get("content", ""):
        raise AssertionError("feeds: the article link does not close the post")
    if json.loads((xeno.data / "user" / feed / "feed.json").read_text())["posted"][0]["id"] != four["uri"]:
        raise AssertionError("feeds: not posted oldest first")

    #  40 kept: 20 and 20 more make 42, the two oldest go.
    admin("feeds", {"action": "settings", "minutes": "240", "entries": "20"})
    publish(range(1, 26))
    read_until(22)
    publish(range(1, 46))
    admin("feeds", {"action": "read"})
    state_file = xeno.data / "user" / feed / "feed.json"
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and len(json.loads(state_file.read_text())["posted"]) != 40:
        time.sleep(1)
    kept = json.loads(state_file.read_text())["posted"]
    if len(kept) != 40:
        raise AssertionError(f"feeds: {len(kept)} posts kept, wanted 40")
    first = xeno.data / "object" / (hashlib.md5(four["uri"].encode()).hexdigest() + ".json")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and first.exists():
        time.sleep(1)
    if first.exists():
        raise AssertionError("feeds: the oldest post was not deleted past 40")
    pictures = list((xeno.data / "user" / feed / "static").glob("media-*"))
    if pictures:
        raise AssertionError(f"feeds: the picture of a removed post stayed: {pictures}")

    #  Its posts reach Home without the inbox, so nothing hears from it:
    #  the graph repair is not to take it for a server that forgot the
    #  follow (owner, 2026-12-30).
    actor = f"{xeno.actor.rsplit('/', 1)[0]}/{feed}"
    records = xeno.data / "user" / UID / "graph-repair"
    name = hashlib.md5(actor.encode()).hexdigest()
    (records / "heard").mkdir(parents=True, exist_ok=True)
    (records / "heard" / name).write_text(f"{actor}\n")
    #  Before every entry of the feed, and more than 14 days ago.
    long_ago = datetime(2026, 12, 1, tzinfo=timezone.utc).timestamp()
    os.utime(records / "heard" / name, (long_ago, long_ago))
    runs = xeno.log().count("follow-graph-checked")
    (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
    (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline and xeno.log().count("follow-graph-checked") == runs:
        time.sleep(1)
    if xeno.log().count("follow-graph-checked") == runs:
        raise AssertionError("feeds: the graph repair did not run")
    if (records / "tried" / name).exists():
        raise AssertionError("feeds: the graph repair sent a followed feed account the Follow again")

    #  Unfollowed from the Feeds page too.
    answer = admin("feeds", {"action": "unfollow", "uid": feed})
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline and following():
        time.sleep(1)
    if f"No longer following @{feed}" not in answer or following():
        raise AssertionError(f"feeds: unfollow from the Feeds page: {answer[-400:]}")
    #  And followed again: the deletion below is checked on a follower's Home.
    answer = admin("feeds", {"action": "follow", "uid": feed})
    if f"Following @{feed}" not in answer or not following():
        raise AssertionError(f"feeds: follow again from the Feeds page: {answer[-400:]}")

    #  A feeds.json of before: a feed account its user follows.
    old_path = f"/old-{stamp}.xml"
    stub.raw[old_path] = (200, "application/atom+xml", (
        '<?xml version="1.0" encoding="utf-8"?><feed xmlns="http://www.w3.org/2005/Atom">'
        f"<title>Old Feed {stamp}</title><subtitle>old</subtitle>"
        f'<link href="{stub.base}/old"/><entry><title>Old 1</title><id>old-{stamp}-1</id>'
        f'<link href="{stub.base}/old/1"/><summary>old one</summary>'
        "<updated>2026-12-01T00:00:00Z</updated></entry></feed>"))
    legacy = xeno.data / "user" / "dasyure" / "feeds.json"
    legacy.write_text(json.dumps({"schema": 1, "feeds": [
        {"id": "x", "url": f"{stub.base}{old_path}", "nsfw": True, "seen": []}]}))
    admin("feeds", {"action": "read"})
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and legacy.exists():
        time.sleep(1)
    old = feed_uid(f"{stub.base}{old_path}")
    if legacy.exists() or not old:
        raise AssertionError("feeds: a feeds.json of before did not become a feed account")
    if not json.loads((xeno.data / "user" / old / "feed.json").read_text()).get("nsfw"):
        raise AssertionError("feeds: the NSFW flag of before was lost")
    deadline = time.monotonic() + 30
    following = xeno.data / "user" / "dasyure" / "following"
    while time.monotonic() < deadline and not any(
            f"/{old}" in p.read_text(errors="replace") for p in following.glob("*")):
        time.sleep(1)
    if not any(f"/{old}" in p.read_text(errors="replace") for p in following.glob("*")):
        raise AssertionError("feeds: the user of a feeds.json of before does not follow its feed account")

    #  Deleted on the Users page: hidden at once, its posts deleted; the
    #  readings that follow let its followers go, then remove it.
    for uid in (feed, old):
        answer = admin("users", {"action": "delete", "uid": uid, "confirm": uid})
        if "is gone" not in answer:
            raise AssertionError(f"feeds: deleting {uid}: {answer[-300:]}")
    for page in ("users", "feeds"):
        code, _, body = http_json(
            "GET", f"{xeno.base}/{UID}/admin/settings/{page}",
            {"Host": xeno.host, "Cookie": xeno.guard,
             "Authorization": "Basic " + base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()})
        if code != 200 or feed in body.decode("utf-8", "replace"):
            raise AssertionError(f"feeds: a deleted feed account is still on the {page} page ({code})")
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and posts():
        time.sleep(1)
    if posts():
        raise AssertionError("feeds: the posts of a deleted feed account stayed in Home")
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline and any((xeno.data / "user" / uid).exists() for uid in (feed, old)):
        admin("feeds", {"action": "read"})
        time.sleep(3)
    if any((xeno.data / "user" / uid).exists() for uid in (feed, old)):
        raise AssertionError("feeds: a deleted feed account was not removed by the readings after it")
    if any(f"/{old}" in p.read_text(errors="replace") for p in following.glob("*")):
        raise AssertionError("feeds: a local follower still follows a removed feed account")


def consistency_removes_own_deleted(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A notification about a post of this instance that is no longer
    stored -- the purge took it -- holds the post's text: the consistency
    run removes it at once, and asks nobody for the post, least of all
    this very server, which answers 404."""
    marker = f"owngone{time.time_ns()}"
    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"soon purged {marker}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"own post: {status}")
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Like", mine["uri"], ident=f"{marker}-like"))
    if code not in (200, 202):
        raise AssertionError(f"like delivery: {code}")

    def notified() -> bool:
        status, listed = xeno.api("GET", "/api/v1/notifications?limit=80", token)
        return any(marker in ((item.get("status") or {}).get("content") or "")
                   for item in (listed if status == 200 else []))

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not notified():
        time.sleep(0.5)
    if not notified():
        raise AssertionError("the like never became a notification")

    # What the purge leaves: the post's object gone, the notification not.
    obj = xeno.data / "object" / (hashlib.md5(mine["uri"].encode()).hexdigest() + ".json")
    if not obj.exists():
        raise AssertionError(f"the own post is not stored where expected: {obj}")
    obj.unlink()
    (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
    (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))

    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and notified():
        time.sleep(1)
    if notified():
        raise AssertionError("a notification about a purged own post was kept")
    held = subprocess.run(["grep", "-rl", marker, str(xeno.data / "user" / UID / "maildir-v1" / "notifications")],
                          text=True, stdout=subprocess.PIPE).stdout.split()
    if held:
        raise AssertionError(f"the purged post's text is still on disk in notifications: {held}")
    asked = [line for line in xeno.log().splitlines()
             if mine["uri"] in line and ("object-fetch-status" in line or "object_request" in line)]
    if asked:
        raise AssertionError(f"the purged own post was asked for again: {asked[:2]}")


def consistency_removes_broken(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The six-hourly consistency run: an entry of the federated timeline
    whose post is no longer stored, and was first seen broken more than
    three days ago, is removed -- what the API shows has to open.  So is
    the notification of the post's mention: it was asked for again every
    six hours for ever."""
    marker = f"consistency-{time.time_ns()}"
    note = stub.note("alice", f"soon broken {marker}", ident=marker)
    note["tag"] = [{"type": "Mention", "href": xeno.actor}]
    note["to"] = [PUBLIC, xeno.actor]
    code, _ = stub.deliver("alice", xeno.inbox,
                           stub.activity("alice", "Create", note, ident=f"{marker}-create",
                                         to=[PUBLIC, xeno.actor]))
    if code not in (200, 202):
        raise AssertionError(f"note delivery: {code}")

    # A note from somebody followed, naming the user: it is the user's,
    # in Home (doc/federated-user.md), not in the federated timeline.
    def in_federated() -> bool:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        return any(marker in (item.get("content") or "") for item in (home if status == 200 else []))

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not in_federated():
        time.sleep(0.5)
    if not in_federated():
        raise AssertionError("the note never reached Home")

    def notification_id() -> str:
        status, listed = xeno.api("GET", "/api/v1/notifications?limit=80", token)
        for item in listed if status == 200 else []:
            if marker in ((item.get("status") or {}).get("content") or ""):
                return item["id"]
        return ""

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not notification_id():
        time.sleep(0.5)
    mention = notification_id()
    if not mention:
        raise AssertionError("the note's mention never became a notification")

    # Broken for four days already, and a run is due.
    obj = xeno.data / "object" / (hashlib.md5(note["id"].encode()).hexdigest() + ".json")
    obj.unlink()
    root = xeno.data / "consistency"
    (root / f"{UID}-home").mkdir(parents=True, exist_ok=True)
    (root / f"{UID}-home" / hashlib.md5(note["id"].encode()).hexdigest()).write_text(
        str(int(time.time()) - 4 * 24 * 3600))
    (root / f"{UID}-notifications").mkdir(parents=True, exist_ok=True)
    (root / f"{UID}-notifications" / hashlib.md5(mention.encode()).hexdigest()).write_text(
        str(int(time.time()) - 4 * 24 * 3600))
    (root / "last-run").write_text(str(int(time.time()) - 7 * 3600))

    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and in_federated():
        time.sleep(1)
    if in_federated():
        raise AssertionError("an entry broken for days was not removed from Home")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and notification_id():
        time.sleep(1)
    if notification_id():
        # A run that began between the two marks above found the
        # notification without its old one and started its own count,
        # and asked the post again, which the stub gave back: broken once
        # more, the next run reads the old mark.  Then it must go.
        obj.unlink(missing_ok=True)
        (root / f"{UID}-notifications" / hashlib.md5(mention.encode()).hexdigest()).write_text(
            str(int(time.time()) - 4 * 24 * 3600))
        (root / "last-run").write_text(str(int(time.time()) - 7 * 3600))
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline and notification_id():
            time.sleep(1)
    if notification_id():
        raise AssertionError("a notification whose post was broken for days was not removed")
    if '"broken-three-days"' not in xeno.log():
        raise AssertionError("the removal left no line in the log")


def groups_page(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The Groups settings page: a followed Lemmy-style community is
    listed with what it allows, and its Unsubscribe button leaves it."""
    page = f"{xeno.base}/{UID}/admin/settings/groups"
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    ui = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard}
    group = stub.add_actor("economia")
    stub.actors["economia"]["type"] = "Group"
    stub.actors["economia"]["postingRestrictedToMods"] = False

    def follow(address: str) -> str:
        form = f"group={urllib.parse.quote(address, safe='')}".encode()
        status, _, answer = http_json("POST", f"{page}/follow",
                                      {**ui, "Content-Type": "application/x-www-form-urlencoded"}, form)
        if status != 200:
            raise AssertionError(f"follow {address}: {status}")
        return answer.decode("utf-8", "replace")

    if "is not a group" not in follow(f"@alice@{stub.authority}"):
        raise AssertionError("a person was followed from the Groups page")
    if "Follow sent" not in follow(f"!economia@{stub.authority}"):
        raise AssertionError("the group follow was not sent from the Groups page")

    def html() -> str:
        status, _, body = http_json("GET", page, {**ui, "Accept": "text/html"})
        if status != 200:
            raise AssertionError(f"groups page: {status}")
        return body.decode("utf-8", "replace")

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and group not in html():
        time.sleep(0.5)
    body = html()
    if group not in body or "Can post" not in body or "Unsubscribe" not in body:
        raise AssertionError("the followed group is not on the page with what it allows")

    form = f"actor={urllib.parse.quote(group, safe='')}".encode()
    status, _, answer = http_json("POST", f"{page}/unfollow",
                                  {**ui, "Content-Type": "application/x-www-form-urlencoded"}, form)
    if status != 303:
        raise AssertionError(f"unsubscribe: {status} {answer[:200]!r}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and group in html():
        time.sleep(0.5)
    if group in html():
        raise AssertionError("the group is still listed after Unsubscribe")


def outbox_on_follow(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Following a person brings their last four posts from their outbox
    to Home.  Three of them are links, as some servers list them, and are
    fetched together; the fourth is embedded."""
    name = f"writer{time.time_ns()}"
    stub.add_actor(name)
    markers = [f"{name}-post{n}" for n in range(4)]
    items: list = []
    for n, marker in enumerate(markers):
        note = stub.note(name, f"from the outbox {marker}", ident=marker)
        create = stub.activity(name, "Create", note, ident=f"{marker}-create")
        if n < 3:
            stub.add_object(create)
            items.append(create["id"])
        else:
            items.append(create)
    stub.outboxes[name] = items
    status, found = xeno.api("GET", f"/api/v2/search?q={name}@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve {name}: {status} {found!r}")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token)
    if status != 200:
        raise AssertionError(f"follow {name}: {status}")

    def missing() -> list[str]:
        status, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        text = json.dumps(home) if status == 200 else ""
        return [marker for marker in markers if marker not in text]
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and missing():
        time.sleep(0.5)
    if missing():
        raise AssertionError(f"posts of the outbox never reached Home: {missing()}")


def unanswered_follow(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A Follow nobody answers for three days puts a row "unanswered
    follow" on the user's table: what that account sends the user waits
    in the tarpit folder."""
    stub.add_actor("ghost")
    stub.silent_follow.add("ghost")
    status, found = xeno.api("GET", f"/api/v2/search?q=ghost@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve ghost: {status} {found!r}")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token)
    if status != 200:
        raise AssertionError(f"follow ghost: {status}")
    following = xeno.data / "user" / UID / "following"
    ghost = stub.actor_id("ghost")

    def follow_file():
        for f in following.glob("*.json"):
            if not f.name.endswith("_a.json"):
                try:
                    item = json.loads(f.read_text())
                except ValueError:
                    continue
                if item.get("type") == "Follow" and item.get("object") == ghost:
                    return f
        return None

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and follow_file() is None:
        time.sleep(0.5)
    sent = follow_file()
    if sent is None:
        raise AssertionError("the Follow to ghost was not written")
    old = time.time() - 4 * 24 * 3600
    os.utime(sent, (old, old))
    (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
    (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))

    row = xeno.data / "user" / UID / "policy" / (hashlib.md5(ghost.encode()).hexdigest() + ".json")

    def row_reason() -> str:
        try:
            item = json.loads(row.read_text())
            return flag_of(item) + "/" + item.get("origin", "")
        except (OSError, ValueError):
            return ""

    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and row_reason() != "Chill/unanswered-follow":
        time.sleep(1)
    if row_reason() != "Chill/unanswered-follow":
        raise AssertionError(f"ghost, silent for three days, got no Chill row: {row_reason()}")
    if '"follow-unanswered-three-days"' not in xeno.log():
        raise AssertionError("the tarpit left no line in the log")

    # A row on a sender is the reader's own, so it holds for what comes
    # to that reader: written to the user, mentioning them.
    tag = f"tarpit-{time.time_ns()}"
    note = stub.note("ghost", f"held back {tag}", ident=tag)
    note["to"] = [xeno.actor]
    note["cc"] = []
    note["tag"] = [{"type": "Mention", "href": xeno.actor}]
    code, _ = stub.deliver("ghost", f"{xeno.actor}/inbox",
                           stub.activity("ghost", "Create", note, ident=f"{tag}-create", to=[xeno.actor], cc=[]))
    if code not in (200, 202):
        raise AssertionError(f"ghost delivery: {code}")
    deadline = time.monotonic() + 30
    held = []
    while time.monotonic() < deadline and not held:
        held = []
        held = spool_files_with(xeno, "tarpit", tag)
        time.sleep(0.5)
    if not held:
        raise AssertionError("what ghost sent did not wait in the tarpit")
    os.utime(sent, None)


def unanswered_follow_by_hand(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The person decides about their own flags.  A row they removed does
    not come back for the same Follow; a new Follow counts anew.  Nobody
    follows themselves: such a Follow is refused, one already stored goes
    away with its row, and an old account that moves here leaves none."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    form = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
            "Accept": "text/html", "Content-Type": "application/x-www-form-urlencoded"}
    user = xeno.data / "user" / UID
    wrong: list[str] = []

    def digest(actor: str) -> str:
        return hashlib.md5(actor.encode()).hexdigest()

    def follow_of(actor: str) -> Path:
        return user / "following" / f"{digest(actor)}.json"

    def row_of(actor: str) -> Path:
        return user / "policy" / f"{digest(actor)}.json"

    def account(actor: str, name: str) -> str:
        status, found = xeno.api("GET", "/api/v2/search?" + urllib.parse.urlencode(
            {"q": name, "type": "accounts", "resolve": "true"}), token)
        for item in found.get("accounts", []) if status == 200 else []:
            if actor in (item.get("uri"), item.get("url")) or digest(actor) == item["id"]:
                return item["id"]
        raise AssertionError(f"cannot resolve {name}: {status} {found!r}")

    def act(ident: str, verb: str) -> int:
        return xeno.api("POST", f"/api/v1/accounts/{ident}/{verb}", token)[0]

    def aged(actor: str) -> None:
        old = time.time() - 4 * 24 * 3600
        os.utime(follow_of(actor), (old, old))

    def wait(what: str, done, seconds: int = 30) -> None:
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline and not done():
            time.sleep(0.5)
        if not done():
            raise AssertionError(what)

    def checked() -> int:
        return xeno.log().count('"unanswered-follows-checked"')

    def run_check() -> None:
        before = checked()
        (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
        (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))
        wait("the unanswered follows were not checked", lambda: checked() > before, 90)

    # Two people who never answer; one row goes from the page, the other
    # with an unmute.
    silent = {name: stub.actor_id(name) for name in ("mute1", "mute2")}
    ids = {}
    for name, actor in silent.items():
        stub.add_actor(name)
        stub.silent_follow.add(name)
        ids[name] = account(actor, f"{name}@{stub.authority}")
        if act(ids[name], "follow") != 200:
            raise AssertionError(f"follow {name}")
        wait(f"the Follow to {name} was not written", follow_of(actor).exists)
        aged(actor)

    # A Follow of oneself, as an old client could send it.
    status = act(ACCOUNT["id"], "follow")
    if status != 404 or follow_of(xeno.actor).exists():
        wrong.append(f"a follow of oneself was taken: {status}")
    follow_of(xeno.actor).write_text(json.dumps(
        {"id": f"{xeno.actor}/d/1/Follow", "type": "Follow", "actor": xeno.actor, "object": xeno.actor}))
    (user / "following" / f"{digest(xeno.actor)}_a.json").write_text(json.dumps(
        {"id": xeno.actor, "type": "Person"}))
    aged(xeno.actor)
    policy_row(xeno, xeno.actor, {"flag": "Chill", "origin": "unanswered-follow"})

    run_check()
    for name, actor in silent.items():
        if not row_of(actor).exists():
            raise AssertionError(f"{name}, silent for days, got no row")
    left = [str(f.name) for f in (row_of(xeno.actor), *(user / "following").glob(f"{digest(xeno.actor)}*"))
            if f.exists()]
    if left:
        wrong.append(f"the follow of oneself, or its row, is still there: {left}")

    status, _, _ = http_json("POST", f"{xeno.base}/{UID}/admin/settings/remote-users", form,
                             urllib.parse.urlencode({"action": "remove", "target": silent["mute1"]}).encode())
    if status != 200 or act(ids["mute2"], "unmute") != 200:
        raise AssertionError(f"removing the rows: {status}")
    if any(row_of(actor).exists() for actor in silent.values()):
        raise AssertionError("a row removed by hand is still there")
    run_check()
    back = [name for name, actor in silent.items() if row_of(actor).exists()]
    if back:
        wrong.append(f"a row removed by hand came back for the same Follow: {back}")

    # Followed again: a new Follow, a new wait.
    first = json.loads(follow_of(silent["mute1"]).read_text())["id"]
    for verb in ("unfollow", "follow"):
        if act(ids["mute1"], verb) != 200:
            raise AssertionError(f"{verb} mute1")
    wait("the new Follow was not written", follow_of(silent["mute1"]).exists)
    if json.loads(follow_of(silent["mute1"]).read_text())["id"] == first:
        raise AssertionError("the new Follow has the id of the old one")
    aged(silent["mute1"])
    row_of(silent["mute1"]).unlink(missing_ok=True)
    run_check()
    if not row_of(silent["mute1"]).exists():
        wrong.append("a new Follow left unanswered got no row")

    # The user's own old account, followed from here, moves here.
    stub.add_actor("nomad")
    nomad = stub.actor_id("nomad")
    if act(account(nomad, f"nomad@{stub.authority}"), "follow") != 200:
        raise AssertionError("follow nomad")
    wait("nomad never accepted",
         lambda: follow_of(nomad).exists() and json.loads(follow_of(nomad).read_text()).get("type") == "Accept")
    own = xeno.data / "object" / f"{digest(xeno.actor)}.json"
    before = own.read_text() if own.exists() else None
    own.write_text(json.dumps({**json.loads(before or "{}"), "id": xeno.actor, "type": "Person",
                               "alsoKnownAs": [nomad]}))
    code, _ = stub.deliver("nomad", f"{xeno.actor}/inbox",
                           stub.activity("nomad", "Move", nomad, ident=f"nomad-move-{time.time_ns()}",
                                         to=[xeno.actor], cc=[]) | {"target": xeno.actor})
    if code not in (200, 202):
        raise AssertionError(f"the Move: {code}")
    wait("the old account is still followed after its Move", lambda: not follow_of(nomad).exists())
    if follow_of(xeno.actor).exists():
        wrong.append("an old account that moved here left a follow of oneself")
    if before is None:
        own.unlink(missing_ok=True)
    else:
        own.write_text(before)

    if wrong:
        raise AssertionError("; ".join(wrong))


def pending_unfollow(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """An unfollow before the Accept undoes the Follow that was sent, to
    the account; the Undo had the account itself as object."""
    stub.add_actor("shy")
    stub.silent_follow.add("shy")
    shy = stub.actor_id("shy")
    status, found = xeno.api("GET", f"/api/v2/search?q=shy@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve shy: {status} {found!r}")
    account = found["accounts"][0]["id"]
    status, _ = xeno.api("POST", f"/api/v1/accounts/{account}/follow", token)
    if status != 200:
        raise AssertionError(f"follow shy: {status}")
    follows: list = []
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not follows:
        time.sleep(0.5)
        follows = [item["activity"] for item in stub.received("Follow", actor=xeno.actor)
                   if item["activity"].get("object") == shy]
    if not follows:
        raise AssertionError("the Follow to shy never arrived")
    follow_id = follows[-1].get("id")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{account}/unfollow", token)
    if status != 200:
        raise AssertionError(f"unfollow shy: {status}")

    def undone() -> list:
        found = []
        for item in stub.received("Undo", actor=xeno.actor):
            obj = item["activity"].get("object")
            if obj == shy or obj == follow_id or (isinstance(obj, dict) and obj.get("id") == follow_id) \
                    or (isinstance(obj, dict) and obj.get("object") == shy):
                found.append(item["activity"])
        return found

    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not undone():
        time.sleep(0.5)
    if not undone():
        raise AssertionError("no Undo of the pending follow reached shy")
    undo = undone()[-1]
    obj = undo.get("object")
    if not (isinstance(obj, dict) and obj.get("type") == "Follow" and obj.get("id") == follow_id
            and obj.get("object") == shy):
        raise AssertionError(f"the Undo of a pending follow is not of the Follow: {obj!r}")
    to = undo.get("to")
    if shy not in (to if isinstance(to, list) else [to]):
        raise AssertionError(f"the Undo of a pending follow is not addressed to the account: {to!r}")


def rotated_key(xeno: Dasyure, stub: PeerStub) -> None:
    """A peer that rotated its key is believed after one fresh read of
    its actor; a key the actor does not publish is still refused."""
    stub.add_actor("rotor")

    def send(label: str) -> int:
        tag = f"{label}-{time.time_ns()}"
        note = stub.note("rotor", f"key {tag}", ident=tag)
        note["to"] = [xeno.actor]
        note["cc"] = []
        note["tag"] = [{"type": "Mention", "href": xeno.actor}]
        code, _ = stub.deliver("rotor", f"{xeno.actor}/inbox",
                               stub.activity("rotor", "Create", note, ident=f"{tag}-create",
                                             to=[xeno.actor], cc=[]))
        return code

    code = send("first")
    if code not in (200, 202):
        raise AssertionError(f"rotor's first delivery: {code}")
    stub.rotate_key("rotor")
    code = send("rotated")
    if code not in (200, 202):
        raise AssertionError(f"a delivery signed with the rotated key was refused: {code}")
    if '"key-refetch"' not in xeno.log():
        raise AssertionError("the fresh read of the rotated key left no line in the log")
    reads = sum(1 for item in stub.served if str(item.get("path", "")).endswith("/actors/rotor"))
    stub.rotate_key("rotor", publish=False)
    code = send("forged")
    if code != 401:
        raise AssertionError(f"a key the actor does not publish was accepted: {code}")
    again = sum(1 for item in stub.served if str(item.get("path", "")).endswith("/actors/rotor"))
    if again - reads > 1:
        raise AssertionError(f"a bad signature read the actor {again - reads} times, not once")


def spool_files_with(xeno: Dasyure, state: str, tag: str) -> list:
    """The payloads in one spool folder that carry tag, cleaned or raw."""
    found = []
    for f in (xeno.data / "spool").glob(f"*/{state}/**/*.json"):
        try:
            text = f.read_text()
            raw = json.loads(text).get("raw", {}).get("body_base64", "")
        except (ValueError, FileNotFoundError):  # moved on meanwhile
            continue
        if tag in text or tag in base64.b64decode(raw).decode("utf-8", "replace"):
            found.append(f)
    return found


def flag_of(item: dict | None) -> str:
    """The flag of a row, one of the five (doc/flags-five-levels.md)."""
    return (item or {}).get("flag", "")


def policy_row(xeno: Dasyure, actor: str, row: dict) -> None:
    """A row of the user's remote policy table, written as the page will."""
    table = xeno.data / "user" / UID / "policy"
    table.mkdir(parents=True, exist_ok=True)
    item = {"schema": 1, "target": actor, "origin": "hand", "resurrected": False,
            "created": int(time.time()), "changed": int(time.time())}
    item.update(row)
    (table / (hashlib.md5(actor.encode()).hexdigest() + ".json")).write_text(json.dumps(item))


def policy_pages(xeno: Dasyure, stub: PeerStub) -> None:
    """The two pages of rules, used as a person uses them.  Flag opens the
    reader's page with the account filled in; a row is added with one of
    the five flags (doc/flags-five-levels.md), Direct when none is
    chosen, changed and removed by hand, and nobody sees or sets numbers
    there.  A row of before reads as the nearest of the five.  Limit opens
    the instance page with the host filled in.  The Flags page shows the
    five, to read.  Another account cannot open the instance page nor
    the flags."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    admin = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
             "Accept": "text/html"}

    def page(path: str, headers: dict = admin, uid: str = UID) -> tuple[int, str]:
        status, _, body = http_json("GET", f"{xeno.base}/{uid}/admin/settings/{path}", headers)
        return status, body.decode("utf-8", "replace")

    def send(path: str, fields: dict, headers: dict = admin, uid: str = UID) -> tuple[int, str]:
        status, _, body = http_json(
            "POST", f"{xeno.base}/{uid}/admin/settings/{path}",
            {**headers, "Content-Type": "application/x-www-form-urlencoded"},
            urllib.parse.urlencode(fields).encode())
        return status, body.decode("utf-8", "replace")

    def row(table: Path, target: str) -> dict | None:
        try:
            return json.loads((table / (hashlib.md5(target.encode()).hexdigest() + ".json")).read_text())
        except (OSError, ValueError):
            return None

    five = ("Direct", "Fast", "Chill", "Slow", "None")
    users = xeno.data / "user" / UID / "policy"
    instances = xeno.data / "policy"
    stub.add_actor("flagged")
    flagged = stub.actor_id("flagged")

    status, text = page(f"remote-users?account={urllib.parse.quote(flagged, safe='')}")
    if status != 200 or f'value="{flagged}"' not in text or "Flag remote users" not in text:
        raise AssertionError(f"Flag does not open the page with the account: {status}")
    if "<th>Latency</th>" in text or 'name="latency"' in text:
        raise AssertionError("the user page shows numbers")
    menu = re.search(r'<select name="flag">(.*?)</select>', text)
    if not menu or re.findall(r'<option value="([^"]*)"', menu.group(1)) != list(five) \
            or '<option value="Direct" selected>' not in menu.group(1):
        raise AssertionError(f"the menu is not the five, Direct first: {menu and menu.group(1)!r}")

    status, text = send("remote-users", {"action": "add", "target": flagged})
    item = row(users, flagged)
    if status != 200 or flag_of(item) != "Direct" or item.get("origin") != "hand" or "reason" in item:
        raise AssertionError(f"a row added without a flag is not Direct: {status} {item!r}")
    if f'data-target="{flagged}"' not in text:
        raise AssertionError("the added row is not listed")
    if f'<a href="{flagged}" target="_blank" rel="noopener noreferrer"' not in text:
        raise AssertionError("the flagged account is not a link to it in a new tab")
    policy_row(xeno, "https://names.example/users/somebody", {"flag": "Slow"})
    _, text = page("remote-users")
    if ">somebody@names.example</a>" not in text:
        raise AssertionError("a flagged account is not shown as name@server")
    send("remote-users", {"action": "remove", "target": "https://names.example/users/somebody"})
    for name in five:
        status, _ = send("remote-users", {"action": "change", "target": flagged, "flag": name})
        if status != 200 or flag_of(row(users, flagged)) != name:
            raise AssertionError(f"a row changed to {name}: {status} {row(users, flagged)!r}")
    status, _ = send("remote-users", {"action": "change", "target": flagged, "flag": "Trolling"})
    if flag_of(row(users, flagged)) != "None":
        raise AssertionError("a flag outside the five was taken")
    status, _ = send("remote-users", {"action": "remove", "target": flagged})
    if status != 200 or row(users, flagged) is not None:
        raise AssertionError(f"a row removed by hand is still there: {status}")

    # A row of before reads as the nearest of the five.
    stub.add_actor("boosty")
    boosty = stub.actor_id("boosty")
    policy_row(xeno, boosty, {"reason": "limited"})
    status, text = page("remote-users")
    shown = re.search(r'data-target="' + re.escape(boosty) + r'".*?<option value="(\w+)" selected>', text, re.S)
    if status != 200 or not shown or shown.group(1) != "Slow":
        raise AssertionError(f"an old limited row does not show as Slow: {status}")
    send("remote-users", {"action": "remove", "target": boosty})

    status, text = page("remote-instances?host=limited.example")
    if status != 200 or 'value="limited.example"' not in text:
        raise AssertionError(f"Limit does not open the instance page with the host: {status}")
    if "Flag remote instances" not in text or 'name="latency"' in text \
            or '<option value="Chill">Chill</option>' not in text:
        raise AssertionError("the instance page is not the flag page with the five")
    status, text = send("remote-instances", {"action": "add", "target": "Limited.Example.", "flag": "Chill",
                                             "latency": "1", "maximum": "5"})
    item = row(instances, "limited.example")
    if status != 200 or flag_of(item) != "Chill" or "maximum" in item:
        raise AssertionError(f"an instance flagged, numbers ignored: {status} {item!r}")
    if '<a href="https://limited.example/" target="_blank" rel="noopener noreferrer">limited.example</a>' not in text:
        raise AssertionError("the flagged instance is not a link to it in a new tab")
    status, _ = send("remote-instances", {"action": "remove", "target": "limited.example"})
    if row(instances, "limited.example") is not None:
        raise AssertionError("an instance row removed by hand is still there")

    # A flag set by hand, told to whoever it falls on.  A flagged account
    # gets a direct message from the user who flagged it, a block too.
    stub.add_actor("told")
    told = stub.actor_id("told")

    def notices(word: str) -> list:
        return [r for r in stub.received("Create", actor=xeno.actor)
                if r["activity"].get("to") == [told]
                and word in json.dumps(r["activity"].get("object", {}))]

    status, text = send("remote-users", {"action": "add", "target": told, "flag": "Slow", "notify": "1"})
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline and not notices('flagged your account as &quot;Slow&quot;'):
        time.sleep(0.5)
    if not notices('flagged your account as &quot;Slow&quot;') or "They are being told." not in text:
        raise AssertionError(f"a flagged account was not told: {status}")
    send("remote-users", {"action": "change", "target": told, "flag": "None", "notify": "1"})
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline and not notices("nothing you send me reaches me anymore"):
        time.sleep(0.5)
    if not notices("nothing you send me reaches me anymore"):
        raise AssertionError("a blocked account was not told, though the notice is the one exception")
    before = len(stub.received("Create", actor=xeno.actor))
    send("remote-users", {"action": "change", "target": told, "flag": "None", "notify": "1"})
    send("remote-users", {"action": "remove", "target": told})
    time.sleep(2)
    if len(stub.received("Create", actor=xeno.actor)) != before:
        raise AssertionError("the same flag again, or its removal, sent a notice")

    # A flagged instance's admin gets a report naming its instance actor.
    stub.add_instance_actor()
    status, text = send("remote-instances", {"action": "add", "target": f"https://{stub.authority}",
                                             "flag": "Slow", "notify": "1"})
    def reports() -> list:
        return [r for r in stub.received("Flag")
                if r["activity"].get("object") == [stub.actor_id("instance")]
                and 'flagged the whole instance' in (r["activity"].get("content") or "")]
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not reports():
        time.sleep(0.5)
    if not reports() or "A report to their admin is on its way" not in text:
        raise AssertionError(f"a flagged instance's admin got no report: {status} {text[-400:]!r}")
    send("remote-instances", {"action": "remove", "target": stub.authority_host})
    if row(instances, stub.authority_host) is not None:
        raise AssertionError("the stub's instance row was not removed")
    # One that is there but busy, 503 to everything, or timing out, which
    # comes back as 408, said nothing about who is there: the report is
    # not sent, and the flag stays as set.
    for busy in (503, 408):
        seen = xeno.log().count("their-server-did-not-answer")
        stub.busy = busy
        try:
            send("remote-instances", {"action": "add", "target": f"https://{stub.authority}",
                                      "flag": "Slow", "notify": "1"})
            deadline = time.monotonic() + 60
            while (time.monotonic() < deadline
                   and xeno.log().count("their-server-did-not-answer") == seen):
                time.sleep(0.5)
            busy_row = row(instances, stub.authority_host) or {}
            if (xeno.log().count("their-server-did-not-answer") == seen
                    or flag_of(busy_row) != "Slow"):
                raise AssertionError(f"an instance answering {busy} was taken for one with nobody "
                                     f"to report to: {busy_row!r}")
        finally:
            stub.busy = 0
        send("remote-instances", {"action": "remove", "target": stub.authority_host})
    # One with neither an instance actor nor an admin does not speak
    # ActivityPub: None, by the protocol check.
    status, text = send("remote-instances", {"action": "add", "target": "silent.example",
                                             "flag": "Slow", "notify": "1"})

    def silent_marked() -> bool:
        item = row(instances, "silent.example") or {}
        return flag_of(item) == "None" and item.get("origin") == "protocol-check"

    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not silent_marked():
        time.sleep(1)
    if not silent_marked():
        raise AssertionError(f"an instance with nobody to report to is not None by the protocol check: "
                             f"{row(instances, 'silent.example')!r}")
    send("remote-instances", {"action": "remove", "target": "silent.example"})

    # The Flags page: the five and their numbers, to read.
    status, text = page("flags")
    if status != 200 or "<input" in text.split("xeno-flags", 1)[-1] \
            or '<tr class="xeno-flag" data-flag="Fast"><td>Fast</td><td>1 hour</td><td>2 / hour</td>' \
               '<td>1 hour</td></tr>' not in text \
            or '<tr class="xeno-flag" data-flag="Direct"><td>Direct</td><td>none</td><td>no limit</td>' \
               '<td>&mdash;</td></tr>' not in text \
            or '<tr class="xeno-flag" data-flag="None"><td>None</td><td>30 days</td><td>0 / month</td>' \
               '<td>&mdash;</td></tr>' not in text:
        raise AssertionError(f"the flags page is not the five to read: {status}")

    plain = f"policyplain{time.time_ns() % 100000}"
    status, answer = send("users", {"action": "create", "uid": plain})
    found = re.search(r"The password is (\S+) --", answer)
    if status != 200 or not found:
        raise AssertionError(f"create a second account: {status}")
    other = base64.b64encode(f"{plain}:{html.unescape(found.group(1))}".encode()).decode()
    reader = {"Host": xeno.host, "Authorization": f"Basic {other}", "Cookie": xeno.guard,
              "Accept": "text/html"}
    status, text = page("remote-users", reader, plain)
    if status != 200 or "<th>Latency</th>" in text or "/admin/settings/remote-instances" in text:
        raise AssertionError(f"a reader sees the numbers or the instance page: {status}")
    status, _ = page("remote-instances", reader, plain)
    if status == 200:
        raise AssertionError("a reader opened the instance page")
    status, _ = send("remote-instances", {"action": "add", "target": "reader.example", "flag": "None"},
                     reader, plain)
    if status != 403 or row(instances, "reader.example") is not None:
        raise AssertionError(f"a reader wrote a row on the instance page: {status}")
    status, _ = page("flags", reader, plain)
    if status == 200:
        raise AssertionError("a reader opened the flags page")


def stopped_going_out(xeno: Dasyure, actor: str, kind: str) -> bool:
    """Ours, to actor, stopped by a row with a maximum of 0: on the
    straight road the log says so, through the spool it ends in
    terminal."""
    for line in xeno.log().splitlines():
        if '"context":"remote.policy","info":"stopped"' in line and actor in line \
                and f'"message-type":"{kind}"' in line:
            return True
    return any(f'"type":"{kind}"' in f.read_text().replace(" ", "")
               and '"verdict":"rejected"' in f.read_text().replace(" ", "")
               for f in spool_files_with(xeno, "terminal", actor))


def remote_policy(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Fast, two an hour and an hour's latency (doc/flags-five-levels.md):
    the first two messages are counted and wait out the hour in tarpit,
    marked; the third waits in rate.  None stops what comes in terminal,
    without refusing it at the door.  What we send is held only by None:
    to an account on None nothing goes, the social graph included, and
    to one on Fast, even with its hour full, a post goes at once.  The
    expiry in rate is an hour on Fast; At_Rate's unit test covers it."""
    stub.add_actor("flooder")
    stub.add_actor("blocked")
    flooder = stub.actor_id("flooder")
    blocked = stub.actor_id("blocked")
    policy_row(xeno, flooder, {"flag": "Fast"})
    policy_row(xeno, blocked, {"flag": "None"})

    # Written to the user, so it is the user's: a row on a sender is the
    # reader's own and holds only for what comes to that reader.
    inbox = f"{xeno.actor}/inbox"

    def direct(name: str, text: str, ident: str) -> dict:
        note = stub.note(name, text, ident=ident)
        note["to"] = [xeno.actor]
        note["cc"] = []
        note["tag"] = [{"type": "Mention", "href": xeno.actor}]
        return stub.activity(name, "Create", note, ident=f"{ident}-create", to=[xeno.actor], cc=[])

    def counted_in_tarpit(mark: str) -> bool:
        return any('"counted":true' in f.read_text().replace(" ", "")
                   for f in spool_files_with(xeno, "tarpit", mark))

    tag = f"rate-{time.time_ns()}"
    for n in (1, 2, 3):
        code, _ = stub.deliver("flooder", inbox, direct("flooder", f"flood {tag}-{n}", f"{tag}-{n}"))
        if code not in (200, 202):
            raise AssertionError(f"flooder delivery {n}: {code}")
        # One after the other, so each is counted before the next asks.
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and not (counted_in_tarpit(f"{tag}-{n}")
                                                   or spool_files_with(xeno, "rate", f"{tag}-{n}")):
            time.sleep(0.5)
    if not (counted_in_tarpit(f"{tag}-1") and counted_in_tarpit(f"{tag}-2")):
        raise AssertionError("the first two messages of a Fast sender are not counted and waiting in tarpit")
    if not spool_files_with(xeno, "rate", f"{tag}-3") or spool_files_with(xeno, "tarpit", f"{tag}-3"):
        raise AssertionError("the third message of a Fast sender within the hour did not wait in rate")

    btag = f"blocked-{time.time_ns()}"
    code, _ = stub.deliver("blocked", inbox, direct("blocked", f"stopped {btag}", btag))
    if code not in (200, 202):
        raise AssertionError(f"a blocked sender was refused at the door: {code}")
    deadline = time.monotonic() + 30
    stopped = []
    while time.monotonic() < deadline and not stopped:
        # Stopped by the row: the validator's account check or the gate,
        # whichever asks first.
        stopped = [f for f in spool_files_with(xeno, "terminal", btag)
                   if '"verdict":"rejected"' in f.read_text().replace(" ", "")]
        time.sleep(0.5)
    if not stopped:
        raise AssertionError("what a blocked sender sent did not stop in terminal")

    # A sender whose window frees in the middle of a minute: the spool
    # files rate by the minute, and "ask again in a few seconds" named
    # the minute the message was already in.  The move onto itself
    # failed, and the worker asked again at once, over and over.
    stub.add_actor("edge")
    edge = stub.actor_id("edge")
    policy_row(xeno, edge, {"flag": "Fast"})
    room = int(time.time()) + 75
    room += (30 - room % 60) % 60          # half way through a minute
    counts = xeno.data / "policy-count"
    counts.mkdir(parents=True, exist_ok=True)
    (counts / hashlib.md5(f"user {UID} {edge}".encode()).hexdigest()).write_text(
        f"{room - 3600}\n{room - 3600}\n")
    etag = f"edge-{time.time_ns()}"
    code, _ = stub.deliver("edge", inbox, direct("edge", f"edge {etag}", etag))
    if code not in (200, 202):
        raise AssertionError(f"edge delivery: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not spool_files_with(xeno, "rate", etag):
        time.sleep(0.5)
    if not spool_files_with(xeno, "rate", etag):
        raise AssertionError("a message of a Fast sender whose hour is full did not wait in rate")
    deadline = time.time() + (room - time.time()) + 90
    while time.time() < deadline and (time.time() < room or spool_files_with(xeno, "rate", etag)):
        time.sleep(1)
    if spool_files_with(xeno, "rate", etag):
        raise AssertionError("a message whose window freed did not leave rate")
    loops = xeno.log().count('"context":"spool.rate","info":"move-failed"')
    if loops:
        raise AssertionError(f"rate moved a message onto its own minute: {loops} failed moves")

    # A follower that gets a row with maximum 0 is told no by the nightly pass.
    stub.add_actor("severed")
    severed = stub.actor_id("severed")

    def answers_to_severed(kind: str) -> list:
        return [r for r in stub.received(kind, actor=xeno.actor)
                if isinstance(r["activity"].get("object"), dict)
                and r["activity"]["object"].get("actor") == severed]

    code, _ = stub.deliver("severed", inbox, stub.activity("severed", "Follow", xeno.actor,
                                                           ident=f"severed-follow-{time.time_ns()}",
                                                           to=[xeno.actor], cc=[]))
    if code not in (200, 202):
        raise AssertionError(f"severed's follow: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not answers_to_severed("Accept"):
        time.sleep(0.5)
    if not answers_to_severed("Accept"):
        raise AssertionError("severed's follow was not accepted")
    policy_row(xeno, severed, {"flag": "None"})
    (xeno.data / "policy-follows").mkdir(parents=True, exist_ok=True)
    (xeno.data / "policy-follows" / "last-run").write_text(str(int(time.time()) - 2 * 86400))
    # The nightly pass ends the follow, and the Reject it writes is
    # stopped like everything else to a blocked side.
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and not stopped_going_out(xeno, severed, "Reject"):
        time.sleep(1)
    if not stopped_going_out(xeno, severed, "Reject"):
        raise AssertionError("the nightly pass wrote no Reject for a follower under a row with maximum 0")
    if answers_to_severed("Reject"):
        raise AssertionError("a Reject reached a follower under a row with maximum 0")

    # Ours, going out: None stops it; the other flags hold only what comes
    # in, so on Fast, with the hour already full, a post goes at once.
    stub.add_actor("deaf")
    stub.add_actor("listener")
    deaf = stub.actor_id("deaf")
    listener = stub.actor_id("listener")
    policy_row(xeno, deaf, {"flag": "None"})
    policy_row(xeno, listener, {"flag": "Fast"})
    (counts / hashlib.md5(f"to user {UID} {listener}".encode()).hexdigest()).write_text(
        f"{int(time.time())}\n{int(time.time())}\n")

    def to(name: str, text: str) -> str:
        body = urllib.parse.urlencode({"status": f"@{name}@{stub.authority} {text}", "visibility": "direct"})
        status, posted = xeno.api("POST", "/api/v1/statuses", token, body)
        if status != 200:
            raise AssertionError(f"a post to {name}: {status}")
        return posted["id"]

    # The check mark of the web UI: its colour says where the copies went.
    def mark_turns(status_id: str, colour: str) -> None:
        deadline = time.monotonic() + 30
        answer = None
        while time.monotonic() < deadline:
            code, answer = xeno.api("GET", f"/api/v1/statuses/{status_id}/deliveries", token)
            if code == 200 and isinstance(answer, dict) and answer.get("colour") == colour:
                return
            time.sleep(0.5)
        raise AssertionError(f"the delivery mark is not {colour}: {answer}")

    def got(tag: str) -> bool:
        return any(tag in json.dumps(item.get("activity", {})) for item in stub.received("Create"))

    otag = f"out-{time.time_ns()}"
    deaf_post = to("deaf", f"never {otag}-deaf")
    second_post = to("listener", f"second {otag}-2")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not got(f"{otag}-2"):
        time.sleep(0.5)
    if not got(f"{otag}-2") or spool_files_with(xeno, "rate", f"{otag}-2") \
            or spool_files_with(xeno, "tarpit", f"{otag}-2"):
        raise AssertionError("a post to a Fast account whose hour is full did not go at once")
    mark_turns(second_post, "green")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not stopped_going_out(xeno, deaf, "Create"):
        time.sleep(0.5)
    if not stopped_going_out(xeno, deaf, "Create") or got(f"{otag}-deaf"):
        raise AssertionError("a post to a blocked account was not stopped")
    mark_turns(deaf_post, "red")


def graph_repair(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Someone who writes to the user as to a follower, three times on two
    days, is sent a Follow and becomes followed on the Accept, with a
    notification; someone the user unfollowed is never followed back, and
    a key that is not the actor's counts for nothing.  A follower silent
    for fourteen days is sent its Accept again, once."""
    inbox = f"{xeno.actor}/inbox"
    stranger_dir = xeno.data / "user" / UID / "graph-repair" / "stranger"

    def write_as_follower(name: str, signer: str | None = None) -> None:
        for n in range(3):
            tag = f"{name}-{n}-{time.time_ns()}"
            note = stub.note(name, f"to my followers {tag}", ident=tag)
            note["to"] = [f"{stub.base}/followers/{name}"]
            note["cc"] = []
            act = stub.activity(name, "Create", note, ident=f"{tag}-create",
                                to=note["to"], cc=[])
            code, _ = stub.deliver(signer or name, inbox, act)
            if code != 422:
                raise AssertionError(f"{name}'s post for its followers answered {code}, not 422")

    def two_days(name: str) -> Path | None:
        record = stranger_dir / hashlib.md5(stub.actor_id(name).encode()).hexdigest()
        if not record.exists():
            return None
        yesterday = time.strftime("%Y%m%d", time.gmtime(time.time() - 86400))
        today = time.strftime("%Y%m%d", time.gmtime())
        record.write_text(f"{stub.actor_id(name)}\n{yesterday}\n{today}\n{today}\n")
        return record

    for name in ("lost", "left", "forged", "lurker"):
        stub.add_actor(name)
    lurker = stub.actor_id("lurker")

    def accepts_to_lurker() -> list:
        return [r for r in stub.received("Accept", actor=xeno.actor)
                if isinstance(r["activity"].get("object"), dict)
                and r["activity"]["object"].get("actor") == lurker]

    code, _ = stub.deliver("lurker", inbox, stub.activity("lurker", "Follow", xeno.actor,
                                                          ident=f"lurker-follow-{time.time_ns()}",
                                                          to=[xeno.actor], cc=[]))
    if code not in (200, 202):
        raise AssertionError(f"lurker's follow: {code}")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not accepts_to_lurker():
        time.sleep(0.5)
    if len(accepts_to_lurker()) != 1:
        raise AssertionError(f"lurker's follow got {len(accepts_to_lurker())} Accepts, not 1")
    # last heard from fifteen days ago, as a run would have written it
    heard = xeno.data / "user" / UID / "graph-repair" / "heard" / hashlib.md5(lurker.encode()).hexdigest()
    heard.parent.mkdir(parents=True, exist_ok=True)
    old = time.time() - 15 * 86400
    heard.write_text(str(int(old)))
    os.utime(heard, (old, old))
    status, found = xeno.api("GET", f"/api/v2/search?q=left@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve left: {status} {found!r}")
    left_id = found["accounts"][0]["id"]
    for op in ("follow", "unfollow"):
        status, _ = xeno.api("POST", f"/api/v1/accounts/{left_id}/{op}", token)
        if status != 200:
            raise AssertionError(f"{op} left: {status}")
    write_as_follower("lost")
    write_as_follower("left")
    write_as_follower("forged", signer="lost")
    if two_days("lost") is None:
        raise AssertionError("lost writing as to a follower was not counted")
    if two_days("forged") is not None:
        raise AssertionError("a post signed by someone else was counted for forged")
    two_days("left")
    (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))

    lost = stub.actor_id("lost")
    following = xeno.data / "user" / UID / "following" / (hashlib.md5(lost.encode()).hexdigest() + ".json")
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and not (
            following.exists() and json.loads(following.read_text()).get("type") == "Accept"):
        time.sleep(1)
    if not following.exists() or json.loads(following.read_text()).get("type") != "Accept":
        raise AssertionError("lost, who wrote as to a follower, is not followed after its Accept")
    if '"follow-sent"' not in xeno.log() or '"wrote-as-follower"' not in xeno.log():
        raise AssertionError("the repaired follow left no line in the log")
    status, notes = xeno.api("GET", "/api/v1/notifications?limit=40", token)
    if status != 200 or not any(n.get("type") == "follow_repaired" and n.get("account", {}).get("uri") == lost
                                for n in notes):
        raise AssertionError(f"no notification of the repaired follow: {status} {notes!r}")
    follows_to_left = [r for r in stub.received("Follow", actor=xeno.actor)
                       if (r.get("activity", {}).get("object")) == stub.actor_id("left")]
    if len(follows_to_left) != 1:
        raise AssertionError(f"left, whom the user unfollowed, got {len(follows_to_left)} Follows, not 1")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and len(accepts_to_lurker()) < 2:
        time.sleep(0.5)
    if len(accepts_to_lurker()) != 2 or '"accept-sent"' not in xeno.log():
        raise AssertionError(f"lurker, silent for fifteen days, got {len(accepts_to_lurker())} Accepts, not 2")
    if not (xeno.data / "user" / UID / "graph-repair" / "accepted" / heard.name).exists():
        raise AssertionError("the Accept sent again to lurker is not written down, so it would go again")


def group_post(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A new post that mentions a community goes to it as a titled Page,
    the title being the first line -- what Lemmy and NodeBB take."""
    group = stub.actor_id("economia")
    tag = f"grouppost{time.time_ns()}"
    text = urllib.parse.quote(f"Titolo {tag}\n\n@economia@{stub.authority} il corpo del post")
    status, posted = xeno.api("POST", "/api/v1/statuses", token, f"status={text}&visibility=public&language=it")
    if status != 200:
        raise AssertionError(f"group post: {status}")
    deadline = time.monotonic() + 30
    found = []
    while time.monotonic() < deadline and not found:
        found = [item for item in stub.received("Create", actor=xeno.actor)
                 if tag in json.dumps(item.get("activity", {}))]
        time.sleep(0.5)
    if not found:
        raise AssertionError("the community never received the post")
    body = found[-1]["activity"]
    obj = body.get("object", {}) if isinstance(body, dict) else {}
    if obj.get("type") != "Page" or obj.get("name") != f"Titolo {tag}" or obj.get("audience") != group:
        raise AssertionError(f"not a titled Page for the community: {obj.get('type')!r} {obj.get('name')!r} {obj.get('audience')!r}")
    # Lemmy takes an object that carries inReplyTo at all, even null, for a
    # comment, and refuses a post that has it with a 400.
    if "inReplyTo" in obj:
        raise AssertionError(f"a new post carries inReplyTo: {obj.get('inReplyTo')!r}")
    # The text names the community already: no cc line on top.
    if "<small>cc:" in obj.get("content", ""):
        raise AssertionError(f"a post that mentions its community got a cc line: {obj.get('content')!r}")
    # Lemmy reads language as {identifier, name}; the bare "it" Mastodon
    # clients read made it refuse the whole post with a 400.
    if "language" in obj and not isinstance(obj["language"], dict):
        raise AssertionError(f"a community post carries a scalar language: {obj['language']!r}")

    # The edit of a post in a community goes to the community as the post
    # did, and its title is the edited first line; it went to Public only,
    # without the community, with the old title.
    status, _ = xeno.api("PUT", f"/api/v1/statuses/{posted['id']}", token,
                         urllib.parse.urlencode({"status": f"Nuovo titolo {tag}\n\n@economia@{stub.authority} corpo rivisto"}))
    if status != 200:
        raise AssertionError(f"edit of the group post: {status}")
    deadline = time.monotonic() + 30
    edits = []
    while time.monotonic() < deadline and not edits:
        edits = [item for item in stub.received("Update", actor=xeno.actor)
                 if f"Nuovo titolo {tag}" in json.dumps(item.get("activity", {}))]
        time.sleep(0.5)
    if not edits:
        raise AssertionError("the edit of the group post never arrived")
    update = edits[-1]["activity"]
    addressed = list(update.get("to", [])) + list(update.get("cc", []))
    if group not in addressed or update.get("audience") != group:
        raise AssertionError(f"the edit of a community post lost the community: to={update.get('to')!r} "
                             f"cc={update.get('cc')!r} audience={update.get('audience')!r}")
    if update.get("object", {}).get("name") != f"Nuovo titolo {tag}":
        raise AssertionError(f"the edit kept the old title: {update.get('object', {}).get('name')!r}")

    def sent(text: str, warning: str) -> dict:
        marker = f"cw{time.time_ns()}"
        form = (f"status={urllib.parse.quote(text.format(marker=marker))}"
                f"&spoiler_text={urllib.parse.quote(warning)}&visibility=public")
        status, _ = xeno.api("POST", "/api/v1/statuses", token, form)
        if status != 200:
            raise AssertionError(f"post with a content warning: {status}")
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            for item in stub.received("Create", actor=xeno.actor):
                if marker in json.dumps(item.get("activity", {})):
                    return item["activity"].get("object", {})
            time.sleep(0.5)
        raise AssertionError(f"the post with a content warning never arrived: {text!r}")

    # Lemmy shows summary + sensitive as NSFW: in a community the content
    # warning is the post's title instead.
    obj = sent(f"Prima riga {{marker}}\n\n@economia@{stub.authority} corpo", "Il titolo vero")
    if obj.get("name") != "Il titolo vero" or obj.get("sensitive") or obj.get("summary"):
        raise AssertionError(f"community content warning not the title: {obj.get('name')!r} "
                             f"sensitive={obj.get('sensitive')!r} summary={obj.get('summary')!r}")
    # Anywhere else it stays a content warning.
    obj = sent(f"@alice@{stub.authority} niente comunità {{marker}}", "Attenzione")
    if obj.get("type") == "Page" or obj.get("summary") != "Attenzione" or obj.get("sensitive") is not True:
        raise AssertionError(f"ordinary content warning changed: {obj.get('type')!r} "
                             f"summary={obj.get('summary')!r} sensitive={obj.get('sensitive')!r}")


def refused_actor_fetch(xeno: Dasyure, stub: PeerStub) -> None:
    """A message for the user, forwarded by a server we know, whose author's
    server answers our signed fetch of the author with 403: that server's
    choice.  One try, a warning that names the actor, the message dropped;
    it was asked again until the retries ran out, and then quarantined."""
    name = f"refuser{time.time_ns()}"
    actor = stub.add_actor(name)
    stub.raw[f"/actors/{name}"] = (403, "text/html", "<html><body>403 Forbidden</body></html>")
    # Signed by alice, whose key opens the door, the author someone else; it
    # names the user, so the author is fetched signed as the user.
    note = stub.note(name, f"refused author {name}", ident=f"{name}-note")
    note["tag"] = [{"type": "Mention", "href": xeno.actor}]
    note["to"] = [PUBLIC, xeno.actor]
    code, _ = stub.deliver("alice", f"{xeno.actor}/inbox",
                           stub.activity(name, "Create", note, ident=f"{name}-create", to=note["to"]))

    def lines(*marks: str) -> list[str]:
        return [line for line in xeno.log().splitlines()
                if actor in line and all(mark in line for mark in marks)]
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not lines('"actor-fetch-refused"'):
        time.sleep(1)
    refused = lines('"actor-fetch-refused"')
    retried = lines('"actor-fetch-transient"', '"scope":"user"')
    if len(refused) != 1 or retried:
        raise AssertionError(f"an author refused with 403 (delivery {code}) was not dropped at once: "
                             f"refused={refused[:2]} retried={retried[:1]}")
    stub.raw.pop(f"/actors/{name}")


def page_is_a_post(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A Page, Lemmy's post, is a post like a Note: written or boosted by
    someone followed it is in Home, a stranger's is in the Federated
    timeline, and an edit and a delete reach it.  What holds for a Note
    holds for every kind of post: a word of filter_reject.txt keeps it out,
    in the text or in the title, of Home and of the Federated timeline; a
    reply to a hidden post is dropped; the post it quotes is fetched."""
    tag = f"page{time.time_ns()}"
    word = f"forbidden{tag}"
    friend, stranger = f"friend{tag}", f"stranger{tag}"
    for who in (friend, stranger):
        stub.add_actor(who)
    status, found = xeno.api("GET", f"/api/v2/search?q={friend}@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve {friend}: {status} {found!r}")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token)
    if status != 200:
        raise AssertionError(f"follow {friend}: {status}")
    time.sleep(3)

    def post(author: str, kind: str, ident: str, text: str, **shape) -> dict:
        made = stub.note(author, f"{tag} {text}", ident=f"{tag}-{ident}", in_reply_to=shape.pop("in_reply_to", None))
        made["type"] = kind
        if kind == "Question":
            made["oneOf"] = [{"type": "Note", "name": one, "replies": {"type": "Collection", "totalItems": 0}}
                             for one in ("yes", "no")]
            made["endTime"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 86400))
        elif kind != "Note":
            made["name"] = f"Title {tag} {ident}"
        made.update(shape)
        return made

    def send(author: str, kind: str, obj, ident: str) -> None:
        code, answer = stub.deliver(author, xeno.inbox, stub.activity(author, kind, obj, ident=f"{tag}-{ident}"))
        if code not in (200, 202):
            raise AssertionError(f"delivery of {ident}: {code} {answer!r}")

    def create(author: str, kind: str, ident: str, text: str, **shape) -> dict:
        made = post(author, kind, ident, text, **shape)
        send(author, "Create", made, f"{ident}-create")
        return made

    def items(timeline: str) -> list:
        status, found = xeno.api("GET", f"/api/v1/timelines/{timeline}?limit=80", token)
        return found if status == 200 and isinstance(found, list) else []

    def entry(timeline: str, ident: str) -> dict | None:
        uri = f"{stub.base}/objects/{tag}-{ident}"
        return next((one for one in items(timeline)
                     if uri in (one.get("uri"), (one.get("reblog") or {}).get("uri"))), None)

    def missing(wanted: list[tuple[str, str]], seconds: float = 45) -> list[tuple[str, str]]:
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline and not all(entry(*one) for one in wanted):
            time.sleep(1)
        return [one for one in wanted if not entry(*one)]

    faults = []
    # The rules that every kind of post shares.
    parent = create(friend, "Note", "parent", "a post to hide")
    if missing([("home", "parent")]):
        raise AssertionError("the post to hide never reached Home")
    status, _, answer = http_json(
        "POST", f"{xeno.base}/api/v1/dasyure/hide",
        {"Host": xeno.host, "Accept": "application/json", "x-instance-ui": "1",
         "Content-Type": "application/json", "Authorization": f"Bearer {token}"},
        json.dumps({"id": entry("home", "parent")["id"]}).encode())
    if status != 200:
        raise AssertionError(f"hide a post: {status} {answer!r}")
    rejects = xeno.data / "filter_reject.txt"
    if rejects.exists():
        raise AssertionError("filter_reject.txt is there already")
    rejects.write_text(f"{word}\n")
    try:
        for author, where in ((friend, "home"), (stranger, "public")):
            for kind in ("Note", "Page", "Question", "Video"):
                create(author, kind, f"{where}-{kind}-text", f"says {word}")
            for kind in ("Page", "Video"):
                create(author, kind, f"{where}-{kind}-title", "x", name=f"A {word} title", content="")
        for kind in ("Note", "Page", "Question"):
            create(friend, kind, f"answer-{kind}", "answers a hidden post", in_reply_to=parent["id"])
        # Their own posts: somebody else's would wait for that person's consent.
        quoted = {kind: post(friend, "Note", f"quoted-{kind}", f"quoted by a {kind}")
                  for kind in ("Page", "Question")}
        for kind, target in quoted.items():
            create(friend, kind, f"quoting-{kind}", "quotes", quote=target["id"])
        # Good ones last: once they are there, the others had their time.
        own = create(friend, "Page", "own", "own page")
        other = post(stranger, "Page", "boosted", "boosted page")
        send(friend, "Announce", other["id"], "announce")
        create(stranger, "Page", "strange", "a stranger's page")
        create(stranger, "Question", "strange-poll", "a stranger's poll")
        wanted = [("home", "own"), ("home", "boosted"), ("home", "quoting-Page"), ("home", "quoting-Question"),
                  ("public", "strange"), ("public", "strange-poll")]
        faults += [f"{ident} not in {where}" for where, ident in missing(wanted)]
        time.sleep(3)
        for where in ("home", "public"):
            for one in items(where):
                uri = (one.get("reblog") or one).get("uri", "")
                ident = uri.rpartition(f"/{tag}-")[2] if f"/{tag}-" in uri else ""
                if ident.endswith(("-text", "-title")):
                    faults.append(f"blocked word in {where}: {ident}")
                elif ident.startswith("answer-"):
                    faults.append(f"reply to a hidden post in {where}: {ident}")
        for kind in quoted:
            shown = ((entry("home", f"quoting-{kind}") or {}).get("quote") or {}).get("quoted_status") or {}
            if f"quoted by a {kind}" not in shown.get("content", ""):
                faults.append(f"the post quoted by a {kind} is not shown")
        if faults:
            raise AssertionError("; ".join(sorted(faults)))
    finally:
        rejects.unlink(missing_ok=True)

    edited = dict(own, content=f"<p>{tag} edited page</p>",
                  updated=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 1)))
    stub.add_object(edited)
    send(friend, "Update", edited, "update")
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline and "edited page" not in (entry("home", "own") or {}).get("content", ""):
        time.sleep(1)
    if "edited page" not in (entry("home", "own") or {}).get("content", ""):
        raise AssertionError("the edit of a Page did not reach Home")
    send(friend, "Delete", {"id": own["id"], "type": "Tombstone"}, "delete")
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline and entry("home", "own"):
        time.sleep(1)
    if entry("home", "own"):
        raise AssertionError("a deleted Page is still in Home")


def boost_with_followed_hashtag(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A boost by someone followed, of a post with a followed hashtag, is in
    Home once, as the boost: the post alone does not come with it.  Who
    follows the hashtag and not the booster has the post."""
    tag = f"tagboost{time.time_ns()}"
    booster, author = f"booster{tag}", f"author{tag}"
    actor = stub.add_actor(booster)
    stub.add_actor(author)
    status, found = xeno.api("GET", f"/api/v2/search?q={booster}@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve {booster}: {status} {found!r}")
    for path in (f"accounts/{found['accounts'][0]['id']}/follow", f"tags/{tag}/follow"):
        status, _ = xeno.api("POST", f"/api/v1/{path}", token, "")
        if status != 200:
            raise AssertionError(f"{path}: {status}")
    second = xeno.data / "user" / "dasyure"
    settings = second / "user.json"
    before = settings.read_text()
    kept = json.loads(before)
    kept["followed_hashtags"] = [*(kept.get("followed_hashtags") or []), f"#{tag}"]
    settings.write_text(json.dumps(kept))
    row = f"{hashlib.md5(actor.encode()).hexdigest()}.json"
    also = second / "following" / row
    time.sleep(3)

    def boost(name: str) -> tuple[str, str]:
        note = stub.note(author, f"{tag} {name}", ident=f"{tag}-{name}")
        note["tag"] = [{"type": "Hashtag", "name": f"#{tag}", "href": f"{stub.base}/tags/{tag}"}]
        stub.add_object(note)
        activity = stub.activity(booster, "Announce", note["id"], ident=f"{tag}-{name}-boost",
                                 to=[PUBLIC], cc=[f"{actor}/followers"])
        code, answer = stub.deliver(booster, xeno.inbox, activity)
        if code not in (200, 202):
            raise AssertionError(f"boost of {name}: {code} {answer!r}")
        return note["id"], activity["id"]

    def at_home(note: str) -> list[tuple[str, bool]]:
        """The entries of the reader's Home that show the post, each with
        whether it is a boost."""
        status, items = xeno.api("GET", "/api/v1/timelines/home?limit=80", token)
        if status != 200:
            raise AssertionError(f"home: {status}")
        return [(one["uri"], bool(one.get("reblog"))) for one in items
                if note in (one.get("uri"), (one.get("reblog") or {}).get("uri"))]

    def second_holds(name: str) -> list[str]:
        return [path.name for path in (second / "maildir-v1" / "home").rglob("*")
                if path.is_file() and f"{tag} {name}" in path.read_text(errors="replace")]

    def until(what: str, check) -> None:
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            if check():
                return
            time.sleep(0.5)
        raise AssertionError(what)

    began = time.time()
    try:
        note, _ = boost("one")
        until("the boost never reached Home", lambda: at_home(note))
        until("who follows only the hashtag does not have the post", lambda: second_holds("one"))
        also.parent.mkdir(exist_ok=True)
        also.write_text((xeno.data / "user" / UID / "following" / row).read_text())
        both, _ = boost("two")
        until("the second boost never reached Home", lambda: at_home(both))
        until("the second reader has no boost", lambda: second_holds("two"))
        time.sleep(5)  # what would come after the boost
        for post in (note, both):
            if [boosted for _, boosted in at_home(post)] != [True]:
                raise AssertionError(f"Home shows the boosted post as {at_home(post)!r}")
        if len(second_holds("two")) != 1:
            raise AssertionError(f"the second reader has it {len(second_holds('two'))} times")
        lost = [line for line in log_lines_since(began) if "MUTATION_CONFLICT" in json.dumps(line).upper()]
        if lost:
            raise AssertionError(f"{len(lost)} deliveries in conflict, as {lost[0]!r}")
    finally:
        settings.write_text(before)
        also.unlink(missing_ok=True)
        xeno.api("POST", f"/api/v1/tags/{tag}/unfollow", token, "")


def short_public_address(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The public has three spellings (ActivityPub 5.6): the whole address,
    "as:Public", which Ghost writes, and "Public".  A post is as public
    with one as with another: its visibility, the Federated timeline, its
    page here, a boost and a reply all say so."""
    tag = f"short{time.time_ns()}"
    author = f"ghost{tag}"
    actor = stub.add_actor(author)
    readers = f"{actor}/followers"
    stub.actors[author]["followers"] = readers
    status, found = xeno.api("GET", f"/api/v2/search?q={author}@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve {author}: {status} {found!r}")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token)
    if status != 200:
        raise AssertionError(f"follow {author}: {status}")
    time.sleep(3)

    #  name: kind, to, cc, visibility
    shapes = {
        "whole": ("Note", [PUBLIC], [readers], "public"),
        "ghost": ("Article", "as:Public", [readers], "public"),
        "list": ("Note", ["as:Public"], [readers], "public"),
        "bare": ("Note", "Public", [readers], "public"),
        "quiet": ("Note", [readers], ["as:Public"], "unlisted"),
        "closed": ("Note", [readers], [], "private"),
        "other": ("Note", [xeno.actor], ["as:public"], "direct"),
    }

    def send(who: str, name: str) -> dict:
        kind, to, cc, _ = shapes[name]
        post = stub.note(who, f"{tag} {name}", ident=f"{who}-{name}")
        post.update({"type": kind, "to": to, "cc": cc})
        if kind == "Article":
            post["name"] = f"Title {tag}"
        stub.add_object(post)
        code, answer = stub.deliver(who, xeno.inbox, stub.activity(
            who, "Create", post, ident=f"{who}-{name}-create", to=to, cc=cc))
        if code not in (200, 202):
            raise AssertionError(f"delivery of {name}: {code} {answer!r}")
        return post

    made = {name: send(author, name) for name in shapes}
    #  A post of somebody followed is in Home only (doc/federated-user.md):
    #  the Federated timeline is asked about an author nobody follows.
    stranger = f"stranger{tag}"
    stub.add_actor(stranger)
    strange = {name: send(stranger, name) for name in ("whole", "ghost", "list", "bare")}

    def seen(timeline: str, posts: dict) -> dict:
        status, found = xeno.api("GET", f"/api/v1/timelines/{timeline}?limit=80", token)
        by_uri = {one.get("uri"): one for one in (found if status == 200 and isinstance(found, list) else [])}
        return {name: by_uri[post["id"]] for name, post in posts.items() if post["id"] in by_uri}

    faults = []
    wanted = set(shapes) - {"other"}
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline and not (
            wanted <= set(seen("home", made))
            and set(strange) <= set(seen("public", strange))):
        time.sleep(1)
    home, federated = seen("home", made), seen("public", strange)
    if "whole" not in home or "whole" not in federated:
        raise AssertionError(f"the post with the whole address did not arrive: {sorted(home)} {sorted(federated)}")
    faults += [f"{name} not in Home" for name in sorted(wanted - set(home))]
    faults += [f"{name} not in the Federated timeline" for name in sorted(set(strange) - set(federated))]
    for name, post in made.items():
        ident = hashlib.md5(post["id"].encode()).hexdigest()
        status, one = xeno.api("GET", f"/api/v1/statuses/{ident}", token)
        shown = one.get("visibility") if status == 200 else status
        if shown != shapes[name][3]:
            faults.append(f"{name} is {shown}, not {shapes[name][3]}")
        if name in home and home[name].get("visibility") != shapes[name][3]:
            faults.append(f"{name} is {home[name].get('visibility')} in Home")

    def outgoing(kind: str, marker: str) -> dict | None:
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            with stub.lock:
                for item in stub.inbox:
                    act = item.get("activity") or {}
                    if act.get("type") == kind and marker in json.dumps(act.get("object")):
                        return act
            time.sleep(0.5)
        return None

    for name in ("ghost", "quiet"):
        ident = hashlib.md5(made[name]["id"].encode()).hexdigest()
        status, answer = xeno.api("POST", f"/api/v1/statuses/{ident}/reblog", token)
        sent = outgoing("Announce", made[name]["id"]) if status == 200 else None
        if not sent or PUBLIC not in json.dumps([sent.get("to"), sent.get("cc")]):
            faults.append(f"a boost of {name}: {status}, sent {str(sent)[:300]}")
        text = f"{tag} answer to {name}"
        status, answer = xeno.api("POST", "/api/v1/statuses", token, urllib.parse.urlencode(
            {"status": text, "in_reply_to_id": ident, "visibility": shapes[name][3]}))
        if status != 200 or answer.get("visibility") != shapes[name][3]:
            faults.append(f"a reply to {name}: {status} {str(answer)[:200]}")
    if faults:
        raise AssertionError("; ".join(faults))


def group_timeline(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A community's messages have their own timeline.  The post that opens
    a thread goes to the groups timeline and nowhere else; a comment goes to
    no timeline, but a comment addressed to the reader notifies them, from
    the person who wrote it; and the reader's reply reaches the community."""
    page_url = f"{xeno.base}/{UID}/admin/settings/groups"
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    ui = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard}
    forum = stub.add_actor("forum")
    stub.actors["forum"]["type"] = "Group"
    stub.actors["forum"]["postingRestrictedToMods"] = False
    alice = stub.actor_id("alice")
    # A thread the forum relayed before the reader joined: following it
    # brings the threads already in its outbox to the groups timeline.
    old_tag = f"before{time.time_ns()}"
    # Its author is nobody the reader has met, and the URL does not say
    # the name, as NodeBB's /uid/16 does not.
    old_author = stub.add_actor(f"uid{time.time_ns()}")
    stub.actors[old_author.rsplit("/", 1)[1]]["preferredUsername"] = "blackgun"
    old_thread = {"id": f"{stub.base}/objects/{old_tag}", "type": "Page", "name": f"Old {old_tag}",
                  "content": f"<p>older {old_tag}</p>", "attributedTo": old_author, "audience": forum,
                  "published": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                  "to": [forum, PUBLIC], "cc": []}
    stub.add_object(old_thread)
    stub.outboxes["forum"] = [stub.activity(
        "forum", "Announce",
        {"id": f"{old_thread['id']}/create", "type": "Create", "actor": old_author,
         "object": old_thread, "to": [PUBLIC], "cc": [forum]},
        ident=f"{old_tag}-announce", to=[PUBLIC], cc=[f"{stub.base}/followers/forum"])]
    form = f"group={urllib.parse.quote('!forum@' + stub.authority, safe='')}".encode()
    status, _, answer = http_json("POST", f"{page_url}/follow",
                                  {**ui, "Content-Type": "application/x-www-form-urlencoded"}, form)
    if status != 200 or b"Follow sent" not in answer:
        raise AssertionError(f"follow the forum: {status}")

    def groups_page_lists_forum() -> bool:
        status, _, body = http_json("GET", page_url, {**ui, "Accept": "text/html"})
        return status == 200 and forum.encode() in body
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not groups_page_lists_forum():
        time.sleep(0.5)
    if not groups_page_lists_forum():
        raise AssertionError("the forum never accepted the follow")

    def in_groups(marker: str) -> bool:
        status, items = xeno.api("GET", "/api/v1/dasyure/groups", token)
        return status == 200 and any(marker in json.dumps(item) for item in items)
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not in_groups(old_tag):
        time.sleep(0.5)
    if not in_groups(old_tag):
        raise AssertionError("a thread already in the forum's outbox did not reach the groups timeline")
    # Read from the outbox on follow, as NodeBB's history is: it names
    # its community too.
    status, items = xeno.api("GET", "/api/v1/dasyure/groups", token)
    old_groups = [item.get("instance_community") for item in items if old_tag in json.dumps(item)]
    if not (len(old_groups) == 1 and isinstance(old_groups[0], list)
            and str(old_groups[0][:1]).find(f"@forum@{stub.authority_host}") >= 0):
        raise AssertionError(f"a thread from the forum's outbox does not name its community: {old_groups}")
    old_authors = [item.get("account", {}).get("username") for item in items if old_tag in json.dumps(item)]
    if old_authors != ["blackgun"]:
        raise AssertionError(f"a thread from the forum's outbox does not name its author: {old_authors}")

    tag = f"thread{time.time_ns()}"
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())

    def relay(obj: dict, ident: str) -> None:
        create = {"@context": "https://www.w3.org/ns/activitystreams",
                  "id": f"{obj['id']}/create", "type": "Create", "actor": alice,
                  "object": obj, "to": obj["to"], "cc": obj.get("cc", [])}
        code, _ = stub.deliver("forum", xeno.inbox,
                               stub.activity("forum", "Announce", create, ident=ident,
                                             to=[PUBLIC], cc=[f"{stub.base}/followers/forum"]))
        if code not in (200, 202):
            raise AssertionError(f"forum relay: {code}")

    thread = {"id": f"{stub.base}/objects/{tag}", "type": "Page", "name": f"Thread {tag}",
              "content": f"<p>opening {tag}</p>", "attributedTo": alice, "audience": forum,
              "published": now, "to": [forum, PUBLIC], "cc": []}
    stub.add_object(thread)
    # mallory is blocked by hand earlier: what she writes in a community
    # is taken in and set aside, and never reaches the groups timeline.
    mtag = f"blocked{time.time_ns()}"
    blocked_thread = {"id": f"{stub.base}/objects/{mtag}", "type": "Page", "name": f"Blocked {mtag}",
                      "content": f"<p>from a blocked account {mtag}</p>",
                      "attributedTo": stub.actor_id("mallory"), "audience": forum,
                      "published": now, "to": [forum, PUBLIC], "cc": []}
    stub.add_object(blocked_thread)
    create = {"@context": "https://www.w3.org/ns/activitystreams",
              "id": f"{blocked_thread['id']}/create", "type": "Create", "actor": stub.actor_id("mallory"),
              "object": blocked_thread, "to": blocked_thread["to"], "cc": []}
    code, _ = stub.deliver("forum", xeno.inbox,
                           stub.activity("forum", "Announce", create, ident=f"{mtag}-announce",
                                         to=[PUBLIC], cc=[f"{stub.base}/followers/forum"]))
    if code not in (200, 202):
        raise AssertionError(f"forum relay of a blocked account: {code}")
    relay(thread, f"{tag}-announce")

    def in_timeline(path: str, marker: str) -> bool:
        status, items = xeno.api("GET", path, token)
        return status == 200 and any(marker in json.dumps(item) for item in items)
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not in_timeline("/api/v1/dasyure/groups", tag):
        time.sleep(0.5)
    if not in_timeline("/api/v1/dasyure/groups", tag):
        raise AssertionError("the thread did not reach the groups timeline")
    # The web UI shows "via @forum@host" beside the author.
    status, items = xeno.api("GET", "/api/v1/dasyure/groups", token)
    shown = [item for item in items if tag in json.dumps(item)]
    groups = shown[0].get("instance_community") if len(shown) == 1 else None
    if not (isinstance(groups, list) and len(groups) == 1
            and str(groups[0]).startswith(f"@forum@{stub.authority_host}")):
        raise AssertionError(f"the thread does not name its community: "
                             f"{[item.get('instance_community') for item in shown]}")
    if in_timeline("/api/v1/dasyure/groups", mtag):
        raise AssertionError("a blocked account's thread reached the groups timeline")
    if in_timeline("/api/v1/timelines/home?limit=40", tag):
        raise AssertionError("a community's thread reached Home")
    if in_timeline("/api/v1/timelines/public?limit=40", tag):
        raise AssertionError("a community's thread reached the federated timeline")

    # Lemmy relays votes and deletions too, the activity embedded with an
    # id that is no URL to fetch: no error, and the thread stays.
    for kind, ident in (("Delete", f"{stub.base}/objects/gone{tag}#delete"),
                        ("Like", f"{stub.base}/likes/{tag}")):
        code, _ = stub.deliver("forum", xeno.inbox, stub.activity(
            "forum", "Announce",
            {"id": ident, "type": kind, "actor": alice,
             "object": f"{stub.base}/objects/gone{tag}" if kind == "Delete" else thread["id"],
             "to": [PUBLIC], "cc": [forum]},
            ident=f"{tag}-{kind.lower()}", to=[PUBLIC], cc=[f"{stub.base}/followers/forum"]))
        if code not in (200, 202):
            raise AssertionError(f"forum relay of a {kind}: {code}")

    ctag = f"comment{time.time_ns()}"
    comment = {"id": f"{stub.base}/objects/{ctag}", "type": "Note", "content": f"<p>to you {ctag}</p>",
               "attributedTo": alice, "inReplyTo": thread["id"], "audience": forum,
               "published": now, "to": [forum, PUBLIC], "cc": [xeno.actor],
               "tag": [{"type": "Mention", "href": xeno.actor}]}
    stub.add_object(comment)
    relay(comment, f"{ctag}-announce")

    def notification():
        status, items = xeno.api("GET", "/api/v1/notifications?limit=40", token)
        for item in (items if status == 200 else []):
            if ctag in json.dumps(item.get("status") or {}):
                return item
        return None
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and notification() is None:
        time.sleep(0.5)
    found = notification()
    if found is None:
        raise AssertionError("a comment addressed to the reader did not notify them")
    if "alice" not in json.dumps(found.get("account") or {}):
        raise AssertionError(f"the notification is not from the comment's author: {found.get('account')!r}")
    if in_timeline("/api/v1/dasyure/groups", f"to you {ctag}"):
        raise AssertionError("a comment reached the groups timeline")

    # The thread counts the comment its community relayed.
    def thread_replies():
        status, items = xeno.api("GET", "/api/v1/dasyure/groups", token)
        return [item.get("replies_count") for item in (items if status == 200 else [])
                if item.get("uri") == thread["id"]]
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and thread_replies() != [1]:
        time.sleep(0.5)
    if thread_replies() != [1]:
        raise AssertionError(f"the thread counts {thread_replies()} replies, not one")

    # Its author's server sends the same comment straight to the reader too:
    # still one notification.  A later mention, once notified, shows the
    # queue went past the second copy.
    code, _ = stub.deliver("alice", xeno.inbox, {
        "@context": "https://www.w3.org/ns/activitystreams", "id": f"{comment['id']}/activity",
        "type": "Create", "actor": alice, "object": comment, "to": comment["to"], "cc": comment["cc"]})
    if code not in (200, 202):
        raise AssertionError(f"direct copy of the comment: {code}")
    later = stub.note("alice", f"later {ctag}", ident=f"{ctag}-later")
    later["to"] = [PUBLIC, xeno.actor]
    later["tag"] = [{"type": "Mention", "href": xeno.actor}]
    code, _ = stub.deliver("alice", xeno.inbox, stub.activity("alice", "Create", later, ident=f"{ctag}-later-create",
                                                              to=[PUBLIC, xeno.actor]))
    if code not in (200, 202):
        raise AssertionError(f"later mention: {code}")
    deadline = time.monotonic() + 30
    copies = []
    while time.monotonic() < deadline:
        status, items = xeno.api("GET", "/api/v1/notifications?limit=40", token)
        texts = [json.dumps(item.get("status") or {}) for item in (items if status == 200 else [])]
        copies = [t for t in texts if f"to you {ctag}" in t]
        if any(f"later {ctag}" in t for t in texts):
            break
        time.sleep(0.5)
    else:
        raise AssertionError("the later mention never notified")
    if len(copies) != 1:
        raise AssertionError(f"a comment from its author and its community notified {len(copies)} times")

    rtag = f"answer{time.time_ns()}"
    body = urllib.parse.urlencode({"status": f"answer {rtag}", "visibility": "public",
                                   "in_reply_to_id": found["status"]["id"]})
    status, answer = xeno.api("POST", "/api/v1/statuses", token, body)
    if status != 200:
        raise AssertionError(f"reply to the comment: {status}")
    deadline = time.monotonic() + 30
    sent = []
    while time.monotonic() < deadline and not sent:
        sent = [item for item in stub.received("Create", actor=xeno.actor)
                if rtag in json.dumps(item.get("activity", {}))]
        time.sleep(0.5)
    if not sent:
        raise AssertionError("the reply never reached the community")
    obj = sent[-1]["activity"].get("object", {})
    if obj.get("audience") != forum or forum not in obj.get("to", []):
        raise AssertionError(f"the reply is not addressed to the community: {obj.get('audience')!r} {obj.get('to')!r}")

    # An edit keeps the mentions no text makes: the community's and the
    # author's.  It used to rebuild the tags from the text alone.
    mentioned = {tag.get("href") for tag in obj.get("tag", []) if tag.get("type") == "Mention"}
    if forum not in mentioned:
        raise AssertionError(f"the reply does not mention the community: {obj.get('tag')!r}")
    # The text names the community too, in a cc line at the end: a reply
    # to it from software that drops the audience still mentions it.
    footer = f'<p><small>cc: <span class="h-card"><a href="{forum}"'
    if obj.get("content", "").count(footer) != 1:
        raise AssertionError(f"the reply has no cc line for its community: {obj.get('content')!r}")
    status, _ = xeno.api("PUT", f"/api/v1/statuses/{answer['id']}", token,
                         urllib.parse.urlencode({"status": f"answer {rtag} edited"}))
    if status != 200:
        raise AssertionError(f"edit of the reply: {status}")
    deadline = time.monotonic() + 30
    edits = []
    while time.monotonic() < deadline and not edits:
        edits = [item for item in stub.received("Update", actor=xeno.actor)
                 if f"{rtag} edited" in json.dumps(item.get("activity", {}))]
        time.sleep(0.5)
    if not edits:
        raise AssertionError("the edit of the reply never reached the community")
    kept = {tag.get("href") for tag in edits[-1]["activity"].get("object", {}).get("tag", [])
            if tag.get("type") == "Mention"}
    if not mentioned <= kept:
        raise AssertionError(f"the edit dropped the reply's mentions: {sorted(mentioned - kept)!r}")
    edited = edits[-1]["activity"].get("object", {}).get("content", "")
    if edited.count(footer) != 1:
        raise AssertionError(f"the edit lost or doubled the cc line: {edited!r}")

    # An answer to the reader's post in the community, sent straight to them
    # with no audience, as Mastodon does: a notification, and not in Home.
    btag = f"back{time.time_ns()}"
    back = stub.note("alice", f"back {btag}", ident=btag, in_reply_to=obj["id"])
    back["cc"] = [xeno.actor]
    back["tag"] = [{"type": "Mention", "href": xeno.actor}]
    plain = stub.note("alice", f"plain {btag}", ident=f"{btag}-plain")
    for note in (back, plain):
        code, _ = stub.deliver("alice", xeno.inbox, stub.activity(
            "alice", "Create", note, ident=f"{note['id'].rsplit('/', 1)[1]}-create",
            to=[PUBLIC], cc=[xeno.actor]))
        if code not in (200, 202):
            raise AssertionError(f"answer to the reader's post in the community: {code}")
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not (
            in_timeline("/api/v1/notifications?limit=40", f"back {btag}")
            and in_timeline("/api/v1/timelines/home?limit=40", f"plain {btag}")):
        time.sleep(0.5)
    if not in_timeline("/api/v1/notifications?limit=40", f"back {btag}"):
        raise AssertionError("an answer to the reader's post in a community did not notify them")
    if not in_timeline("/api/v1/timelines/home?limit=40", f"plain {btag}"):
        raise AssertionError("an ordinary post sent after the answer did not reach Home")
    if in_timeline("/api/v1/timelines/home?limit=40", f"back {btag}"):
        raise AssertionError("an answer to the reader's post in a community reached Home")

    if thread_replies() != [1]:
        raise AssertionError(f"the comment sent twice counts as {thread_replies()} replies, not one")

    # The community hands the reply to its members with an Announce, as it
    # does every comment.  The reader's own message in a community stays in
    # its thread like anyone else's, and the relay is not a boost.
    create = sent[-1]["activity"]
    code, _ = stub.deliver("forum", xeno.inbox,
                           stub.activity("forum", "Announce", create, ident=f"{rtag}-announce",
                                         to=[PUBLIC], cc=[f"{stub.base}/followers/forum"]))
    if code not in (200, 202):
        raise AssertionError(f"forum relay of the reply: {code}")
    after = f"after{time.time_ns()}"
    later = {**thread, "id": f"{stub.base}/objects/{after}", "name": f"Later {after}",
             "content": f"<p>later {after}</p>"}
    stub.add_object(later)
    relay(later, f"{after}-announce")
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not in_timeline("/api/v1/dasyure/groups", after):
        time.sleep(0.5)
    if not in_timeline("/api/v1/dasyure/groups", after):
        raise AssertionError("the thread after the relayed reply did not reach the groups timeline")
    if in_timeline("/api/v1/timelines/home?limit=40", rtag):
        raise AssertionError("the reader's reply in a community reached Home")
    status, mine = xeno.api("GET", f"/api/v1/statuses/{answer['id']}", token)
    if status != 200 or mine.get("reblogs_count") != 0:
        raise AssertionError(f"the community's relay of the reply counts as a boost: {status} {mine.get('reblogs_count')!r}")
    status, items = xeno.api("GET", "/api/v1/notifications?limit=40", token)
    if status == 200 and any(item.get("type") == "reblog" and rtag in json.dumps(item.get("status") or {})
                             for item in items):
        raise AssertionError("the community's relay of the reply notified a boost")

    status, _, _ = http_json("GET", f"{xeno.base}/{UID}/blog", {"Host": xeno.host, "Accept": "text/html"})
    if status != 410:
        raise AssertionError(f"the retired blog answers {status}, not 410")

    # A community's thread is a Page.  Its object gone, the consistency run
    # asks for it again: it is stored back, not refused at ERR as an
    # invalid job every six hours.
    obj = xeno.data / "object" / (hashlib.md5(later["id"].encode()).hexdigest() + ".json")
    if not obj.exists():
        raise AssertionError(f"the community's thread is not stored where expected: {obj}")
    obj.unlink()
    (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
    (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not obj.exists():
        time.sleep(1)
    refused = [line for line in xeno.log().splitlines()
               if later["id"] in line and '"queue.object-request"' in line and '"rejected"' in line]
    if refused or not obj.exists():
        raise AssertionError(f"the community's thread asked for again was not stored back: {refused[:1]}")


def group_menu_post(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The web UI's Group menu lists the groups the reader follows; a post
    sent with one chosen is that group's, as a titled public Page, with no
    address in the text written but a cc line at its end, whatever
    visibility was asked.  A group the reader
    does not follow is refused."""
    forum = stub.actor_id("forum")
    status, _, _ = http_json("GET", f"{xeno.base}/api/v1/dasyure/groups/followed",
                             {"Host": xeno.host, "Accept": "application/json"})
    if status != 401:
        raise AssertionError(f"the followed groups answer {status} to nobody, not 401")
    status, groups = xeno.api("GET", "/api/v1/dasyure/groups/followed", token)
    if status != 200 or not any(g.get("id") == forum and g.get("acct", "").startswith(f"@forum@{stub.authority_host}")
                                for g in groups):
        raise AssertionError(f"the followed groups do not list the forum: {status} {groups!r}")
    tag = f"menupost{time.time_ns()}"
    body = urllib.parse.urlencode({"status": f"Menu {tag}\n\nthe body", "visibility": "direct",
                                   "dasyure_group": forum})
    status, _ = xeno.api("POST", "/api/v1/statuses", token, body)
    if status != 200:
        raise AssertionError(f"post to the group chosen in the menu: {status}")
    deadline = time.monotonic() + 30
    found = []
    while time.monotonic() < deadline and not found:
        found = [item for item in stub.received("Create", actor=xeno.actor)
                 if tag in json.dumps(item.get("activity", {}))]
        time.sleep(0.5)
    if not found:
        raise AssertionError("the group chosen in the menu never received the post")
    obj = found[-1]["activity"].get("object", {})
    if (obj.get("type") != "Page" or obj.get("name") != f"Menu {tag}" or obj.get("audience") != forum
            or forum not in obj.get("to", []) or PUBLIC not in obj.get("to", [])):
        raise AssertionError(f"not a public titled Page for the group: {obj.get('type')!r} {obj.get('name')!r} "
                             f"{obj.get('audience')!r} {obj.get('to')!r}")
    # The text the reader wrote carries no address; the group is named
    # once, in the cc line at the end.
    footer = f'<p><small>cc: <span class="h-card"><a href="{forum}"'
    content = obj.get("content", "")
    if content.count(footer) != 1 or "@forum" in content.split(footer)[0]:
        raise AssertionError(f"the group's address is not only in one cc line: {content!r}")
    body = urllib.parse.urlencode({"status": f"Nope {tag}", "dasyure_group": stub.actor_id("nogroup")})
    status, _ = xeno.api("POST", "/api/v1/statuses", token, body)
    if status != 422:
        raise AssertionError(f"a group the reader does not follow answers {status}, not 422")


def follow_requests(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A locked account: a follow is a request, notified as one with its
    answers, counted for the apps; the reader's Reject reaches the account
    that asked, its Accept too, and either takes the request away."""
    status, _ = xeno.api("PATCH", "/api/v1/accounts/update_credentials", token, "locked=true")
    if status != 200:
        raise AssertionError(f"lock the account: {status}")
    status, found = xeno.api("GET", f"/api/v1/accounts/lookup?acct={UID}", token)
    if status != 200 or found.get("locked") is not True:
        raise AssertionError(f"the locked account reads unlocked to the apps: {status} {found.get('locked')!r}")
    if "follow_request" not in ui_notification_types():
        raise AssertionError("the web UI does not ask for follow requests among its notifications")
    tag = time.time_ns() % 100000
    askers = {}
    for role in ("refused", "taken"):
        name = f"{role}{tag}"
        stub.add_actor(name)
        follow = stub.activity(name, "Follow", xeno.actor, ident=f"{name}-follow", to=[xeno.actor], cc=[])
        code, _ = stub.deliver(name, xeno.inbox, follow)
        if code not in (200, 202):
            raise AssertionError(f"follow request of {name}: {code}")
        askers[role] = (name, follow["id"])

    def requests():
        status, items = xeno.api("GET", "/api/v1/notifications?limit=80&types[]=follow_request", token)
        return {item["account"]["acct"].split("@")[0]: item["account"]["id"]
                for item in (items if status == 200 else []) if item.get("type") == "follow_request"}
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not all(name in requests() for name, _ in askers.values()):
        time.sleep(0.5)
    found = requests()
    if not all(name in found for name, _ in askers.values()):
        raise AssertionError(f"the requests were not notified as follow requests: {found}")
    status, me = xeno.api("GET", "/api/v1/accounts/verify_credentials", token)
    if status != 200 or me.get("source", {}).get("follow_requests_count") != 2 or me.get("locked") is not True:
        raise AssertionError(f"the account does not count two requests: {status} {me.get('source')!r}")

    for role, operation, answer in (("refused", "reject", "Reject"), ("taken", "authorize", "Accept")):
        name, follow_id = askers[role]
        status, _ = xeno.api("POST", f"/api/v1/follow_requests/{found[name]}/{operation}", token, "")
        if status != 200:
            raise AssertionError(f"{operation} the request of {name}: {status}")
        def answered():
            return [item for item in stub.received(answer, actor=xeno.actor)
                    if isinstance(item["activity"].get("object"), dict)
                    and item["activity"]["object"].get("id") == follow_id]
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and not answered():
            time.sleep(0.5)
        sent = answered()
        if not sent:
            raise AssertionError(f"{name} never received the {answer} of its follow")
    status, me = xeno.api("GET", "/api/v1/accounts/verify_credentials", token)
    if status != 200 or me.get("source", {}).get("follow_requests_count") != 0:
        raise AssertionError(f"answered requests are still counted: {me.get('source')!r}")
    status, listed = xeno.api("GET", "/api/v1/follow_requests", token)
    if status != 200 or listed:
        raise AssertionError(f"answered requests are still listed: {status} {listed!r}")
    status, _ = xeno.api("PATCH", "/api/v1/accounts/update_credentials", token, "locked=false")
    if status != 200:
        raise AssertionError(f"unlock the account: {status}")


def account_expiry(xeno: Dasyure) -> None:
    """The administrator's two rules on the Retention page.  An account
    whose profile lacks a name, a bio or an avatar is removed once its
    days from creation are past, at the first run.  An account that has
    not posted is removed once its days are past counting from the day
    the rule was set, not before; one that posted since stays, and so
    does the administrator's account, whatever it lacks."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    admin = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard, "Accept": "text/html"}
    form = {**admin, "Content-Type": "application/x-www-form-urlencoded"}
    tag = time.time_ns() % 100000
    old = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 40 * 86400))
    names = {"bare": f"bare{tag}", "idle": f"idle{tag}", "writer": f"writer{tag}"}
    for uid in names.values():
        status, _, _ = http_json("POST", f"{xeno.base}/{UID}/admin/settings/users", form,
                                 urllib.parse.urlencode({"action": "create", "uid": uid}).encode())
        if status != 200:
            raise AssertionError(f"create {uid}: {status}")
        path = xeno.data / "user" / uid / "user.json"
        user = json.loads(path.read_text())
        user["published"] = old
        if uid != names["bare"]:
            user.update(name=f"Name {uid}", bio="a bio", avatar=f"{xeno.base}/static/{uid}.png")
        path.write_text(json.dumps(user))
    (xeno.data / "user" / names["writer"] / "last-post").write_text(f"{int(time.time())}\n")
    # Posts of the reader's own were made all along: the last one is noted.
    if not (xeno.data / "user" / UID / "last-post").exists():
        raise AssertionError("the administrator's posts left no last-post")

    status, _, page = http_json("GET", f"{xeno.base}/{UID}/admin/settings/retention", admin)
    if status != 200 or b'name="expiry_inactive_days"' not in page or b'name="expiry_profile_days"' not in page:
        raise AssertionError(f"the Retention page has no account rules for the administrator: {status}")
    status, _, _ = http_json("POST", f"{xeno.base}/{UID}/admin/settings/retention", form,
                             urllib.parse.urlencode({"purge_days": "0", "expiry_inactive_days": "30",
                                                     "expiry_profile_days": "30"}).encode())
    if status not in (200, 303):
        raise AssertionError(f"save the account rules: {status}")
    folder = xeno.data / "account-expiry"
    home = lambda key: xeno.data / "user" / names[key]
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and not (
            (folder / "inactivity.last-run").exists() and (folder / "incomplete-profile.last-run").exists()
            and not home("bare").exists()):
        time.sleep(0.5)
    if home("bare").exists():
        raise AssertionError("an account without a name and a bio after its days was not removed")
    if not home("idle").exists() or not home("writer").exists():
        raise AssertionError("an account was removed for not posting before the rule's days from when it was set")

    # Forty days later, as far as the rule knows: the next run removes who
    # has not posted, and nobody else.
    days, since = (folder / "inactivity").read_text().split()
    (folder / "inactivity").write_text(f"{days} {int(since) - 40 * 86400}\n")
    for marker in ("inactivity.last-run", "incomplete-profile.last-run"):
        (folder / marker).unlink()
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and home("idle").exists():
        time.sleep(0.5)
    if home("idle").exists():
        raise AssertionError("an account that has not posted for its days was not removed")
    if not home("writer").exists():
        raise AssertionError("an account that posted was removed")
    if not (xeno.data / "user" / UID / "user.json").exists():
        raise AssertionError("the administrator's account was removed")
    log = xeno.log()
    for key, rule in (("bare", "incomplete-profile"), ("idle", "inactivity")):
        if not any('"user.delete"' in line and f'"reason":"{rule}"' in line and f'"uid":"{names[key]}"' in line
                   for line in log.splitlines()):
            raise AssertionError(f"no log line says {names[key]} was removed for {rule}")
    status, _, _ = http_json("GET", f"{xeno.base}/{names['idle']}", {"Host": xeno.host, "Accept": "application/activity+json"})
    if status != 410:
        raise AssertionError(f"a removed account answers {status}, not 410")

    status, _, _ = http_json("POST", f"{xeno.base}/{UID}/admin/settings/retention", form,
                             urllib.parse.urlencode({"purge_days": "0", "expiry_inactive_days": "0",
                                                     "expiry_profile_days": "0"}).encode())
    if status not in (200, 303) or (folder / "inactivity").exists() or (folder / "incomplete-profile").exists():
        raise AssertionError(f"the account rules were not switched off: {status}")


def stats_page(xeno: Dasyure) -> None:
    """The administrator's Stats page shows its lights, and the traffic of
    this run in its charts; an account that is not the administrator has
    no such entry and is refused at the address."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    admin = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
             "Accept": "text/html"}
    status, _, page = http_json("GET", f"{xeno.base}/{UID}/admin/settings/stats", admin)
    text = page.decode("utf-8", "replace")
    if status != 200:
        raise AssertionError(f"stats page: {status}")
    for marker in ("Inbound, last hour", "Errors this hour", "Oldest waiting job",
                   "Outbound failed, last hour", "Duplicates, last hour", "Free disk",
                   "Homes standing still", "<svg", "Spool by state", 'http-equiv="refresh"'):
        if marker not in text:
            raise AssertionError(f"the stats page lacks {marker!r}")
    if not re.search(r"accepted [1-9]", text):
        raise AssertionError("the stats page counted no inbound activity in this run")
    if "statistics could not be read" in text:
        raise AssertionError("the stats page failed to render")
    # The Memory chart: a sample at every start, kept on disk, so the
    # process before upgrade_into_lanes' restart is still on it.
    chart = re.search(r'aria-label="Memory" data-samples="(\d+)" data-starts="(\d+)"', text)
    if not chart:
        raise AssertionError("the stats page lacks the Memory chart")
    samples, starts = int(chart.group(1)), int(chart.group(2))
    on_disk = (xeno.data / "stats" / "memory.txt").read_text().splitlines()
    if samples < 2 or starts < 2 or sum(line.endswith("\tstart") for line in on_disk) < 2:
        raise AssertionError(f"the Memory chart lost the samples before the restart: {samples} samples, "
                             f"{starts} starts, {len(on_disk)} lines on disk")
    if "<polyline" not in text and "<circle" not in text:
        raise AssertionError("the Memory chart draws no sample")

    plain = f"statsplain{time.time_ns() % 100000}"
    form = urllib.parse.urlencode({"action": "create", "uid": plain}).encode()
    status, _, answer = http_json(
        "POST", f"{xeno.base}/{UID}/admin/settings/users",
        {**admin, "x-instance-ui": "1", "Content-Type": "application/x-www-form-urlencoded"}, form)
    found = re.search(r"The password is (\S+) --", answer.decode("utf-8", "replace"))
    if status != 200 or not found:
        raise AssertionError(f"create a second account: {status}")
    other = base64.b64encode(f"{plain}:{html.unescape(found.group(1))}".encode()).decode()
    headers = {"Host": xeno.host, "Authorization": f"Basic {other}", "Cookie": xeno.guard,
               "Accept": "text/html"}
    status, _, _ = http_json("GET", f"{xeno.base}/{plain}/admin/settings/stats", headers)
    if status == 200:
        raise AssertionError("an account that is not the administrator opened the stats page")
    status, _, page = http_json("GET", f"{xeno.base}/{plain}/admin/settings/profile", headers)
    if status != 200 or b"/admin/settings/stats" in page:
        raise AssertionError(f"the stats entry shows to an account that is not the administrator: {status}")


def group_moderation(xeno: Dasyure, stub: PeerStub) -> None:
    """What a community decides reaches the Groups page.  When it stops
    letting members post, Lemmy sends an Update of the Group and the page
    says so; when a moderator bans the reader, Lemmy sends a Block whose
    target is the community, and the community is left."""
    page_url = f"{xeno.base}/{UID}/admin/settings/groups"
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    ui = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard}
    forum = stub.actor_id("forum")

    def page() -> str:
        status, _, body = http_json("GET", page_url, {**ui, "Accept": "text/html"})
        return body.decode("utf-8", "replace") if status == 200 else ""

    def wait(condition, what: str) -> None:
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and not condition():
            time.sleep(0.5)
        if not condition():
            raise AssertionError(what)

    if forum not in page():
        raise AssertionError("the forum is not followed before moderation")
    stub.actors["forum"]["postingRestrictedToMods"] = True
    updated = dict(stub.actors["forum"])
    code, _ = stub.deliver("forum", xeno.inbox,
                           stub.activity("forum", "Update", updated,
                                         ident=f"forum-update-{time.time_ns()}"))
    if code not in (200, 202):
        raise AssertionError(f"forum update: {code}")
    wait(lambda: "moderators only" in page(),
         "the Groups page does not say the forum is now for moderators only")

    # A moderator's ban sent straight to the user leaves nothing: anybody
    # signed up on the forum's host could send one.  The forum announcing
    # it does.
    ban = stub.activity("alice", "Block", xeno.actor, ident=f"forum-ban-{time.time_ns()}",
                        to=[xeno.actor], cc=[forum])
    ban["target"] = forum
    start = time.time() - 1
    code, _ = stub.deliver("alice", xeno.inbox, ban)
    if code not in (200, 202):
        raise AssertionError(f"forum ban: {code}")
    wait(lambda: any(item.get("activity-id") == ban["id"] and item.get("info") == "block"
                     and item.get("reason") == "target-not-a-community-ban"
                     for item in log_lines_since(start)),
         "a member's ban was not refused")
    if forum not in page():
        raise AssertionError("a ban sent by a member, not by the forum, left the forum")
    announce = stub.activity("forum", "Announce", ban, ident=f"forum-ban-announce-{time.time_ns()}",
                             to=[xeno.actor], cc=[f"{forum}/followers"])
    code, _ = stub.deliver("forum", xeno.inbox, announce)
    if code not in (200, 202):
        raise AssertionError(f"forum's announce of the ban: {code}")
    wait(lambda: forum not in page(), "the forum's announce of a ban did not leave it")


def group_crosspost(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A new post that mentions two communities is two posts, one in each:
    a Lemmy post lives in the one community its audience names, and another
    community sent the same post files it under the first."""
    economia, forum = stub.actor_id("economia"), stub.actor_id("forum")
    tag = f"crosspost{time.time_ns()}"
    text = urllib.parse.quote(f"Titolo {tag}\n\n@economia@{stub.authority} @forum@{stub.authority} il corpo")
    status, _ = xeno.api("POST", "/api/v1/statuses", token, f"status={text}&visibility=public&language=it")
    if status != 200:
        raise AssertionError(f"crosspost: {status}")
    deadline = time.monotonic() + 30
    posts = {}
    while time.monotonic() < deadline and len(posts) < 2:
        for item in stub.received("Create", actor=xeno.actor):
            obj = item["activity"].get("object", {})
            if isinstance(obj, dict) and tag in json.dumps(obj):
                posts[obj.get("id")] = obj
        time.sleep(0.5)
    if len(posts) != 2:
        raise AssertionError(f"two communities, {len(posts)} posts: {sorted(posts)}")
    audiences = sorted(obj.get("audience") for obj in posts.values())
    if audiences != sorted([economia, forum]):
        raise AssertionError(f"the posts are not one per community: {audiences}")
    for obj in posts.values():
        other = forum if obj["audience"] == economia else economia
        addressed = obj.get("to", []) + obj.get("cc", [])
        if obj.get("type") != "Page" or obj.get("name") != f"Titolo {tag}":
            raise AssertionError(f"not a titled Page: {obj.get('type')!r} {obj.get('name')!r}")
        if obj["audience"] not in addressed or other in addressed:
            raise AssertionError(f"the post for {obj['audience']} is addressed to {addressed}")


def lemmy_reads(xeno: Dasyure, stub: PeerStub) -> None:
    """Everything sent to a community has the shape Lemmy 0.19.11 reads.
    Lemmy refuses a field of the wrong type with a 400 that names nothing;
    lemmy_shape holds its structs, checked first against Lemmy's examples."""
    lemmy_shape.self_test()
    groups = {stub.actor_id(name) for name, actor in stub.actors.items() if actor.get("type") == "Group"}

    def addressed(activity) -> bool:
        if not isinstance(activity, dict):
            return isinstance(activity, str) and activity in groups
        for field in ("to", "cc", "audience", "object"):
            value = activity.get(field)
            for item in value if isinstance(value, list) else [value]:
                if (item in groups if isinstance(item, str)
                        else field == "object" and addressed(item)):
                    return True
        return False

    with stub.lock:
        received = list(stub.inbox)
    sent = [item["activity"] for item in received
            if item["activity"].get("actor") == xeno.actor and addressed(item["activity"])]
    kinds = {activity.get("type") for activity in sent}
    if not {"Follow", "Create"} <= kinds:
        raise AssertionError(f"too little reached the communities to judge: {sorted(map(str, kinds))}")
    refused = []
    for activity in sent:
        try:
            lemmy_shape.check(activity)
        except lemmy_shape.Shape as reason:
            refused.append(f"{activity.get('type')} {activity.get('id')}: {reason}")
    if refused:
        raise AssertionError("Lemmy would refuse:\n  " + "\n  ".join(refused))


def account_lists(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The Import / export settings page: each list comes out as
    Mastodon's CSV, and following, muted and blocked go back in -- one
    job per line, run by the spool, counted on the page."""
    page = f"{xeno.base}/{UID}/admin/settings/import-export"
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    ui = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard}

    def get(url: str) -> tuple[int, dict, str]:
        status, headers, body = http_json("GET", url, {**ui, "Accept": "text/html"})
        return status, headers, body.decode("utf-8", "replace")

    def upload(name: str, text: str) -> None:
        boundary = f"smoke{time.time_ns()}"
        body = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"list_csv\"; "
                f"filename=\"{name}.csv\"\r\nContent-Type: text/csv\r\n\r\n{text}\r\n"
                f"--{boundary}--\r\n").encode()
        status, _, answer = http_json(
            "POST", f"{page}/{name}",
            {**ui, "Content-Type": f"multipart/form-data; boundary={boundary}"}, body)
        if status != 303:
            raise AssertionError(f"import {name}: {status} {answer[:200]!r}")

    def relationship(name: str) -> dict:
        status, found = xeno.api("GET", f"/api/v2/search?q={name}@{stub.authority}&type=accounts&resolve=true", token)
        if status != 200 or not found.get("accounts"):
            raise AssertionError(f"cannot resolve {name}: {status} {found!r}")
        status, rel = xeno.api("GET", f"/api/v1/accounts/relationships?id={found['accounts'][0]['id']}", token)
        if status != 200 or not rel:
            raise AssertionError(f"relationship of {name}: {status} {rel!r}")
        return rel[0]

    def until(what: str, check, timeout: float = 30) -> None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if check():
                return
            time.sleep(0.3)
        raise AssertionError(f"account lists: {what}")

    status, _, html = get(page)
    if status != 200 or "Import / export" not in html:
        raise AssertionError(f"import/export page: {status}")

    # mallory was blocked by hand a moment ago; alice is followed.
    exports = {}
    for name in ("followers", "following", "muted", "blocked"):
        status, headers, text = get(f"{page}/{name}.csv")
        disposition = next((v for k, v in headers.items() if k.lower() == "content-disposition"), "")
        if status != 200 or f'filename="{name}.csv"' not in disposition:
            raise AssertionError(f"export {name}: {status} {disposition!r}")
        exports[name] = text
    if f"mallory@{stub.authority}" not in exports["blocked"].splitlines():
        raise AssertionError(f"blocked export misses mallory: {exports['blocked']!r}")
    if not exports["following"].startswith("Account address,Show boosts,"):
        raise AssertionError(f"following export has no header: {exports['following']!r}")
    if not any(line.startswith(f"alice@{stub.authority},") for line in exports["following"].splitlines()):
        raise AssertionError(f"following export misses alice: {exports['following']!r}")
    if not exports["muted"].startswith("Account address,Hide notifications"):
        raise AssertionError(f"muted export has no header: {exports['muted']!r}")
    # The table goes out as it is.
    status, _, table = get(f"{page}/policy.csv")
    if status != 200 or not any(line.startswith(f"mallory@{stub.authority},None,")
                                for line in table.splitlines()):
        raise AssertionError(f"the policy table export misses mallory's row: {status} {table!r}")
    status, _, _ = get(f"{page}/nobody.csv")
    if status != 404:
        raise AssertionError(f"an unknown list answered {status}")

    upload("blocked", f"ivan@{stub.authority}\r\nnot an account\r\n")
    upload("muted", f"Account address,Hide notifications\nkim@{stub.authority},true\n")
    upload("following", f"Account address,Show boosts,Notify on new posts,Languages\n"
                        f"judy@{stub.authority},false,false,\n")
    judy = stub.actor_id("judy")
    until("the imported follow never reached judy",
          lambda: any(item["activity"].get("object") == judy
                      for item in stub.received("Follow", actor=xeno.actor)))
    until("ivan was not blocked", lambda: relationship("ivan").get("blocking"))
    # An imported mute is Slow, as a mute from a client app: muted, not
    # blocked (doc/flags-five-levels.md).
    until("kim was not muted", lambda: relationship("kim").get("muting")
          and not relationship("kim").get("blocking"))
    # Each list's last import is counted on the page, and a line that is
    # not an account is shown with its number rather than dropped.
    until("the page did not count the imports",
          lambda: get(page)[2].count("1 accounts &mdash; 1 done, 0 failed, 0 still running") == 3)
    if "line 2, not an account: not an account" not in get(page)[2]:
        raise AssertionError("the page does not show the line that was not an account")
    # Followers cannot be brought back: nobody can be made to follow.
    status, _, _ = http_json("POST", f"{page}/followers", {**ui, "Content-Type": "text/plain"}, b"x")
    if status != 404:
        raise AssertionError(f"importing followers answered {status}")
    status, _, text = get(f"{page}/blocked.csv")
    if f"ivan@{stub.authority}" not in text.splitlines():
        raise AssertionError(f"an imported block is missing from the export: {text!r}")


def blocked_actor_cases(xeno: Dasyure, stub: PeerStub, name: str, label: str, target_uri: str, settle: int,
                        already: int = 0) -> dict:
    """Nothing a blocked actor sends reaches Home or Notifications: post,
    reply with mention, like, boost, follow.  Its target status keeps its
    counters at zero.

    Both blocks here are on an *account*, not on its instance.

    Nothing is refused at the door, hand-placed block or automatic:
    every delivery is taken in and the row stops it after validation."""
    addressed = 202
    ts = time.time_ns()
    pause = {"pause_ms": settle}
    post = stub.note(name, f"blocked post {label}-post-{ts}", ident=f"{label}-post-{ts}")
    mention = stub.note(name, f"@loginuser blocked mention {label}-mention-{ts}", ident=f"{label}-mention-{ts}",
                        in_reply_to=target_uri)
    mention["to"] = [PUBLIC, xeno.actor]
    mention["tag"] = [{"type": "Mention", "href": xeno.actor, "name": "@loginuser"}]
    return {f"blocked_{label}_is_silent": [
        s2s_step(xeno, stub, name, stub.activity(name, "Create", post, ident=f"{label}-create-{ts}")),
        s2s_step(xeno, stub, name, stub.activity(name, "Create", mention, ident=f"{label}-create-mention-{ts}",
                                                 to=[PUBLIC, xeno.actor])),
        s2s_step(xeno, stub, name, stub.activity(name, "Like", target_uri, ident=f"{label}-like-{ts}", to=[xeno.actor], cc=[]),
                 status=addressed),
        s2s_step(xeno, stub, name, stub.activity(name, "Announce", target_uri, ident=f"{label}-announce-{ts}")),
        s2s_step(xeno, stub, name, stub.activity(name, "Follow", xeno.actor, ident=f"{label}-follow-{ts}", to=[xeno.actor], cc=[]),
                 status=addressed),
        pause,
        home_contains(f"{label}-post-{ts}", present=False),
        home_contains(f"{label}-mention-{ts}", present=False),
        home_entry(target_uri, ".[0].favourites_count == 0 and .[0].reblogs_count == 0 and .[0].replies_count == 0"),
        no_notification_from(name, already),
    ]}


def build_cases(xeno: Dasyure, stub: PeerStub, local_uris: list, local_id: str, settle: int) -> dict:
    """local_uris: one local status per counter case, so parallel sessions
    never share a target."""
    (local_uri, like_uri, boost_uri, reply_uri, undo_uri, unboost_uri,
     react_uri, hate_uri, unhate_uri) = local_uris
    alice = stub.actor_id("alice")
    mallory = stub.actor_id("mallory")
    ts = time.time_ns()
    note = stub.note("alice", f"hello from alice smoke-create-{ts}", ident=f"note-{ts}")
    original = stub.note("alice", f"draft smoke-original-{ts}", ident=f"original-{ts}")
    updated = dict(original, content=f"<p>edited smoke-update-{ts}</p>", updated=original["published"])
    reply = stub.note("alice", f"reply smoke-reply-{ts}", ident=f"reply-{ts}", in_reply_to=reply_uri)
    gone = stub.note("alice", f"bye smoke-delete-{ts}", ident=f"gone-{ts}")
    unsaid = stub.note("alice", f"@loginuser unsaid smoke-unsaid-{ts}", ident=f"unsaid-{ts}")
    unsaid["to"] = [PUBLIC, xeno.actor]
    unsaid["tag"] = [{"type": "Mention", "href": xeno.actor, "name": "@loginuser"}]
    login = {"pause_ms": 1}  # C2S reads carry the bearer token; no per-session login
    pause = {"pause_ms": settle}
    cases = {
        "s2s_create_note_reaches_home": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Create", note, ident=f"create-{ts}")),
            pause, login, home_contains(f"smoke-create-{ts}")],
        "s2s_update_note_edits_home": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Create", original, ident=f"create-original-{ts}")),
            pause,
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Update", updated, ident=f"update-{ts}")),
            {"pause_ms": settle * 2}, login, home_contains(f"smoke-update-{ts}")],
        "s2s_delete_note_removes_from_home": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Create", gone, ident=f"create-gone-{ts}")),
            pause,
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Delete",
                     {"id": gone["id"], "type": "Tombstone"}, ident=f"delete-{ts}")),
            {"pause_ms": settle * 2}, login, home_contains(f"smoke-delete-{ts}", present=False)],
        # A notification is keyed by the Create that caused it, not by the
        # status it shows; the Delete of that status must still take it
        # away, or it stays for good pointing at a post that answers 404.
        "s2s_delete_note_removes_its_mention": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Create", unsaid, ident=f"create-unsaid-{ts}",
                                                        to=[PUBLIC, xeno.actor])),
            pause, login,
            notification_count('.type == "mention" and (.status.uri // "") == $uri', 1, uri=unsaid["id"]),
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Delete",
                     {"id": unsaid["id"], "type": "Tombstone"}, ident=f"delete-unsaid-{ts}")),
            {"pause_ms": settle * 2},
            notification_count('(.status.uri // "") == $uri', 0, uri=unsaid["id"])],
        # A search goes out to other servers only when it is told to
        # resolve; without that it answers from what is already here.
        "c2s_search_reaches_out_only_when_asked": [
            {"path": f"/api/v2/search?q=zoe%40{stub.authority}&type=accounts&resolve=false",
             "accept": "application/json", "status": 200, "headers": BEARER,
             "json_check": "($response.accounts | length) == 0"},
            {"path": f"/api/v2/search?q=zoe%40{stub.authority}&type=accounts&resolve=true",
             "accept": "application/json", "status": 200, "headers": BEARER,
             "json_check": "($response.accounts | length) == 1"}],
        "s2s_like_counts_on_local_status": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Like", like_uri, ident=f"like-{ts}",
                                                        to=[xeno.actor], cc=[])),
            pause, login, home_entry(like_uri, '.[0].favourites_count >= 1 and (.[0].instance_starred_by | length >= 1)')],
        # The hate button federates a Dislike; an inbound one moves the
        # counter and the membership array exactly as a Like does.
        "s2s_dislike_counts_on_local_status": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Dislike", hate_uri, ident=f"dislike-{ts}",
                                                        to=[xeno.actor], cc=[])),
            pause, login, home_entry(hate_uri, '.[0].dislikes_count >= 1 and (.[0].instance_disliked_by | length >= 1)')],
        "s2s_undo_dislike_clears_the_counter": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Dislike", unhate_uri, ident=f"dislike-undo-{ts}",
                                                       to=[xeno.actor], cc=[])),
            pause,
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Undo",
                     stub.activity("alice", "Dislike", unhate_uri, ident=f"dislike-undo-{ts}"),
                     ident=f"undo-dislike-{ts}", to=[xeno.actor], cc=[])),
            {"pause_ms": settle * 2}, login,
            home_entry(unhate_uri, '(.[0].instance_disliked_by | length) == 0')],
        "s2s_announce_counts_on_local_status": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Announce", boost_uri, ident=f"announce-{ts}")),
            pause, login, home_entry(boost_uri, '.[0].reblogs_count >= 1')],
        "s2s_reply_counts_on_local_status": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Create", reply, ident=f"create-reply-{ts}",
                                                        to=[PUBLIC, xeno.actor])),
            pause, login, home_entry(reply_uri, '.[0].replies_count >= 1')],
        "s2s_undo_like_uncounts": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Like", undo_uri, ident=f"like-undo-{ts}", to=[xeno.actor], cc=[])),
            pause, home_entry(undo_uri, '.[0].favourites_count == 1'),
            notification_count('.type == "favourite" and (.status.uri // "") == $uri', 1, uri=undo_uri),
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Undo",
                     stub.activity("alice", "Like", undo_uri, ident=f"like-undo-{ts}", to=[xeno.actor], cc=[]),
                     ident=f"undo-like-{ts}", to=[xeno.actor], cc=[])),
            pause, login, home_entry(undo_uri, '.[0].favourites_count == 0'),
            # the like is taken back, and so is the notice of it
            notification_count('.type == "favourite" and (.status.uri // "") == $uri', 0, uri=undo_uri)],
        # A boost notice is keyed by the Announce but bound to the boosted
        # status: taking the boost back must find it by the Announce alone.
        "s2s_undo_announce_removes_the_notice": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Announce", unboost_uri, ident=f"announce-undo-{ts}")),
            pause, login,
            notification_count('.type == "reblog" and (.status.uri // "") == $uri', 1, uri=unboost_uri),
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Undo",
                     stub.activity("alice", "Announce", unboost_uri, ident=f"announce-undo-{ts}"),
                     ident=f"undo-announce-{ts}")),
            {"pause_ms": settle * 2}, login,
            notification_count('.type == "reblog" and (.status.uri // "") == $uri', 0, uri=unboost_uri)],
        "s2s_emojireact_block_flag_move_are_accepted": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "EmojiReact", react_uri, ident=f"react-{ts}",
                                                        to=[xeno.actor], cc=[]) | {"content": "👍"}),
            # mallory is blocked by hand by the time these run.  Nothing
            # is refused at the door: her Block and her Flag are taken in
            # (202) and the row decides after validation.  EmojiReact and
            # Move below come from alice and are accepted, which is what
            # this case is really about.
            s2s_step(xeno, stub, "mallory", stub.activity("mallory", "Block", xeno.actor, ident=f"block-{ts}",
                                                          to=[xeno.actor], cc=[])),
            s2s_step(xeno, stub, "mallory", stub.activity("mallory", "Flag", [xeno.actor, local_uri],
                                                          ident=f"flag-{ts}", to=[xeno.actor], cc=[]) | {"content": "spam"}),
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Move", alice, ident=f"move-{ts}",
                                                        to=[xeno.actor], cc=[]) | {"target": mallory})],
        # An unfollow and a block are told to the reader in the web UI,
        # with who did it; clients that do not know the types skip them.
        "s2s_unfollow_and_block_reach_the_web_ui": [
            s2s_step(xeno, stub, "quinn", stub.activity("quinn", "Follow", xeno.actor, ident=f"quinn-follow-{ts}",
                                                        to=[xeno.actor], cc=[])),
            pause,
            s2s_step(xeno, stub, "quinn", stub.activity("quinn", "Undo",
                     stub.activity("quinn", "Follow", xeno.actor, ident=f"quinn-follow-{ts}", to=[xeno.actor], cc=[]),
                     ident=f"quinn-unfollow-{ts}", to=[xeno.actor], cc=[])),
            pause,
            s2s_step(xeno, stub, "quinn", stub.activity("quinn", "Block", xeno.actor, ident=f"quinn-block-{ts}",
                                                        to=[xeno.actor], cc=[])),
            pause, login,
            ui_notification_count('.type == "unfollow" and ((.account.acct // "") | contains("quinn"))', 1),
            ui_notification_count('.type == "block" and ((.account.acct // "") | contains("quinn"))', 1)],
        # From rhea, whom nobody else uses: a Reject now ends the follow it
        # answers, and from alice it unfollowed her under the sessions that
        # run in parallel and still expect her posts at home.
        "s2s_reject_of_a_follow_is_accepted": [
            s2s_step(xeno, stub, "rhea", stub.activity("rhea", "Reject",
                     {"type": "Follow", "actor": xeno.actor, "object": stub.actor_id("rhea"),
                      "id": f"{xeno.base}/never"},
                     ident=f"reject-{ts}", to=[xeno.actor], cc=[]))],
        "s2s_bad_digest_is_rejected": [
            s2s_step(xeno, stub, "alice", stub.activity("alice", "Create", note, ident=f"create-bad-{ts}"),
                     status=401) | {"headers": {"Digest": "SHA-256=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}}],
        "s2s_unsigned_delivery_is_rejected": [
            {"path": "/inbox", "method": "POST", "status": 401, "accept": "application/activity+json",
             "headers": {"Content-Type": "application/activity+json"},
             "body": json.dumps(stub.activity("alice", "Create", note, ident=f"create-unsigned-{ts}"))}],
        "c2s_post_status_and_read_back": [
            login,
            {"path": "/api/v1/statuses", "method": "POST", "status": 200,
             "accept": "application/json",
             "headers": {"Content-Type": "application/x-www-form-urlencoded", **BEARER},
             "body": f"status=c2s%20smoke-post-{ts}&visibility=public",
             "json_check": '$response | type == "object" and (.content | contains("smoke-post"))'},
            pause, home_contains(f"smoke-post-{ts}")],
    }
    # The bad-digest case must keep the good signature but a wrong Digest.
    bad = cases["s2s_bad_digest_is_rejected"][0]
    good = s2s_step(xeno, stub, "alice", json.loads(bad["body"]))
    bad["headers"] = dict(good["headers"], Digest="SHA-256=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
    return cases


CORPUS = ROOT / "corpus"


def awaited(cases: dict) -> dict:
    """Every C2S check that follows a pause is made once what it looks for
    is there: how long a delivery takes depends on the machine, so no fixed
    pause is enough.  The pause stays, for the checks that nothing came."""
    for steps in cases.values():
        waiting = False
        for step in steps:
            if "pause_ms" in step:
                waiting = True
            elif step.get("method", "GET") != "GET":
                waiting = False
            elif waiting and step.get("headers") == BEARER and (
                    {"json_check", "body_contains", "body_excludes"} & step.keys()):
                step["await"] = True
    return cases


def corpus_sessions(xeno: Dasyure, stub: PeerStub, targets: dict, settle: int) -> dict:
    """The recorded peer conversations replayed against Dasyure, one
    parallel session per recorded activity: the peer's user becomes a stub
    actor, every activity gets its own local target status (so counters
    never interfere), the body shape and the peer's signature header set
    are kept, and one settle pause precedes the C2S check.  Update and
    Delete carry their own Create first."""
    from record_peers import PEERS
    sessions = {}
    pause = {"pause_ms": settle}
    for peer in sorted(p.name for p in CORPUS.iterdir() if (p / "s2s").is_dir()):
        items = [json.loads(f.read_text()) for f in sorted((CORPUS / peer / "s2s").glob("*.json"))]
        if not items or peer not in targets:
            continue
        spec = PEERS[peer]
        actor_name = f"{peer}-{spec['uid']}"
        follow = next((i for i in items if i["activity"].get("type") == "Follow"), None)
        peer_actor = follow["activity"]["actor"] if follow else f"https://{spec['host']}/{spec['uid']}"
        recorded_stub = re.search(r"https://localhost\.localdomain:\d+", "".join(i["raw"] for i in items))
        recorded_stub = recorded_stub.group(0) if recorded_stub else "https://localhost.localdomain:0"
        creates = {i["activity"]["object"]["id"]: i for i in items
                   if i["activity"].get("type") == "Create" and isinstance(i["activity"].get("object"), dict)}

        def rewritten(item, target, salt):
            raw = item["raw"]
            raw = re.sub(re.escape(recorded_stub) + r"/objects/[^\"\s]+", target, raw)
            raw = raw.replace(recorded_stub + "/actors/alice", xeno.actor).replace(recorded_stub, xeno.base)
            raw = raw.replace(peer_actor, stub.actor_id(actor_name)).replace(f"https://{spec['host']}", stub.base)
            # every session replays into fresh identities: ids get a per-session salt
            raw = raw.replace(stub.base + "/", f"{stub.base}/{salt}/")
            for kept in ("actors", "followers", "following", "inbox"):  # identities stay where the stub serves them
                raw = raw.replace(f"{stub.base}/{salt}/{kept}/", f"{stub.base}/{kept}/")
            body = raw.strip()  # VJM trims the body it sends; sign what it sends
            activity = json.loads(body)
            obj = activity.get("object")
            if isinstance(obj, dict) and isinstance(obj.get("id"), str) and obj["id"].startswith(stub.base):
                stub.add_object(obj)
            params = dict(re.findall(r'([a-zA-Z]+)="([^"]*)"', item["headers"].get("signature", "")))
            shape = {"signed_names": params.get("headers", "(request-target) host date digest"),
                     "content_type": item["headers"].get("content-type", "application/activity+json")}
            headers = stub.signed_headers(actor_name, "POST", "/inbox", xeno.host, body.encode(), **shape)
            return activity, {"path": "/inbox", "method": "POST", "status": 202, "body": body,
                              "accept": "application/activity+json", "headers": headers}

        for index, item in enumerate(items):
            kind = item["activity"].get("type")
            if kind == "Accept" or index >= len(targets[peer]):
                continue  # the peer answering our follow; Dasyure's Accept is checked on the stub
            target = targets[peer][index]
            salt = f"replay{index}"
            steps = []
            obj_rec = item["activity"].get("object")
            # Update/Delete need the post they act on: replay its Create first
            if kind in ("Update", "Delete"):
                ref = obj_rec if isinstance(obj_rec, str) else (obj_rec or {}).get("id", "")
                if ref in creates:
                    _, create_step = rewritten(creates[ref], target, salt)
                    steps += [create_step, pause]
            activity, step = rewritten(item, target, salt)
            steps.append(step)
            obj = activity.get("object")
            content = obj.get("content", "") if isinstance(obj, dict) else ""
            marker = re.search(r"corpus-[a-z]+-\d+", content)
            if kind == "Create" and marker and not (isinstance(obj, dict) and obj.get("inReplyTo")):
                steps += [pause, home_contains(marker.group(0))]
            elif kind == "Create" and isinstance(obj, dict) and obj.get("inReplyTo"):
                steps += [pause, home_entry(target, ".[0].replies_count >= 1")]
            elif kind == "Like":
                steps += [pause, home_entry(target, ".[0].favourites_count >= 1")]
            elif kind == "Announce":
                steps += [pause, home_entry(target, ".[0].reblogs_count >= 1")]
            elif kind == "Undo" and isinstance(obj, dict) and obj.get("type") in ("Like", "Announce"):
                steps += [pause, home_entry(target, ".[0].favourites_count == 0 and .[0].reblogs_count == 0")]
            elif kind == "Update" and marker:
                steps += [{"pause_ms": settle * 2}, home_contains(marker.group(0))]
            elif kind == "Delete":
                deleted = obj if isinstance(obj, str) else (obj or {}).get("id", "")
                # By the text, not jq: see home_contains.  The server
                # writes compact JSON and leaves "/" unescaped.
                steps += [{"pause_ms": settle * 2}, {"path": "/api/v1/timelines/home?limit=80", "accept": "application/json",
                                  "status": 200, "headers": BEARER,
                                  "body_excludes": [f'"uri":"{deleted}"']}]
            sessions[f"corpus_{peer}_{index:02d}_{kind.lower()}"] = steps
    return sessions


C2S_SKIP = {"apps", "token", "login", "webfinger", "actor"}  # OAuth and S2S steps, not client calls


def shape_check(recorded) -> dict:
    """jq: Dasyure's response has at least the keys the real peer returned."""
    if isinstance(recorded, dict):
        keys = ",".join(sorted(recorded))
        check = '($response | type) == "object" and (($keys | split(",")) - ($response | keys)) == []'
    elif isinstance(recorded, list):
        keys = ",".join(sorted(recorded[0])) if recorded and isinstance(recorded[0], dict) else ""
        check = ('($response | type) == "array" and (($response | length) == 0 or '
                 '(($keys | split(",")) - ($response[0] | keys)) == [])')
    else:
        return {}
    return {"json_args": {"keys": keys}, "json_check": check}


def common_keys(peers_exchanges: dict) -> dict:
    """label -> keys returned by every Mastodon-API peer that recorded it:
    the core a client can rely on, not one implementation's extras."""
    result = {}
    for exchanges in peers_exchanges.values():
        for e in exchanges:
            body = e["response"]
            if isinstance(body, list):
                body = body[0] if body and isinstance(body[0], dict) else None
            if not isinstance(body, dict):
                continue
            keys = set(body)
            result[e["label"]] = keys if e["label"] not in result else result[e["label"]] & keys
    return result


def c2s_corpus_sessions(xeno: Dasyure, stub: PeerStub, ids: dict, settle: int) -> dict:
    """One session per recorded Mastodon-API peer: its client calls replayed
    in order against Dasyure with the ids re-mapped, each answer checked
    for the recorded status and for the keys all recording peers returned."""
    sessions = {}
    peers_exchanges = {p.name: json.loads((p / "c2s.json").read_text())
                       for p in sorted(CORPUS.iterdir()) if (p / "c2s.json").exists()}
    peers_exchanges = {k: v for k, v in peers_exchanges.items()
                       if any(e["label"] == "post_status" for e in v)}  # Honk's API is not Mastodon's
    keys_for = common_keys(peers_exchanges)
    for peer, exchanges in peers_exchanges.items():
        by_label = {e["label"]: e for e in exchanges}
        if peer not in ids:
            continue
        recorded = {}  # recorded peer ids -> what they become in Dasyure
        try:
            recorded[by_label["search_account"]["response"]["accounts"][0]["id"]] = ids[peer]["actor_id"]
            recorded[by_label["search_status"]["response"]["statuses"][0]["id"]] = ids[peer]["note_id"]
            recorded[by_label["post_status"]["response"]["id"]] = "${posted_id}"
            if "reply" in by_label:
                recorded[by_label["reply"]["response"]["id"]] = "${reply_id}"
        except (KeyError, IndexError):
            continue
        recorded_stub = re.search(r"localhost\.localdomain:\d+", by_label["search_account"]["path"])
        steps = []
        for exchange in exchanges:
            label = exchange["label"]
            if label in C2S_SKIP:
                continue
            path, body = exchange["path"], exchange.get("request_body") or None
            for old, new in recorded.items():
                path = path.replace(old, new)
                body = body.replace(old, new) if body else body
            if recorded_stub:
                path = path.replace(recorded_stub.group(0), stub.authority)
            path = path.replace("alice%40", ids[peer]["actor"] + "%40").replace("alice@", ids[peer]["actor"] + "@")
            path = path.replace(urllib.parse.quote(ids[peer]["recorded_note_url"], safe=""), urllib.parse.quote(ids[peer]["note_url"], safe=""))
            path = path.replace(ids[peer]["recorded_note_url"], ids[peer]["note_url"])
            step = {"path": path, "method": exchange["method"], "status": exchange["status"],
                    "accept": "application/json", "headers": dict(BEARER)}
            if body:
                step["body"] = body
                step["headers"]["Content-Type"] = exchange["request_headers"].get("Content-Type", "application/x-www-form-urlencoded")
            if label in keys_for and len([1 for v in peers_exchanges.values() if any(e["label"] == label for e in v)]) > 1:
                sample = exchange["response"]
                template = ({k: None for k in keys_for[label]} if isinstance(sample, dict)
                            else [{k: None for k in keys_for[label]}])
                step.update(shape_check(template))
            if label == "post_status":
                step["capture_json"] = {"posted_id": "$.id"}
            elif label == "reply":
                step["capture_json"] = {"reply_id": "$.id"}
            steps.append(step)

        sessions[f"c2s_{peer}"] = steps
    return sessions


NUCLEI_FAILING = ("low", "medium", "high", "critical")


def dead_instances(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A "Missing Host" row, end to end.  The register writes it after
    three days without an answer -- that arithmetic is
    dasyure_dead_instances_selftest's; here the test writes it as the
    register does: None, origin missing-host.  While it stands nothing
    goes to the host and what it sends is stopped, and the row stays;
    removed by hand, the host hears from us again.  Run after the cases, because the stub is the one
    peer every case talks to."""
    peer = stub.authority_host
    table = xeno.data / "policy"
    row = table / (hashlib.md5(peer.encode()).hexdigest() + ".json")

    def post(marker: str) -> str:
        status, posted = xeno.api("POST", "/api/v1/statuses", token,
                                  f"status={marker}&visibility=public")
        if status != 200:
            raise AssertionError(f"post {marker}: {status} {posted!r}")
        return posted["uri"]

    def delivered(marker: str) -> bool:
        return any(marker in json.dumps(item["activity"]) for item in stub.received("Create", actor=xeno.actor))

    table.mkdir(parents=True, exist_ok=True)
    row.write_text(json.dumps({"schema": 1, "target": peer, "flag": "None",
                               "origin": "missing-host", "resurrected": False,
                               "created": int(time.time()), "changed": int(time.time())}))

    # Missing: nothing is sent to it.
    silent = f"to-the-missing-{time.time_ns()}"
    silent_uri = post(silent)
    time.sleep(3)
    if delivered(silent):
        raise AssertionError("a post was delivered to a missing host")
    if '"dead-instance"' not in xeno.log():
        raise AssertionError("holding back a missing host left no line in the log")

    # It speaks: what it sends is stopped, as from any None, and the row
    # stays.
    ident = f"alive-{time.time_ns()}"
    like = stub.activity("alice", "Like", silent_uri, ident=ident, to=[xeno.actor], cc=[])
    code, _ = stub.deliver("alice", xeno.inbox, like)
    if code in (200, 202):
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and not any(
                '"verdict":"rejected"' in f.read_text().replace(" ", "")
                for f in spool_files_with(xeno, "terminal", ident)):
            time.sleep(0.5)
        if not any('"verdict":"rejected"' in f.read_text().replace(" ", "")
                   for f in spool_files_with(xeno, "terminal", ident)):
            raise AssertionError("what a missing host sent was not stopped")
    if not row.exists():
        raise AssertionError("a signed activity removed the Missing Host row")

    # Removed by hand: it hears from us again.
    row.unlink()
    heard = f"back-from-missing-{time.time_ns()}"
    post(heard)
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not delivered(heard):
        time.sleep(0.5)
    if not delivered(heard):
        raise AssertionError("a host whose row was removed was not delivered to")


def named_reply_is_no_vote(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A reply that carries a name (a Page's title) to a post that is no
    poll of ours is a reply: it shows in the thread, and the job does not
    wait for a poll to update (prod 2026-12-21: retried for hours, each
    retry an ERROR)."""
    stamp = time.time_ns()
    status, mine = xeno.api("POST", "/api/v1/statuses", token,
                            urllib.parse.urlencode({"status": f"no poll here {stamp}", "visibility": "public"}))
    if status != 200:
        raise AssertionError(f"the post to answer: {status}")
    marker = f"titled{stamp}"
    stub.add_actor(marker)
    reply = stub.note(marker, f"titled reply {stamp}", ident=f"{marker}-note", in_reply_to=mine["uri"])
    reply["name"] = f"A title {stamp}"
    reply["tag"] = [{"type": "Mention", "href": xeno.actor}]
    reply["to"] = [PUBLIC, xeno.actor]
    activity = stub.activity(marker, "Create", reply, ident=f"{marker}-create", to=[PUBLIC, xeno.actor])
    code, _ = stub.deliver(marker, xeno.inbox, activity)
    if code not in (200, 202):
        raise AssertionError(f"the titled reply: {code}")

    def shown() -> bool:
        _, thread = xeno.api("GET", f"/api/v1/statuses/{mine['id']}/context", token)
        return f"titled reply {stamp}" in json.dumps(thread)
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not shown():
        time.sleep(0.5)
    if not shown():
        raise AssertionError("a titled reply to a post that is no poll is not in the thread")
    # The reply shows before its job ends: the deferral, if any, is written
    # after, so the log is read for a while, not once.
    def waited() -> list[str]:
        return [line for line in xeno.log().splitlines()
                if '"update-question"' in line and activity["id"] in line]
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and not waited():
        time.sleep(0.5)
    if waited():
        raise AssertionError(f"a titled reply waited for a poll: {waited()[0][:300]}")


def known_stranger_gets_audience(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Audience (doc/audience.md): a server we know -- we fetched one of its
    actors -- where nobody follows the author, is followed or is mentioned,
    gets a public post at its shared inbox, best effort, once the lanes are
    at one of audience's four doors, beside the lanes; the server that took
    it becomes active.  A followers-only post
    does not go there, and the Delete of the public post does."""
    host = LANE_HOSTS[6]
    port = stub.authority.rsplit(':', 1)[1]
    name = "stranger"
    actor = f"https://{host}:{port}/actors/{name}"
    stub.actors[name] = {
        "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/security/v1"],
        "id": actor, "type": "Person", "preferredUsername": name, "name": name,
        "inbox": f"https://{host}:{port}/inbox/{name}",
        "endpoints": {"sharedInbox": f"https://{host}:{port}/inbox/{name}-shared"},
        "publicKey": {"id": actor + "#main-key", "owner": actor, "publicKeyPem": stub.public_key}}
    ident = f"stranger-{time.time_ns()}"
    note = {"id": f"https://{host}:{port}/objects/{ident}", "type": "Note", "attributedTo": actor,
            "content": "<p>hello from a server nobody here follows</p>",
            "published": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "to": [PUBLIC], "cc": [xeno.actor],
            "tag": [{"type": "Mention", "href": xeno.actor}]}
    # It mentions the local user: taken in, so the server knows it.
    activity = {"@context": "https://www.w3.org/ns/activitystreams",
                "id": f"https://{host}:{port}/activities/{ident}", "type": "Create",
                "actor": actor, "object": note, "to": [PUBLIC], "cc": [xeno.actor]}
    body = json.dumps(activity).encode()
    parts = urllib.parse.urlsplit(xeno.inbox)
    headers = sign_headers(stub.private_key, actor + "#main-key", "POST", parts.path, parts.netloc, body)
    status, _, data = http_json("POST", xeno.inbox, headers, body)
    if status not in (200, 202):
        raise AssertionError(f"the stranger's delivery was answered {status} {data[:200]!r}")
    fetched = [s for s in stub.served if s["method"] == "GET" and s["path"] == f"/actors/{name}"]
    if not fetched:
        raise AssertionError("the stranger's actor was never fetched: the server is not known")

    met = xeno.data / "audience" / "new" / host
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and not met.exists():
        time.sleep(0.5)
    if not met.exists():
        raise AssertionError(f"the stranger's server was not met: no {met}")
    shared = f"/inbox/{name}-shared"

    def arrived(path: str, marker: str, kind: str = "Create") -> bool:
        with stub.lock:
            return any(marker in item["raw"] and f'"type":"{kind}"' in item["raw"].replace('": "', '":"')
                       for item in stub.inbox if item["path"] == path)

    hidden = f"followers-only-{time.time_ns()}"
    status, posted = xeno.api("POST", "/api/v1/statuses", token, f"status={hidden}&visibility=private")
    if status != 200:
        raise AssertionError(f"post {hidden}: {status} {posted!r}")
    marker = f"for-the-audience-{time.time_ns()}"
    status, posted = xeno.api("POST", "/api/v1/statuses", token, f"status={marker}&visibility=public")
    if status != 200:
        raise AssertionError(f"post {marker}: {status} {posted!r}")
    # Its own door, but on disk: the thread is woken by the move.
    deadline = time.monotonic() + 150
    while time.monotonic() < deadline and not arrived(shared, marker):
        time.sleep(1)
    if not arrived(shared, marker):
        raise AssertionError("the public post did not reach the known server's shared inbox")
    if arrived(shared, hidden) or arrived(f"/inbox/{name}", hidden):
        raise AssertionError("a followers-only post went to a server nobody there follows")
    if arrived(f"/inbox/{name}", marker):
        raise AssertionError("audience used the actor's own inbox, not the shared one")
    active = xeno.data / "audience" / "active" / host
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and not active.exists():
        time.sleep(0.5)
    if not active.exists() or met.exists():
        raise AssertionError("the server that took the copy is not active")
    status, _ = xeno.api("DELETE", f"/api/v1/statuses/{posted['id']}", token)
    if status != 200:
        raise AssertionError(f"delete {marker}: {status}")
    deadline = time.monotonic() + 150
    while time.monotonic() < deadline and not arrived(shared, posted["uri"], "Delete"):
        time.sleep(1)
    if not arrived(shared, posted["uri"], "Delete"):
        raise AssertionError("the Delete of the public post did not reach the known server")
    if (xeno.data / "inbox").exists():
        raise AssertionError("basedir/inbox is there: the old collected inboxes are back")


def lane_follower(xeno: Dasyure, stub: PeerStub, host: str, owner: str) -> list[Path]:
    """An actor on another server who follows the local user, with an inbox
    of its own there: a public post goes to it.  Written as the server keeps
    a follower -- the actor in the object store, its copy in the user's
    followers -- so nothing is fetched.  Returns the files that make it one."""
    port = stub.authority.rsplit(':', 1)[1]
    actor = f"https://{host}:{port}/actors/{owner}"
    doc = {"@context": "https://www.w3.org/ns/activitystreams",
           "id": actor, "type": "Person", "preferredUsername": owner,
           "inbox": f"https://{host}:{port}/inbox/{owner}"}
    name = hashlib.md5(actor.encode()).hexdigest() + ".json"
    stored = xeno.data / "object" / name
    follower = xeno.data / "user" / UID / "followers" / name
    # Run alone (--only-fanout) the user may have no follower yet.
    follower.parent.mkdir(parents=True, exist_ok=True)
    stored.write_text(json.dumps(doc))
    follower.write_text(json.dumps(doc))
    return [follower, stored]


def lane_followers(xeno: Dasyure, stub: PeerStub, owners: dict[str, str]) -> list[Path]:
    return [path for owner, host in owners.items() for path in lane_follower(xeno, stub, host, owner)]


def received_at(stub: PeerStub, owner: str, marker: str) -> list[dict]:
    with stub.lock:
        return [item for item in stub.inbox
                if item["path"] == f"/inbox/{owner}" and marker in item["raw"] and "t_end" in item]


def eight_lanes(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """The door out is eight lanes, one thread each, a server always in the
    lane of its host.  Four servers in four lanes, each taking two seconds
    to answer, get two posts each: the four take them at the same time,
    and each takes its own one at a time and in order -- the first post's
    delivery answered before the second's starts."""
    hosts = LANE_HOSTS[:4]
    owners = {f"lanes-{index}": host for index, host in enumerate(hosts)}
    known = lane_followers(xeno, stub, owners)
    try:
        for owner in owners:
            stub.inbox_delay[owner] = 2.0
        markers = [f"lanes-first-{time.time_ns()}", f"lanes-second-{time.time_ns()}"]
        for marker in markers:
            status, posted = xeno.api("POST", "/api/v1/statuses", token,
                                      f"status={marker}&visibility=public")
            if status != 200:
                raise AssertionError(f"post {marker}: {status} {posted!r}")
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline and not all(
                received_at(stub, owner, marker) for owner in owners for marker in markers):
            time.sleep(0.5)
        missing = [(owner, marker) for owner in owners for marker in markers
                   if not received_at(stub, owner, marker)]
        if missing:
            raise AssertionError(f"posts not delivered to the lane servers: {missing}")
        first = {owner: received_at(stub, owner, markers[0])[0] for owner in owners}
        second = {owner: received_at(stub, owner, markers[1])[0] for owner in owners}
        for owner, host in owners.items():
            if not first[owner]["headers"].get("host", "").startswith(host):
                raise AssertionError(f"{owner} was not delivered as {host}: {first[owner]['headers'].get('host')}")
            if second[owner]["t"] < first[owner]["t_end"]:
                raise AssertionError(
                    f"{host} got its second post before it had answered the first: "
                    f"{second[owner]['t'] - first[owner]['t_end']:.2f}s")
        starts = [item["t"] for item in first.values()]
        ends = [item["t_end"] for item in first.values()]
        if not max(starts) < min(ends):
            raise AssertionError(
                "four servers in four lanes were not delivered to at the same time: "
                f"last start {max(starts) - min(starts):.2f}s after the first, first answer after "
                f"{min(ends) - min(starts):.2f}s")
        # The delivery line says where the time went: the name, from the
        # hosts file, at once; the exchange, the server's two seconds.
        delivered = [json.loads(line) for line in xeno.log().splitlines()
                     if '"delivered"' in line
                     and any(f"/inbox/{owner}" in line for owner in owners)]
        if len(delivered) < len(owners) * len(markers):
            raise AssertionError(f"too few delivered lines for the lane servers: {len(delivered)}")
        for line in delivered:
            if not all(isinstance(line.get(field), int)
                       for field in ("resolve-ms", "http-ms", "http-requests", "deliver-ms")):
                raise AssertionError(f"a delivered line without its timings: {line}")
            if line["resolve-ms"] >= 1000 or line["http-ms"] < 1500 or line["http-requests"] < 1 \
                    or line["deliver-ms"] < line["http-ms"]:
                raise AssertionError(f"delivery timings out of place: {line}")
    finally:
        for owner in owners:
            stub.inbox_delay.pop(owner, None)
        for path in known:
            path.unlink(missing_ok=True)


def upgrade_into_lanes(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Deliveries an earlier release left in the one egress folder and the
    one deferred folder: stopped while a slow server holds its lane, two
    of its queued deliveries -- in the lane's queue, so in the journal --
    are taken out of the journal (an end line each) and put back where the
    old layout kept them, and the next start moves each into its lane's
    folder, which the lane's worker drains, from where they are
    delivered."""
    host, owner = LANE_HOSTS[4], "lanes-upgrade"
    lane = fnv_lane(host)
    known = lane_follower(xeno, stub, host, owner)
    try:
        stub.inbox_delay[owner] = 4.0
        markers = [f"lanes-upgrade-{index}-{time.time_ns()}" for index in range(3)]
        for marker in markers:
            status, posted = xeno.api("POST", "/api/v1/statuses", token,
                                      f"status={marker}&visibility=public")
            if status != 200:
                raise AssertionError(f"post {marker}: {status} {posted!r}")
        partition = xeno.data / "spool" / "p-g"
        journal = xeno.data / "spool" / "journal"
        door = f"egress-{lane}"

        def queued() -> list[tuple[str, str]]:
            """The deliveries whose last journal line puts them at the door."""
            last: dict[str, dict] = {}
            for segment in sorted(journal.glob("segment-*.log")):
                for text in segment.read_text(errors="replace").splitlines():
                    try:
                        line = json.loads(text)
                    except ValueError:
                        continue
                    last[line.get("m", "")] = line
            return sorted((qid, line.get("c", "")) for qid, line in last.items()
                          if line.get("st") == door and line.get("k") in ("move", "enter", "checkpoint")
                          and any(marker in line.get("c", "") for marker in markers))

        deadline = time.monotonic() + 30
        while time.monotonic() < deadline and len(queued()) < 3:
            time.sleep(0.2)
        if len(queued()) < 3:
            raise AssertionError(f"the slow server's deliveries never queued in egress-{lane}")
        xeno.shutdown()
        waiting = queued()
        if len(waiting) < 2:
            raise AssertionError(f"too few deliveries left in egress-{lane} at the stop: {len(waiting)}")

        def shard(qid: str) -> str:
            return "0123456789ABCDEF"[(int(qid[:16]) % 16 + int(qid[17:20]) % 16) % 16]

        segments = sorted(journal.glob("segment-*.log"))
        top = max(json.loads(t).get("s", 0) for seg in segments
                  for t in seg.read_text(errors="replace").splitlines() if t.startswith("{"))
        with segments[-1].open("a") as out:
            for index, (qid, _) in enumerate(waiting[:2]):
                out.write(json.dumps({"s": top + 1 + index, "k": "end", "m": qid, "pt": "p-g",
                                      "fr": door, "st": "sent", "rs": "V2_DELIVERY_SENT",
                                      "due": 0}) + "\n")
        old_egress = partition / "egress" / shard(waiting[0][0])
        old_egress.mkdir(parents=True, exist_ok=True)
        (old_egress / f"{waiting[0][0]}.json").write_text(waiting[0][1])
        minute = time.strftime("%Y%m%dT%H%MZ", time.gmtime(time.time() - 60))
        old_deferred = partition / "deferred" / minute / shard(waiting[1][0])
        old_deferred.mkdir(parents=True, exist_ok=True)
        (old_deferred / f"{waiting[1][0]}.json").write_text(waiting[1][1])
        stub.inbox_delay.pop(owner, None)
        xeno.start()
        # The web UI's guard cookie is the process's own: the pages
        # checked after this one need the new process's.
        xeno.oauth_token()
        if (partition / "egress").exists() or (partition / "deferred").exists():
            raise AssertionError("the old egress or deferred folder is still there after the start")
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and not all(received_at(stub, owner, m) for m in markers):
            time.sleep(0.5)
        missing = [m for m in markers if not received_at(stub, owner, m)]
        if missing:
            raise AssertionError(f"deliveries moved into the lanes were not delivered: {missing}")
        moved = [line for line in xeno.log().splitlines() if '"lanes-upgrade"' in line]
        if not any('"folder":"egress"' in line for line in moved) \
                or not any('"folder":"deferred"' in line for line in moved):
            raise AssertionError(f"the start did not say what it moved into the lanes: {moved[:2]}")
    finally:
        stub.inbox_delay.pop(owner, None)
        for path in known:
            path.unlink(missing_ok=True)


def same_activity_at_once(xeno: Dasyure, stub: PeerStub) -> None:
    """One Announce delivered at the same moment to the shared inbox and
    to the user's two inbox paths, as a Pleroma sends it: the publishers
    race for its logical identity, the loser finds the marker moved, and
    that is the race the spool expects, not an error line.  A copy that
    arrives while the first is still on its way to the disk is answered
    429 (in flight, doc/spool-memory.md) and, sent again, 202."""
    import concurrent.futures
    inboxes = (xeno.inbox, f"{xeno.base}/{UID}/inbox", f"{xeno.base}/users/{UID}/inbox")
    for round_ in range(40):
        marker = f"thrice-{time.time_ns()}-{round_}"
        note = stub.note("alice", f"announced thrice {marker}", ident=marker)
        boost = stub.activity("alice", "Announce", note["id"], ident=f"{marker}-boost")
        with concurrent.futures.ThreadPoolExecutor(len(inboxes)) as pool:
            codes = list(pool.map(lambda inbox: stub.deliver("alice", inbox, boost)[0], inboxes))
        if any(code not in (200, 202, 429) for code in codes):
            raise AssertionError(f"an Announce sent to three inboxes at once: {codes}")
        for inbox, code in zip(inboxes, codes):
            if code == 429:
                time.sleep(1)
                again = stub.deliver("alice", inbox, boost)[0]
                if again not in (200, 202):
                    raise AssertionError(f"an Announce in flight, sent again: {again}")
    time.sleep(3)
    lost = [line for line in xeno.log().splitlines()
            if '"no-replace-failed"' in line and '"level":"error"' in line]
    if lost:
        raise AssertionError(f"a lost spool race was logged as an error: {lost[0][:200]}")


def protocol_health(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """A domain that answers ActivityPub badly more than once in ten, over
    at least 30 answers on 3 days, gets a "Malformed ActivityPub" row on
    the instance's table, written as the admin would (origin
    protocol-check); a row that stands is never changed after.  Run last:
    the stub's one domain is the one flagged."""
    folder = xeno.data / "protocol-health"

    def resolve() -> None:
        marker = f"health-{time.time_ns()}"
        stub.add_actor(marker)
        note = stub.note(marker, marker, ident=f"{marker}-note")
        status, _ = xeno.api("GET", "/api/v2/search?resolve=true&limit=1&q="
                             + urllib.parse.quote(note["id"]), token)
        if status != 200:
            raise AssertionError(f"resolving a post of the stub: {status}")

    def stub_history():
        for path in folder.glob("*.json") if folder.exists() else []:
            doc = json.loads(path.read_text())
            if doc.get("host", "").startswith("localhost.localdomain"):
                return path, doc
        return None, None

    def seed(path: Path, doc: dict, good: int, bad: int) -> None:
        today = int(time.time()) // 86400
        doc["days"] = [day for day in doc["days"] if day[0] == today] + \
            [[today - back, good, bad] for back in (1, 2, 3)]
        path.write_text(json.dumps(doc))

    def row():
        path = xeno.data / "policy" / (hashlib.md5(host.encode()).hexdigest() + ".json")
        return json.loads(path.read_text()) if path.exists() else None

    resolve()
    deadline = time.monotonic() + 90
    path, doc = stub_history()
    while time.monotonic() < deadline and path is None:
        time.sleep(1)
        path, doc = stub_history()
    if path is None:
        raise AssertionError("an actor fetched from the stub left no protocol-health history")
    host = doc["host"]
    # Earlier checks left their own row on the stub's domain: the admin
    # removes it, as one would before the domain is judged afresh.
    standing = xeno.data / "policy" / (hashlib.md5(host.encode()).hexdigest() + ".json")
    if standing.exists():
        standing.unlink()

    # Three past days answering badly: whatever today's good answers, over
    # the week more than one in ten is bad, and some are good.
    seed(path, doc, 1, 100)
    resolve()
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline and row() is None:
        time.sleep(1)
    flagged = row()
    if not flagged or flag_of(flagged) != "Slow" \
            or flagged.get("origin") != "protocol-check":
        raise AssertionError(f"a domain answering mostly badly got the row {flagged!r}")
    if '"info":"flagged"' not in xeno.log():
        raise AssertionError("flagging a domain left no line in the log")

    # Judged again: the standing row is left exactly as it is.
    path, doc = stub_history()
    seed(path, doc, 1, 100)
    resolve()
    time.sleep(75)
    if row() != flagged:
        raise AssertionError(f"a standing row was rewritten by the protocol check: {row()!r}")


def nuclei_dast(xeno: Dasyure, token: str, status_id: str, artifacts: Path) -> list[str]:
    """Fuzz the parameters a reader and a client actually send -- public
    lookups, the OAuth door, the authenticated C2S reads -- with the DAST
    templates of the standard nuclei set.  Anything it can make match at
    low or above fails the smoke; so does an error line the fuzzing
    drives into the log, since bad input has to be refused, not choked
    on."""
    nuclei = os.environ.get("DASYURE_NUCLEI") or shutil.which("nuclei")
    if not nuclei:
        return ["nuclei not found (install it, or pass --no-nuclei)"]
    host = urllib.parse.quote(xeno.host.split(":")[0])
    targets = [
        f"/.well-known/webfinger?resource=acct:{UID}@{host}",
        f"/api/v1/accounts/lookup?acct={UID}",
        "/oauth/authorize?response_type=code&client_id=smoke&scope=read"
        "&redirect_uri=urn:ietf:wg:oauth:2.0:oob&state=smoke",
        "/api/v1/timelines/home?limit=20&max_id=1&since_id=0",
        "/api/v1/timelines/public?limit=20&local=true",
        "/api/v1/notifications?limit=5&types[]=mention&exclude_types[]=follow",
        "/api/v2/search?q=alice&type=accounts&resolve=false&limit=5",
        "/api/v1/accounts/search?q=alice&limit=5",
        f"/api/v1/statuses/{status_id}/context?limit=5",
        f"/api/v1/accounts/{ACCOUNT['id']}/statuses?limit=5&exclude_replies=true",
    ]
    listing = artifacts / "nuclei-targets.txt"
    listing.write_text("".join(xeno.base + target + "\n" for target in targets))
    output = artifacts / "nuclei-dast.jsonl"
    before = xeno.log().count('"level":"error"')
    result = subprocess.run(
        [nuclei, "-l", str(listing), "-dast", "-ni", "-duc", "-silent", "-j", "-o", str(output),
         "-H", f"Authorization: Bearer {token}"],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=900)
    (artifacts / "nuclei-dast.log").write_text(result.stdout)
    failures = []
    if result.returncode != 0:
        failures.append(f"nuclei exited {result.returncode} (see nuclei-dast.log)")
    findings = [json.loads(line) for line in output.read_text().splitlines() if line.strip()] \
        if output.exists() else []
    for finding in findings:
        severity = finding.get("info", {}).get("severity", "")
        if severity in NUCLEI_FAILING:
            failures.append(f"nuclei dast [{severity}] {finding.get('template-id')} at {finding.get('matched-at')}")
    driven = xeno.log().count('"level":"error"') - before
    if driven:
        failures.append(f"nuclei dast drove {driven} error lines into the dasyure log")
    phase(f"nuclei dast: {len(targets)} targets, {len(findings)} findings")
    return failures



def log_lines_since(start: float) -> list[dict]:
    """The current container's XULF lines at or after start (epoch s)."""
    raw = subprocess.run(["docker", "logs", CONTAINER], text=True, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT).stdout
    lines = []
    for text in raw.splitlines():
        if not text.startswith("{"):
            continue
        try:
            item = json.loads(text)
            stamp = datetime.strptime(item["timestamp"][:22], "%Y-%m-%d %H:%M:%S.%f")
        except (ValueError, KeyError):
            continue
        item["t"] = stamp.replace(tzinfo=timezone.utc).timestamp()
        if item["t"] >= start:
            lines.append(item)
    return lines


def p99(values: list[float]) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(len(ordered) * 0.99))]


STALL_HANG_S = 30
# Past the watchdog's minute, so it has to name the state.
STORAGE_HANG_S = 90
# Moving and blocked told apart with room for a slow machine: a state
# still moving keeps its messages under MOVING_S while the hang lasts 30 s
# and more; the hung one moves again within RECOVERED_S of the end.
MOVING_S = 10.0
RECOVERED_S = 10.0
MEMORY_STATES = ("tmp", "ingress", "validation", "ready", "local")


def stall_tests(xeno: Dasyure, stub: PeerStub, token: str) -> list[str]:
    """One blocked filesystem call blocks only the state that made it.

    The server starts again with two hangs armed, the journal's fsync
    (30 s) and a write of a timeline (90 s, past the watchdog's minute),
    and between them one lane's server stops answering for 30 s (the
    lanes are queues in memory: nothing lists them nor renames into them,
    and what holds a lane is its server).  While the journal hangs, an inbox
    delivery or a post may be answered 429, at once or within the 2 s
    budget, never later.  During each, posts
    go out to four servers in four lanes and activities come in, two a
    second, and the log's moves say how long each message stayed in each
    memory state.  Every state the hang does not stand in front of keeps
    moving (p99 under MOVING_S, 10 s), the hung one moves again within
    RECOVERED_S (10 s) of the
    end, everything sent reaches its end, and the watchdog names the
    state that stood still for a minute."""
    failures: list[str] = []
    hosts = LANE_HOSTS[:4]
    owners = {f"stall-{index}": host for index, host in enumerate(hosts)}
    lanes = {owner: fnv_lane(host) for owner, host in owners.items()}
    hung_owner = "stall-0"
    hung_lane = lanes[hung_owner]
    known = lane_followers(xeno, stub, owners)
    starts = {"journal": 30, "rename": 90, "storage": 150}
    lengths = {"journal": STALL_HANG_S, "rename": STALL_HANG_S,
               "storage": STORAGE_HANG_S}
    spec = ",".join([
        f"journal-fsync::{starts['journal']}:{lengths['journal']}",
        f"storage-write:maildir-v1/:{starts['storage']}:{lengths['storage']}"])
    posts: dict[str, float] = {}
    inbound: dict[str, float] = {}
    hangs: dict[str, dict[str, float]] = {}
    # Posts to the hung lane's server while it answered slowly: one that
    # timed out waits for its retry, which may come after the phase.
    retrying: set[str] = set()
    busy = {"posts": 0, "inbound": 0}

    def post(marker: str) -> None:
        began = time.time()
        status, answer = xeno.api("POST", "/api/v1/statuses", token, f"status={marker}&visibility=public")
        took = time.time() - began
        if status == 200:
            posts[marker] = began
        elif status == 429 and took <= 3.0:
            busy["posts"] += 1
        else:
            failures.append(f"stall: post {marker}: {status} in {took:.1f}s {answer!r}")

    def deliver(marker: str) -> None:
        note = stub.note("alice", f"stall probe {marker}", ident=f"{marker}-note")
        began = time.time()
        code, _ = stub.deliver("alice", xeno.inbox, stub.activity("alice", "Create", note, ident=marker))
        took = time.time() - began
        if code in (200, 202):
            inbound[marker] = began
        elif code == 429 and took <= 3.0:
            busy["inbound"] += 1
        else:
            failures.append(f"stall: inbound {marker}: {code} in {took:.1f}s")

    try:
        xeno.shutdown()
        xeno.extra_env = ["-e", f"DASYURE_FAULT_HANG={spec}"]
        xeno.start()
        t0 = time.time()
        xeno.extra_env = []
        for name, offset in starts.items():
            while time.time() < t0 + offset - 6:
                time.sleep(0.5)
            if name == "journal":
                # A slow lane holds work in its door, so a folder state has
                # something to do while the journal hangs.
                stub.inbox_delay["stall-1"] = 3.0
                for index in range(6):
                    post(f"stall-{name}-pre{index}-{time.time_ns()}")
            if name == "rename":
                # The hung lane's server answers slowly for the phase, just
                # under the delivery's 3 s timeout: a delivery that timed
                # out would wait for its retry, and its host be left for a
                # while as one that timed out.
                stub.inbox_delay[hung_owner] = 2.5
                hangs.setdefault("RENAME", {})["hang-begin"] = time.time()
            while time.time() < t0 + offset + 2:
                time.sleep(0.2)
            while time.time() < t0 + offset + lengths[name] - 4:
                marker = f"stall-{name}-out-{time.time_ns()}"
                post(marker)
                if name == "rename":
                    retrying.add(marker)
                deliver(f"stall-{name}-in-{time.time_ns()}")
                time.sleep(0.5)
            stub.inbox_delay.pop("stall-1", None)
            if name == "rename":
                stub.inbox_delay.pop(hung_owner, None)
                hangs.setdefault("RENAME", {})["hang-end"] = time.time()
        while time.time() < t0 + starts["storage"] + lengths["storage"] + 30:
            time.sleep(1)

        lines = log_lines_since(t0 - 5)
        for item in lines:
            if item.get("context") == "fs.fault-hang" and item.get("info") in ("hang-begin", "hang-end"):
                hangs.setdefault(item.get("point", ""), {})[item["info"]] = item["t"]
        points = {"journal": "JOURNAL_FSYNC", "rename": "RENAME", "storage": "STORAGE_WRITE"}
        moves: dict[str, list[tuple[float, str, str]]] = {}
        for item in lines:
            if item.get("context") == "spool.memory" and item.get("info") == "moved":
                moves.setdefault(item["queue-id"], []).append((item["t"], item["from"], item["to"]))
        for steps in moves.values():
            steps.sort(key=lambda step: step[0])  # stable: log order within one timestamp

        def dwells(state: str, begin: float, end: float) -> list[float]:
            """How long each message that entered state in [begin, end] stayed."""
            found = []
            for steps in moves.values():
                for index, (t_in, _, to) in enumerate(steps):
                    if to != state or not begin <= t_in <= end:
                        continue
                    leave = next((t for t, frm, _ in steps[index + 1:] if frm == state), None)
                    found.append((leave if leave is not None else time.time()) - t_in)
            return found

        def first_move_from(states: tuple[str, ...], after: float) -> float | None:
            times = [t for steps in moves.values() for t, frm, _ in steps if frm in states and t >= after]
            return min(times) if times else None

        def lane_latencies(lane_owners: list[str], begin: float, end: float) -> list[float]:
            """Post to arrival at each of these servers, for posts made in [begin, end]."""
            found = []
            for marker, sent in posts.items():
                if not begin <= sent <= end:
                    continue
                for owner in lane_owners:
                    got = received_at(stub, owner, marker)
                    found.append((got[0]["t"] if got else time.time()) - sent)
            return found

        # What each hang stands in front of; every other memory state must
        # keep moving.  The journal is the one object every memory state
        # shares; the rename into a lane's door is ready's own step.
        hung_states: dict[str, tuple[str, ...]] = {
            "journal": MEMORY_STATES, "rename": (), "storage": ()}
        # What is fed by the hung state alone: nothing reaches it while the
        # hang lasts, which is not a stall of its own.  local gets what
        # ready sends it.
        downstream_only: dict[str, tuple[str, ...]] = {
            "journal": (), "rename": (), "storage": ()}
        for name in starts:
            seen = hangs.get(points[name], {})
            if "hang-begin" not in seen or "hang-end" not in seen:
                failures.append(f"stall {name}: the hang never happened ({seen})")
                continue
            begin, end = seen["hang-begin"], seen["hang-end"]
            report = []
            if name == "storage":
                # A timeline is written by whichever state's job writes it:
                # that state, and only that one, may stand still.
                slow = [state for state in MEMORY_STATES
                        if p99(dwells(state, begin + 1, end - 3)) >= MOVING_S]
                report.append(f"hung={slow}")
                if len(slow) > 1:
                    failures.append(f"stall storage: a timeline write held {slow}, more than its own state")
                hung_states["storage"] = tuple(slow[:1])
            for state in MEMORY_STATES:
                if state in hung_states[name] or state in downstream_only[name]:
                    continue
                values = dwells(state, begin + 1, end - 3)
                report.append(f"{state} n={len(values)} p99={p99(values):.2f}s")
                if not values:
                    failures.append(f"stall {name}: nothing moved through {state} during the hang")
                elif p99(values) >= MOVING_S:
                    failures.append(f"stall {name}: {state} p99 {p99(values):.2f}s while another state hung")
            # Deliveries leave through ready: measured unless ready is the
            # state the hang stands in front of.
            if name in ("rename", "storage") and "ready" not in hung_states[name]:
                free = [o for o in owners if lanes[o] != hung_lane]
                values = lane_latencies(free, begin + 1, end - 3)
                report.append(f"free lanes n={len(values)} p99={p99(values):.2f}s")
                if not values or p99(values) >= MOVING_S:
                    failures.append(f"stall {name}: deliveries to free lanes p99 {p99(values):.2f}s (n={len(values)})")
            if name == "journal":
                during = [item for item in stub.inbox
                          if item["path"] == "/inbox/stall-1" and begin + 1 <= item["t"] <= end - 1]
                # The lanes are memory states: they stand behind the journal
                # like the others, which the dwell check above holds.
                report.append(f"slow-lane deliveries during the hang={len(during)}")
            if hung_states[name]:
                again = first_move_from(hung_states[name], end)
                report.append(f"recovered {'never' if again is None else f'{again - end:.2f}s'}")
                if again is None or again - end > RECOVERED_S:
                    failures.append(f"stall {name}: {hung_states[name]} did not move within {RECOVERED_S} s of the hang's end")
            if name == "journal":
                report.append(f"answered 429 at once: posts={busy['posts']} inbound={busy['inbound']}")
            phase(f"stall {name}: " + ", ".join(report))

        # Everything sent reached its end.
        lost_out = [(marker, owner) for marker in posts for owner in owners
                    if not received_at(stub, owner, marker)
                    and not (owner == hung_owner and marker in retrying)]
        if lost_out:
            failures.append(f"stall: {len(lost_out)} deliveries never arrived, e.g. {lost_out[:3]}")
        # Each inbound activity is one id entering ingress; each such id
        # must have left memory for an end (or a folder) by now.
        entered = [qid for qid, steps in moves.items()
                   if any(frm == "tmp" and to == "ingress" for _, frm, to in steps)]
        lost_in = [qid for qid in entered if moves[qid][-1][2] in MEMORY_STATES]
        if len(entered) < len(inbound):
            failures.append(f"stall: {len(inbound)} activities delivered, {len(entered)} entered ingress")
        if lost_in:
            failures.append(f"stall: {len(lost_in)} inbound messages still in memory at the end, e.g. {lost_in[:3]}")
        phase(f"stall: {len(posts)} posts to {len(owners)} lanes and {len(inbound)} inbound, "
              f"{len(lost_out)} deliveries and {len(lost_in)} inbound missing")
        alerts = [item for item in lines if item.get("info") == "state-stalled"]
        phase(f"stall: watchdog raised {len(alerts)} alerts: "
              + ", ".join(sorted({f"{a.get('state')}/{a.get('operation')}" for a in alerts})))
        # In the 70 s timeline hang the watchdog names the hung state, and
        # only it, with what it was doing, within the hang.
        storage = hangs.get(points["storage"], {})
        if "hang-begin" in storage and "hang-end" in storage:
            hung = hung_states["storage"]
            window = [a for a in alerts
                      if storage["hang-begin"] <= a["t"] <= storage["hang-end"] + 5]
            named = {a.get("state") for a in window}
            if not hung:
                failures.append("stall storage: no state stood still to be named")
            elif named != set(hung):
                failures.append(f"stall storage: the watchdog named {sorted(named)}, the hung state is {list(hung)}")
            elif not all(a.get("operation") for a in window) \
                    or not any(a["t"] - storage["hang-begin"] <= STORAGE_HANG_S for a in window):
                failures.append(f"stall storage: the watchdog's alert came late or without its operation: {window}")
        (Path(xeno.data).parent / "stall.log").write_text(
            "\n".join(json.dumps(item) for item in lines))
    finally:
        stub.inbox_delay.pop("stall-1", None)
        stub.inbox_delay.pop(hung_owner, None)
        for path in known:
            path.unlink(missing_ok=True)
    return failures


def wait_spool_started(since: float, failures: list[str], label: str) -> None:
    """Publications are answered 503 until the spool has started."""
    deadline = time.time() + CRASH_START_S
    while time.time() < deadline:
        if any(item.get("context") == "spool.memory" and item.get("info") == "started"
               for item in log_lines_since(since)):
            return
        time.sleep(0.5)
    failures.append(f"{label}: the spool did not start within {CRASH_START_S} s")


def lane_full_tests(xeno: Dasyure, stub: PeerStub, token: str) -> list[str]:
    """A full lane blocks nothing (doc/spool-memory.md, owner's decision).

    The server starts again with one lane capped at 10 places (test-only)
    and its server answering every delivery after 5 s; posts go to it and
    to a server in each of the other lanes the hosts file has, two a
    second for 60 s.  The other lanes keep their delivery p99 under
    MOVING_S, ready never stands still nor waits for a place, the full
    lane's room takes what the lane refused (lane-full said), and every
    post reaches the slow server once the posts stop, each once."""
    failures: list[str] = []
    hosts = LANE_HOSTS[:7]
    owners = {f"full-{index}": host for index, host in enumerate(hosts)}
    lanes = {owner: fnv_lane(host) for owner, host in owners.items()}
    slow_owner = "full-0"
    slow_lane = lanes[slow_owner]
    known = lane_followers(xeno, stub, owners)
    posts: dict[str, float] = {}
    try:
        xeno.shutdown()
        xeno.extra_env = ["-e", f"DASYURE_FAULT_CAPS=egress-{slow_lane}=10"]
        restarted = time.time()
        xeno.start()
        xeno.extra_env = []
        wait_spool_started(restarted - 1, failures, "lane full")
        t0 = time.time()
        # Under the delivery's 3 s timeout: a delivery that timed out
        # waits for its retry, which is not what this phase looks at.
        stub.inbox_delay[slow_owner] = 2.5
        while time.time() < t0 + 40:
            marker = f"full-{time.time_ns()}"
            status, answer = xeno.api("POST", "/api/v1/statuses", token,
                                      f"status={marker}&visibility=public")
            if status == 200:
                posts[marker] = time.time()
            else:
                failures.append(f"lane full: post {marker}: {status} {answer!r}")
            time.sleep(0.5)
        stub.inbox_delay.pop(slow_owner, None)
        deadline = time.time() + 400
        while time.time() < deadline and not all(
                received_at(stub, slow_owner, m) for m in posts):
            time.sleep(2)
        free = [o for o in owners if o != slow_owner]
        latencies = []
        for marker, sent in posts.items():
            for owner in free:
                got = received_at(stub, owner, marker)
                latencies.append((got[0]["t"] if got else time.time()) - sent)
        lines = log_lines_since(t0 - 2)
        overflow = [i for i in lines if i.get("info") == "lane-full"]
        ready_held = [i for i in lines if i.get("context") == "spool.memory"
                      and i.get("info") == "target-full" and i.get("state") == "ready"]
        missing = [m for m in posts if not received_at(stub, slow_owner, m)]
        twice = [m for m in posts if len(received_at(stub, slow_owner, m)) > 1]
        phase(f"lane full: {len(posts)} posts, free lanes p99 {p99(latencies):.2f}s "
              f"(n={len(latencies)}), lane-full lines {len(overflow)}, "
              f"slow lane missing {len(missing)}, twice {len(twice)}")
        if not latencies or p99(latencies) >= MOVING_S:
            failures.append(f"lane full: free lanes p99 {p99(latencies):.2f}s")
        if ready_held:
            failures.append(f"lane full: ready waited for a lane's place {len(ready_held)} times")
        if not overflow:
            failures.append("lane full: no lane-full line: the lane never overflowed into its room")
        if missing:
            failures.append(f"lane full: {len(missing)} posts never reached the slow server")
        if twice:
            failures.append(f"lane full: {len(twice)} posts reached the slow server twice")
    finally:
        stub.inbox_delay.pop(slow_owner, None)
        for path in known:
            path.unlink(missing_ok=True)
    return failures


FANOUT_COPIES = 2000


def fanout_metadata(xeno: Dasyure, stub: PeerStub, token: str, failures: list[str],
                    artifacts: Path | None = None) -> None:
    """One public post to FANOUT_COPIES followers, each with an inbox of its
    own on the lane hosts, the server as it is: every copy arrives, each
    once, and the metadata syscalls the server made from the post to the
    last copy are counted, per copy (as the idle gate counts them).  Run alone (--only-fanout) against an
    earlier image it gives that image's number to compare."""
    hosts = LANE_HOSTS[:7]
    made = lane_followers(xeno, stub, {f"meta-{index}": hosts[index % len(hosts)]
                                       for index in range(FANOUT_COPIES)})
    try:
        time.sleep(IDLE_SETTLE_S)
        traced = metadata_trace_start()
        time.sleep(2)
        marker = f"fanout-meta-{time.time_ns()}"
        began = time.time()
        status, answer = xeno.api("POST", "/api/v1/statuses", token,
                                  f"status={marker}&visibility=public")
        if status != 200:
            failures.append(f"fanout metadata: post {status} {answer!r}")

        def arrived() -> dict[str, int]:
            counts: dict[str, int] = {}
            with stub.lock:
                for item in stub.inbox:
                    if item["path"].startswith("/inbox/meta-") and marker in item["raw"] \
                            and "t_end" in item:
                        counts[item["path"]] = counts.get(item["path"], 0) + 1
            return counts

        deadline = time.time() + 600
        while time.time() < deadline and len(arrived()) < FANOUT_COPIES:
            time.sleep(1)
        took = time.time() - began
        total, report = metadata_trace_stop(traced)
        if artifacts is not None:
            (artifacts / "fanout-strace.txt").write_text(report)
        counts = arrived()
        twice = [path for path, count in counts.items() if count > 1]
        per_copy = (total / FANOUT_COPIES) if total is not None else None
        phase(f"fanout metadata: {len(counts)}/{FANOUT_COPIES} copies in {took:.1f}s, "
              f"{len(twice)} twice, metadata syscalls {total} "
              f"({'n/a' if per_copy is None else f'{per_copy:.1f}'} per copy)")
        if len(counts) < FANOUT_COPIES:
            failures.append(f"fanout metadata: {len(counts)} of {FANOUT_COPIES} copies arrived")
        if twice:
            failures.append(f"fanout metadata: {len(twice)} copies arrived twice")
    finally:
        for path in made:
            path.unlink(missing_ok=True)


LEAK_ROUNDS = 10
LEAK_BASE_ROUND = 3
# Measured on 1.4.31 (2026-11-20, 10 rounds, one server): once 8,000
# inbound activities had filled the caches they fill (the stats page's
# ring of 5,000 activity ids first) the live heap stayed between 16.98
# and 17.27 MB from round 5 to 10; while they were still filling it grew
# 1 to 3 KB per inbound activity, +1.79 MB from rounds 3-5 to 8-10 in
# the full smoke with ~130 a round.  So the inbound is so many a round,
# not so many a second: a slower machine sends no more.  The bound holds
# both, and a leak of 525 B or more per copy goes over it
# (at least the 6,000 copies of rounds 6 to 8 lie between the two least
# heaps; 225 B when they are rounds 3 and 10).  Bytes, not time: it does
# not move with the machine's speed.
LEAK_HEAP_GROWTH_MAX = 3 * 2 ** 20
# Alice's activities a round, sent two a second from its post.
LEAK_INBOUND_PER_ROUND = 120
# Samples a round takes of the drained server, 2 s apart; its heap is
# the least of them, so a moment's work in flight is not counted.
LEAK_SAMPLES = 3
# Alice's two a second, caught on their way through.
LEAK_IN_FLIGHT = 4


def memory_sample(xeno: Dasyure, drained_by: float = 600) -> dict[str, int]:
    """VmRSS and RssAnon of the server, from its /proc status, and the
    live heap the Stats page gives in bytes (malloc's own count, what the
    arenas keep free left out), once the spool's memory states hold at
    most LEAK_IN_FLIGHT messages: a message queued is held on the heap
    until it moves on, and a backlog is not a leak."""
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    deadline = time.time() + drained_by
    renewed = False
    while True:
        headers = {"Host": xeno.host, "Authorization": f"Basic {login}",
                   "Cookie": xeno.guard, "Accept": "text/html"}
        status, _, page = http_json("GET", f"{xeno.base}/{UID}/admin/settings/stats", headers)
        if status in (302, 303, 401, 403) and not renewed:
            # A restarted server knows the guard cookie no more: take
            # a new one, as a browser signing in again would.
            xeno.oauth_token()
            renewed = True
            continue
        held = sum(int(n) for n in re.findall(
            rb'\(memory\)</code></td><td class="right aligned">(\d+)</td>', page))
        if status != 200 or held <= LEAK_IN_FLIGHT or time.time() > deadline:
            break
        time.sleep(2)
    found = re.search(rb'heap in use</td><td class="right aligned" data-bytes="(\d+)"', page)
    if status != 200 or not found:
        raise AssertionError(f"the stats page gave no heap in use: {status}")
    sample: dict[str, int] = {"heap": int(found.group(1)), "queued": held}
    for line in Path(f"/proc/{xeno.pid()}/status").read_text().splitlines():
        key, _, value = line.partition(":")
        if key in ("VmRSS", "RssAnon", "Threads"):
            sample[key] = int(value.split()[0]) * (1024 if key != "Threads" else 1)
    return sample


def leak_follow_alice(xeno: Dasyure, stub: PeerStub, token: str) -> None:
    """Run alone, the leak rounds follow alice first, so her notes go to Home."""
    status, found = xeno.api("GET", f"/api/v2/search?q=alice@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"account search: {status} {found!r}")
    status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token, "")
    if status != 200:
        raise AssertionError(f"follow alice: {status}")
    stub.wait_for("Follow", actor=xeno.actor, timeout=30)


def leak_prefill(xeno: Dasyure, stub: PeerStub, count: int) -> int:
    """`count` notes from alice, eight at a time: the inbound work the
    rounds would take hours to send at two a second.  Returns how many
    were answered 202 (a 429 is sent again)."""
    def one(index: int) -> bool:
        ident = f"leak-fill-{index}-{time.time_ns()}"
        activity = stub.activity("alice", "Create",
                                 stub.note("alice", f"leak fill {ident}", ident=f"{ident}-note"),
                                 ident=ident)
        for _ in range(20):
            try:
                code, _ = stub.deliver("alice", xeno.inbox, activity)
            except OSError:
                code = 0
            if code in (200, 202):
                return True
            time.sleep(1.0)
        return False

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        return sum(pool.map(one, range(count)))


def big_payload_rounds(xeno: Dasyure, stub: PeerStub, token: str, rounds: int) -> None:
    """Does a big message leave memory behind?  The live heap is taken
    before anything, then after each of `rounds` posts of the same size
    (BIG_PAYLOAD_KIB of text) reach the user's Home.  A task's secondary
    stack grows for the first and keeps that room: the heap steps once and
    then holds.  A leak steps every time.  Reported only."""
    size = int(os.environ.get("BIG_PAYLOAD_KIB", "512")) * 1024
    stub.add_actor("bigsender")
    status, found = xeno.api("GET", f"/api/v2/search?q=bigsender@{stub.authority}&type=accounts&resolve=true", token)
    if status != 200 or not found.get("accounts"):
        raise AssertionError(f"cannot resolve bigsender: {status}")
    xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", token)
    time.sleep(10)
    first = memory_sample(xeno)
    phase(f"big payload before: heap {first['heap']:,} B")
    stamp = time.time_ns()
    for number in range(1, rounds + 1):
        body = ("lorem ipsum dolor sit amet " * (size // 27 + 1))[:size]
        note = stub.note("bigsender", f"big {number} {body}", ident=f"big-{stamp}-{number}")
        code, _ = stub.deliver("bigsender", xeno.inbox,
                               stub.activity("bigsender", "Create", note, ident=f"big-create-{stamp}-{number}"))
        time.sleep(float(os.environ.get("BIG_PAYLOAD_PAUSE", "20")))
        sample = memory_sample(xeno)
        phase(f"big payload {number}/{rounds} ({size // 1024} KiB, {code}): heap {sample['heap']:,} B "
              f"({sample['heap'] - first['heap']:+,} B)")


def federated_leak_rounds(xeno: Dasyure, stub: PeerStub, token: str, rounds: int,
                          failures: list[str]) -> None:
    """Does the federated view hold memory?  The user is active and has an
    account on None; each round, 60 public posts of accounts nobody here
    follows reach the federated timeline (one in four by the blocked
    account, so the worker writes marks), the user reads the federated
    timeline as an app does, and after the worker's passes the live heap
    is taken.  Reported, and failed when the least heap of the last three
    rounds is over the least of rounds 2-4 by LEAK_HEAP_GROWTH_MAX."""
    stamp = time.time_ns()
    # FEDLEAK_PLAIN=1: the control, with no block and no reads of the
    # federated timeline, so only the way in is measured.
    plain = os.environ.get("FEDLEAK_PLAIN") == "1"
    names = [f"fl{index}" for index in range(8)]
    for name in names + ["flblocked"]:
        stub.add_actor(name)
    if not plain:
        status, found = xeno.api("GET", f"/api/v2/search?q=flblocked@{stub.authority}&type=accounts&resolve=true", token)
        if status != 200 or not found.get("accounts"):
            raise AssertionError(f"cannot resolve flblocked: {status}")
        status, _ = xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/block", token)
        if status != 200:
            raise AssertionError(f"block flblocked: {status}")
    samples = []
    for number in range(1, rounds + 1):
        for index in range(60):
            who = "flblocked" if index % 4 == 0 else names[index % len(names)]
            note = stub.note(who, f"fedleak {number} {index}", ident=f"fl-{stamp}-{number}-{index}")
            stub.deliver(who, xeno.inbox, stub.activity(who, "Create", note,
                                                         ident=f"fl-create-{stamp}-{number}-{index}"))
        # The worker passes every 15 s; the user stays active meanwhile.
        for _ in range(4):
            if not plain:
                for page in ("limit=40", "limit=40&max_id=0"):
                    xeno.api("GET", f"/api/v1/timelines/public?{page}", token)
            time.sleep(10)
        sample = memory_sample(xeno)
        samples.append(sample)
        phase(f"federated leak round {number}/{rounds}: heap {sample['heap']:,} B, "
              f"RssAnon {sample.get('RssAnon', 0) // 1024:,} KiB")
    if len(samples) >= 7:
        base = min(row["heap"] for row in samples[1:4])
        last = min(row["heap"] for row in samples[-3:])
        phase(f"federated leak: live heap {last - base:+,} B from rounds 2-4 to the last three")
        if last - base > LEAK_HEAP_GROWTH_MAX:
            failures.append(f"federated leak: the live heap grew {last - base:,} B")


def leak_rounds(xeno: Dasyure, stub: PeerStub, token: str, rounds: int, settle: float,
                failures: list[str], artifacts: Path, prefill: tuple[int, ...] = ()) -> None:
    """Does memory held come back after work?  `rounds` fan-outs of one
    public post to FANOUT_COPIES followers, back to back in one server,
    while alice delivers to the inbox twice a second, LEAK_INBOUND_PER_ROUND
    a round (her notes, and likes of the round's post).  After each round has arrived and `settle`
    seconds passed, the live heap, VmRSS and RssAnon are taken.  Gated:
    the least live heap of the last three rounds is at most
    LEAK_HEAP_GROWTH_MAX bytes over the least of rounds LEAK_BASE_ROUND to
    LEAK_BASE_ROUND + 2, by when every cache and pool the work fills has
    filled; the least of three, because work in flight held 7 MB through
    two rounds once and was gone at the third.  RSS is reported only: it
    is the heap plus what the two arenas keep free, which moved 17 MB in
    one round with the heap still, as the trim ran or not."""
    hosts = LANE_HOSTS[:7]
    made = lane_followers(xeno, stub, {f"leak-{index}": hosts[index % len(hosts)]
                                       for index in range(FANOUT_COPIES)})
    stop = threading.Event()
    target: dict = {"uri": "", "round": 0}
    inbound = {"sent": 0, "accepted": 0, "busy": 0, "other": 0}

    def deliver_loop() -> None:
        while not stop.is_set():
            count = inbound["sent"]
            if count >= target["round"] * LEAK_INBOUND_PER_ROUND:
                stop.wait(0.5)
                continue
            ident = f"leak-in-{count}-{time.time_ns()}"
            if count % 2 and target["uri"]:
                activity = stub.activity("alice", "Like", target["uri"], ident=ident)
            else:
                activity = stub.activity("alice", "Create",
                                         stub.note("alice", f"leak probe {ident}", ident=f"{ident}-note"),
                                         ident=ident)
            try:
                code, _ = stub.deliver("alice", xeno.inbox, activity)
            except OSError:
                code = 0
            inbound["sent"] += 1
            key = "accepted" if code in (200, 202) else "busy" if code == 429 else "other"
            inbound[key] += 1
            stop.wait(0.5)

    rows: list[dict] = []
    for stage, count in enumerate(prefill, start=1):
        began = time.time()
        accepted = leak_prefill(xeno, stub, count)
        time.sleep(settle)
        sample = memory_sample(xeno)
        sample.update(round=-stage, seconds=round(time.time() - began, 1), inbound=accepted)
        rows.append(sample)
        phase(f"leak prefill {stage}: {accepted}/{count} activities in {sample['seconds']}s, heap "
              f"{sample['heap']:,} B, VmRSS {sample['VmRSS'] // 1024:,} KiB, {sample['queued']} queued")
    worker = threading.Thread(target=deliver_loop, daemon=True)
    worker.start()
    try:
        for number in range(1, rounds + 1):
            marker = f"leak-round-{number}-{time.time_ns()}"
            began = time.time()
            status, posted = xeno.api("POST", "/api/v1/statuses", token,
                                      f"status={marker}&visibility=public")
            if status != 200:
                failures.append(f"leak round {number}: post {status} {posted!r}")
                break
            target["uri"] = posted.get("uri", "")
            target["round"] = number

            def arrived() -> int:
                with stub.lock:
                    return len({item["path"] for item in stub.inbox
                                if item["path"].startswith("/inbox/leak-") and marker in item["raw"]
                                and "t_end" in item})

            deadline = began + 600
            while time.time() < deadline and arrived() < FANOUT_COPIES:
                time.sleep(1)
            took = time.time() - began
            copies = arrived()
            # What the stub kept of this round is not needed again.
            with stub.lock:
                stub.inbox[:] = [item for item in stub.inbox
                                 if not item["path"].startswith("/inbox/leak-")]
            if copies < FANOUT_COPIES:
                failures.append(f"leak round {number}: {copies} of {FANOUT_COPIES} copies arrived")
                break
            time.sleep(settle)
            samples = [memory_sample(xeno)]
            for _ in range(LEAK_SAMPLES - 1):
                time.sleep(2)
                samples.append(memory_sample(xeno, drained_by=0))
            sample = min(samples, key=lambda item: item["heap"])
            sample.update(round=number, seconds=round(took, 1), inbound=inbound["sent"])
            rows.append(sample)
            phase(f"leak round {number}/{rounds}: {copies} copies in {took:.1f}s, heap "
                  f"{sample['heap']:,} B, VmRSS {sample['VmRSS'] // 1024:,} KiB, RssAnon "
                  f"{sample['RssAnon'] // 1024:,} KiB, {sample['Threads']} threads, {sample['queued']} queued, "
                  f"inbound {inbound}")
    finally:
        stop.set()
        worker.join(timeout=10)
        for path in made:
            path.unlink(missing_ok=True)
        (artifacts / "leak-rounds.json").write_text(json.dumps(rows, indent=1))
    rows = [row for row in rows if row["round"] > 0]
    if len(rows) < rounds or rounds < LEAK_BASE_ROUND + 5:
        return
    first = rows[LEAK_BASE_ROUND - 1:LEAK_BASE_ROUND + 2]
    last = rows[-3:]
    grown = min(row["heap"] for row in last) - min(row["heap"] for row in first)
    rss = rows[-1]["VmRSS"] - rows[LEAK_BASE_ROUND - 1]["VmRSS"]
    phase(f"leak rounds: live heap {grown:+,} B from rounds {LEAK_BASE_ROUND}-{LEAK_BASE_ROUND + 2} "
          f"to {rounds - 2}-{rounds} (bound {LEAK_HEAP_GROWTH_MAX:,}), VmRSS {rss:+,} B "
          f"from round {LEAK_BASE_ROUND} to {rounds} (reported only)")
    if grown > LEAK_HEAP_GROWTH_MAX:
        failures.append(f"leak rounds: the live heap grew {grown:,} B from rounds {LEAK_BASE_ROUND}-"
                        f"{LEAK_BASE_ROUND + 2} to {rounds - 2}-{rounds}, over the bound of "
                        f"{LEAK_HEAP_GROWTH_MAX:,}: " + ", ".join(f"{row['heap']:,}" for row in rows))


# Actors a leak-mix round speaks with, and what each sends: the kinds the
# production inbox gets, where the leak rounds send only alice's notes and
# likes.
LEAK_MIX_ACTORS = 40


# Production 2026-11-23 06:14: two clients took about fifty of a user's
# media in parallel, five videos of 1.6-4.2 MB among them, and the live
# heap went from 64.8 to 84.0 MiB and stayed there.
MEDIA_BURST_FILES = 16
MEDIA_BURST_BYTES = 4 * 2**20


def media_burst(xeno: Dasyure, rounds: int) -> None:
    """Does serving a user's media keep memory?  MEDIA_BURST_FILES files
    of MEDIA_BURST_BYTES go in the user's static folder; a round GETs all
    of them at once, then the drained server's least heap of three
    samples is taken.  Reported, not gated: it is a diagnosis."""
    static = xeno.data / "user" / UID / "static"
    static.mkdir(parents=True, exist_ok=True)
    names = []
    for index in range(MEDIA_BURST_FILES):
        name = f"post-{index:032x}.mp4"
        (static / name).write_bytes(os.urandom(MEDIA_BURST_BYTES))
        names.append(name)

    def least() -> dict[str, int]:
        samples = []
        for _ in range(LEAK_SAMPLES):
            samples.append(memory_sample(xeno))
            time.sleep(2)
        return min(samples, key=lambda item: item["heap"])

    def take(name: str) -> int:
        status, _, data = http_json("GET", f"{xeno.base}/{UID}/s/{name}",
                                    {"Host": xeno.host, "Accept": "video/*"}, timeout=60)
        if status != 200 or len(data) != MEDIA_BURST_BYTES:
            raise AssertionError(f"media burst: {name} gave {status}, {len(data)} bytes")
        return len(data)

    def take_css(gzip: bool) -> int:
        headers = {"Host": xeno.host, "Accept": "text/css"}
        if gzip:
            headers["Accept-Encoding"] = "gzip"
        status, _, data = http_json("GET", f"{xeno.base}/static/semantic-ui/semantic.journal.min.css",
                                    headers, timeout=60)
        if status != 200 or not data:
            raise AssertionError(f"static burst: {status}, {len(data)} bytes")
        return len(data)

    # The media first, then a large stylesheet sent whole and gzipped: the
    # paths every other response takes (the copy on the way to the socket,
    # the compression).
    series = [("media", lambda _: sum(take(name) for name in [_])),
              ("static", lambda _: take_css(False)),
              ("static gzip", lambda _: take_css(True))]
    before = least()
    phase(f"burst start: heap {before['heap']:,} B, VmRSS {before['VmRSS'] // 1024:,} KiB")
    for label, fetch in series:
        for number in range(1, rounds + 1):
            started = time.monotonic()
            with concurrent.futures.ThreadPoolExecutor(MEDIA_BURST_FILES) as pool:
                served = sum(pool.map(fetch, names))
            took = time.monotonic() - started
            sample = least()
            phase(f"{label} burst {number}/{rounds}: {served // 1024:,} KiB in {took:.1f}s, heap "
                  f"{sample['heap']:,} B ({sample['heap'] - before['heap']:+,}), VmRSS "
                  f"{sample['VmRSS'] // 1024:,} KiB, RssAnon {sample['RssAnon'] // 1024:,} KiB")


PURGE_BURST_FILLER = 20000
PURGE_BURST_LARGEST = int(os.environ.get("PURGE_BURST_LARGEST", 2 * 2**20))


def purge_burst(xeno: Dasyure, stub: PeerStub, token: str, rounds: int) -> None:
    """Does a Purge keep memory?  In production every Purge row left 5 to
    10 MiB of heap behind.  object/ is filled with PURGE_BURST_FILLER
    objects of production's sizes, a few large; then each round measures
    apart a remote-users row saved without Purge (the page), a row with
    Purge on an account with posts and notifications here (the purge in
    the maintenance task), and the administrator's erase of a post (the
    same sweep in an HTTP task).  The drained server's least heap of
    three samples after each.  Reported, not gated: it is a diagnosis."""
    objects = xeno.data / "object"
    objects.mkdir(parents=True, exist_ok=True)
    rng = random.Random(7)
    for index in range(PURGE_BURST_FILLER):
        ident = f"https://filler.example/objects/{index}"
        size = (rng.randint(1500, 4000) if index % 100 else rng.randint(65536, 262144)) \
            if index % 5000 else PURGE_BURST_LARGEST
        body = {"id": ident, "type": "Note", "attributedTo": f"https://filler.example/users/u{index % 300}",
                "content": "<p>" + "x" * size + "</p>", "to": [PUBLIC]}
        (objects / (hashlib.md5(ident.encode()).hexdigest() + ".json")).write_text(json.dumps(body))
    name = f"@{UID}@xeno.example"
    login = base64.b64encode(f"{UID}:{xeno.password}".encode()).decode()
    ui = {"Host": xeno.host, "Authorization": f"Basic {login}", "Cookie": xeno.guard,
          "Accept": "text/html", "Content-Type": "application/x-www-form-urlencoded"}

    def least() -> dict[str, int]:
        samples = []
        for _ in range(LEAK_SAMPLES):
            samples.append(memory_sample(xeno))
            time.sleep(2)
        return min(samples, key=lambda item: item["heap"])

    def row(actor: str, purge: bool) -> None:
        form = {"action": "add", "target": actor, "flag": "None" if purge else "Slow"}
        if purge:
            form["purge"] = "1"
        status, _, _ = http_json("POST", f"{xeno.base}/{UID}/admin/settings/remote-users", ui,
                                 urllib.parse.urlencode(form).encode())
        if status != 200:
            raise AssertionError(f"purge burst: row for {actor}: {status}")

    def posts(who: str, count: int) -> list[dict]:
        stub.add_actor(who)
        made = []
        for number in range(count):
            note = stub.note(who, f"hi {name} purge burst {who} {number}", ident=f"pb-{who}-{number}")
            note["tag"] = [{"type": "Mention", "href": xeno.actor, "name": name}]
            note["to"] = [PUBLIC, xeno.actor]
            code, _ = stub.deliver(who, xeno.inbox, stub.activity(who, "Create", note, ident=f"pb-{who}-c{number}",
                                                                   to=[PUBLIC, xeno.actor]))
            if code not in (200, 202):
                raise AssertionError(f"purge burst: post of {who}: {code}")
            made.append(note)
        return made

    before = least()
    phase(f"purge burst start: {PURGE_BURST_FILLER} objects, heap {before['heap']:,} B, "
          f"VmRSS {before['VmRSS'] // 1024:,} KiB")
    last = before
    for number in range(1, rounds + 1):
        stamp = time.time_ns()
        victim, plain, leaker = f"pbv{number}x{stamp % 10000}", f"pbp{number}x{stamp % 10000}", \
            f"pbe{number}x{stamp % 10000}"
        posts(victim, 30)
        posts(plain, 1)
        leaked = posts(leaker, 1)[0]
        time.sleep(8)
        start = least()
        phase(f"purge burst {number}/{rounds}: posts in, heap {start['heap']:,} B ({start['heap'] - last['heap']:+,})")
        row(stub.actor_id(plain), purge=False)
        time.sleep(5)
        after_row = least()
        phase(f"purge burst {number}/{rounds}: row without Purge, heap {after_row['heap']:,} B "
              f"({after_row['heap'] - start['heap']:+,})")
        actor = stub.actor_id(victim)
        row(actor, purge=True)
        policy = xeno.data / "user" / UID / "policy" / (hashlib.md5(actor.encode()).hexdigest() + ".json")
        deadline = time.monotonic() + 300
        while time.monotonic() < deadline and json.loads(policy.read_text()).get("purged", 0) == 0:
            time.sleep(1)
        if json.loads(policy.read_text()).get("purged", 0) == 0:
            raise AssertionError(f"purge burst: the purge of {victim} never ran")
        time.sleep(5)
        after_purge = least()
        phase(f"purge burst {number}/{rounds}: Purge, heap {after_purge['heap']:,} B "
              f"({after_purge['heap'] - after_row['heap']:+,})")
        status, _, data = http_json(
            "POST", f"{xeno.base}/api/v1/dasyure/erase",
            {"Host": xeno.host, "Accept": "application/json", "x-instance-ui": "1",
             "Content-Type": "application/json", "Authorization": f"Bearer {token}"},
            json.dumps({"id": hashlib.md5(leaked["id"].encode()).hexdigest(), "uri": leaked["id"]}).encode())
        if status != 200:
            raise AssertionError(f"purge burst: erase {status} {data!r}")
        time.sleep(5)
        last = least()
        phase(f"purge burst {number}/{rounds}: erase, heap {last['heap']:,} B "
              f"({last['heap'] - after_purge['heap']:+,}), VmRSS {last['VmRSS'] // 1024:,} KiB")


def leak_mix(xeno: Dasyure, stub: PeerStub, token: str, rounds: int, settle: float,
             artifacts: Path) -> None:
    """Which inbound work keeps memory?  Two series of `rounds` rounds in
    one server.  A round: LEAK_MIX_ACTORS remote actors each follow the
    local user, post a public note, reply to the local post, like it,
    boost it, update their profile and undo the follow -- the kinds the
    production inbox gets.  Series "same" uses the same actors every
    round (memory kept per activity); series "new" makes new actors
    every round, which the server fetches with their keys, and deletes
    them at the end of the round (memory kept per remote identity, as
    production meets hundreds of them).  After each round the drained
    server's least live heap of three samples is taken.  Reported, not
    gated: it is a diagnosis."""
    status, posted = xeno.api("POST", "/api/v1/statuses", token,
                              f"status=leak-mix-target-{time.time_ns()}&visibility=public")
    if status != 200:
        raise AssertionError(f"leak mix: post {status} {posted!r}")
    target = posted.get("uri", "")

    def send(name: str, activity: dict) -> str:
        for _ in range(20):
            try:
                code, _ = stub.deliver(name, xeno.inbox, activity)
            except OSError:
                code = 0
            if code in (200, 202):
                return "accepted"
            if code != 429:
                return f"status-{code}"
            time.sleep(1.0)
        return "busy"

    def actor_work(name: str, number: int, delete: bool) -> list[str]:
        tag = f"mix-{name}-{number}-{time.time_ns()}"
        actor = stub.actor_id(name)
        follow = stub.activity(name, "Follow", xeno.actor, ident=f"{tag}-follow", to=[xeno.actor], cc=[])
        steps = [
            follow,
            stub.activity(name, "Create", stub.note(name, f"leak mix {tag}", ident=f"{tag}-note"),
                          ident=f"{tag}-create"),
            stub.activity(name, "Create",
                          stub.note(name, f"leak mix reply {tag}", ident=f"{tag}-reply", in_reply_to=target),
                          ident=f"{tag}-create-reply", cc=[xeno.actor]),
            stub.activity(name, "Like", target, ident=f"{tag}-like", to=[xeno.actor], cc=[]),
            stub.activity(name, "Announce", target, ident=f"{tag}-announce"),
            stub.activity(name, "Update", dict(stub.actors[name], summary=f"<p>{tag}</p>"),
                          ident=f"{tag}-update"),
            stub.activity(name, "Undo", follow, ident=f"{tag}-undo", to=[xeno.actor], cc=[]),
        ]
        if delete:
            steps.append({"@context": "https://www.w3.org/ns/activitystreams",
                          "id": f"{actor}#delete-{tag}", "type": "Delete", "actor": actor,
                          "object": actor, "to": [PUBLIC]})
        return [send(name, step) for step in steps]

    rows: list[dict] = []
    same = [f"mixsame{index}" for index in range(LEAK_MIX_ACTORS)]
    for name in same:
        stub.add_actor(name)
    try:
        for series in ("same", "new"):
            for number in range(1, rounds + 1):
                names = same if series == "same" else [f"mixnew{number}x{index}"
                                                        for index in range(LEAK_MIX_ACTORS)]
                if series == "new":
                    for name in names:
                        stub.add_actor(name)
                began = time.time()
                with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
                    answers = [answer for answers in pool.map(
                        lambda name: actor_work(name, number, series == "new"), names) for answer in answers]
                took = time.time() - began
                # What the stub kept of this round is not needed again.
                with stub.lock:
                    stub.inbox.clear()
                    stub.served.clear()
                time.sleep(settle)
                samples = [memory_sample(xeno)]
                for _ in range(LEAK_SAMPLES - 1):
                    time.sleep(2)
                    samples.append(memory_sample(xeno, drained_by=0))
                sample = min(samples, key=lambda item: item["heap"])
                counted = {answer: answers.count(answer) for answer in sorted(set(answers))}
                sample.update(series=series, round=number, seconds=round(took, 1), answers=counted)
                rows.append(sample)
                phase(f"leak mix {series} {number}/{rounds}: {len(answers)} activities in {took:.1f}s "
                      f"{counted}, heap {sample['heap']:,} B, VmRSS {sample['VmRSS'] // 1024:,} KiB, "
                      f"RssAnon {sample['RssAnon'] // 1024:,} KiB, {sample['queued']} queued")
    finally:
        (artifacts / "leak-mix.json").write_text(json.dumps(rows, indent=1))
    for series in ("same", "new"):
        heaps = [row["heap"] for row in rows if row["series"] == series]
        if len(heaps) >= 4:
            per_round = (min(heaps[-2:]) - min(heaps[1:3])) / max(1, len(heaps) - 3)
            per_activity = per_round / (LEAK_MIX_ACTORS * (8 if series == "new" else 7))
            phase(f"leak mix {series}: live heap {per_round:+,.0f} B a round from rounds 2-3 to the last two, "
                  f"{per_activity:+,.0f} B an activity")


# The HTTP budget (2 s), the hand-off inside it, and 0.1 s for the
# marker's write and the put: above it the budget did not cut.
SPOOL_SHARE_MAX_MS = 2600


def fanout_latency_tests(xeno: Dasyure, stub: PeerStub, token: str) -> list[str]:
    """Inbox answers during a fan-out of 2,000 copies (the guardian's D2).

    2,000 followers with an inbox each on the stub's lane hosts, one
    public post goes to all of them, and while ready publishes the copies
    the stub delivers activities to the inbox, four a second.  Twice: as
    it is, and with every journal fsync slowed to 1.5 s.  Gated, in both:
    every answer is 202 or 429 with Retry-After; each activity answered
    429 is sent again until 202; the spool's share of an answer is at
    most SPOOL_SHARE_MAX_MS; all copies arrive.  Reported: the end-to-end
    p99 and the 429s, and the fsync times the journal said."""
    failures: list[str] = []
    hosts = LANE_HOSTS[:7]
    made = lane_followers(xeno, stub, {f"fan-{index}": hosts[index % len(hosts)]
                                       for index in range(FANOUT_COPIES)})
    try:
        for label, spec in (("plain", ""), ("slow-fsync", "journal-fsync-slow::0:1.5")):
            xeno.shutdown()
            xeno.extra_env = ["-e", f"DASYURE_FAULT_HANG={spec}"] if spec else []
            restarted = time.time()
            xeno.start()
            xeno.extra_env = []
            wait_spool_started(restarted - 1, failures, f"fanout {label}")
            t0 = time.time()
            marker = f"fanout-{label}-{time.time_ns()}"
            status, answer = xeno.api("POST", "/api/v1/statuses", token,
                                      f"status={marker}&visibility=public")
            if status != 200 and not (label != "plain" and status == 429):
                failures.append(f"fanout {label}: post {status} {answer!r}")
            answers: list[tuple[int, float, bool]] = []
            pending: list[tuple[str, dict]] = []
            accepted: set[str] = set()
            deadline = t0 + 300

            def copies() -> int:
                with stub.lock:
                    return len({item["path"] for item in stub.inbox
                                if item["path"].startswith("/inbox/fan-") and marker in item["raw"]})

            sent = 0
            while time.time() < deadline and (copies() < FANOUT_COPIES or pending):
                if sent < 400 and time.time() < t0 + 120:
                    ident = f"fan-in-{label}-{sent}-{time.time_ns()}"
                    note = stub.note("alice", f"fan probe {ident}", ident=f"{ident}-note")
                    pending.append((ident, stub.activity("alice", "Create", note, ident=ident)))
                    sent += 1
                retry: list[tuple[str, dict]] = []
                for ident, activity in pending:
                    began = time.time()
                    code, _ = stub.deliver("alice", xeno.inbox, activity)
                    answers.append((code, time.time() - began, code == 429))
                    if code in (200, 202):
                        accepted.add(ident)
                    elif code == 429:
                        retry.append((ident, activity))
                    else:
                        failures.append(f"fanout {label}: inbound answered {code}")
                pending = retry
                time.sleep(0.25 if not retry else 2.0)
            lines = log_lines_since(t0 - 2)
            shares = [int(i.get("spool-ms", 0)) for i in lines
                      if i.get("context") == "activitypub.inbound" and i.get("info") == "spool-time"]
            fsyncs = [int(i.get("journal-fsync-ms", 0)) for i in lines
                      if i.get("info") == "gauges" and "journal-fsync-ms" in i]
            ends = [code_time[1] for code_time in answers]
            too_long = [ms for ms in shares if ms > SPOOL_SHARE_MAX_MS]
            busy = sum(1 for a in answers if a[2])
            phase(f"fanout {label}: {copies()}/{FANOUT_COPIES} copies, {len(accepted)} activities in, "
                  f"{busy} answered 429, end-to-end p99 {p99(ends):.2f}s, spool share max "
                  f"{max(shares) if shares else 0} ms p99 {p99([float(x) for x in shares]) if shares else 0:.0f} ms, "
                  f"fsync ms said {fsyncs[-3:]}")
            # With every fsync at 1.5 s each memory state's worker moves
            # about one message in two rounds: the copies and the 429s are
            # reported there, the bound on the inbox's answer is held.
            if label == "plain" and copies() < FANOUT_COPIES:
                failures.append(f"fanout {label}: {copies()} of {FANOUT_COPIES} copies arrived")
            if label == "plain":
                with stub.lock:
                    seen: dict[str, int] = {}
                    for item in stub.inbox:
                        if item["path"].startswith("/inbox/fan-") and marker in item["raw"] \
                                and "t_end" in item:
                            seen[item["path"]] = seen.get(item["path"], 0) + 1
                twice = [p for p, c in seen.items() if c > 1]
                if twice:
                    failures.append(f"fanout {label}: {len(twice)} copies arrived twice")
            if label == "plain" and pending:
                failures.append(f"fanout {label}: {len(pending)} activities never answered 202")
            if too_long:
                failures.append(f"fanout {label}: the spool's share of {len(too_long)} answers passed "
                                f"{SPOOL_SHARE_MAX_MS} ms, max {max(too_long)}")
    finally:
        for path in made:
            path.unlink(missing_ok=True)
    return failures


CRASH_START_S = 60


def hang_phases(xeno: Dasyure, stub: PeerStub, token: str, failures: list[str],
                artifacts: Path) -> None:
    """Every phase that restarts the server with hangs or slow writes armed."""
    failures.extend(stall_tests(xeno, stub, token))
    failures.extend(lane_full_tests(xeno, stub, token))
    failures.extend(fanout_latency_tests(xeno, stub, token))
    # As it runs: no hang, no slowed fsync left from above.
    xeno.shutdown()
    restarted = time.time()
    xeno.start()
    wait_spool_started(restarted - 1, failures, "fanout metadata")
    fanout_metadata(xeno, stub, token, failures, artifacts)


def crash_tests(xeno: Dasyure, stub: PeerStub, token: str) -> list[str]:
    """After any stop the server comes back up with a recoverable state.

    The disk is made to look like a production one -- a few thousand
    terminal jobs and logical markers, thousands of minute buckets in the
    timed folders -- then posts go out to two servers and activities come
    in, two a second, and the process is killed with SIGKILL at a moment
    of that load.  On the same disk it starts again and must: finish its
    start (spool.memory started) within CRASH_START_S, refuse no journal
    line (every message in exactly one state), and move again: posts made
    after the start reach both servers."""
    failures: list[str] = []
    hosts = LANE_HOSTS[:2]
    owners = {f"crash-{index}": host for index, host in enumerate(hosts)}
    known = lane_followers(xeno, stub, owners)
    spool = Path(xeno.data) / "spool" / "p-g"
    made: list[Path] = []
    try:
        # A production-size disk: what the start walks, or must not.
        for index in range(3000):
            shard = spool / "terminal" / "202611" / "abcdef0123456789"[index % 16]
            shard.mkdir(parents=True, exist_ok=True)
            path = shard / f"17951{index:011d}-000.json"
            path.write_text("{}")
            made.append(path)
        for index in range(2000):
            logical = spool / "logical"
            logical.mkdir(parents=True, exist_ok=True)
            path = logical / f"{index:064x}"
            path.write_text(f"17952{index:011d}-000")
            made.append(path)
        # Minute buckets of the last two days, as twenty days of tarpit
        # leave them: empty, named as the server names them.
        for index in range(3000):
            minute = time.strftime("%Y%m%dT%H%MZ", time.gmtime(time.time() - 60 * (index + 2)))
            bucket = spool / "deferred-0" / minute
            bucket.mkdir(parents=True, exist_ok=True)
            made.append(bucket)

        posted: set[str] = set()

        def post(marker: str) -> None:
            status, answer = xeno.api("POST", "/api/v1/statuses", token, f"status={marker}&visibility=public")
            if status == 200:
                posted.add(marker)
            elif status != 429:
                failures.append(f"crash: post {marker}: {status} {answer!r}")

        def deliver(marker: str) -> None:
            note = stub.note("alice", f"crash probe {marker}", ident=f"{marker}-note")
            code, _ = stub.deliver("alice", xeno.inbox, stub.activity("alice", "Create", note, ident=marker))
            # A full tmp answers 429, at once: the sender tries again.
            if code not in (200, 202, 429):
                failures.append(f"crash: inbound {marker}: {code}")

        # Restarted with tmp's worker held and a lane capped: the SIGKILL
        # comes while tmp holds what came in and the lane is full, its
        # server slow (doc/spool-memory.md, Tests).
        slow_lane = fnv_lane(hosts[0])
        xeno.shutdown()
        xeno.extra_env = ["-e", f"DASYURE_FAULT_CAPS=tmp=20,egress-{slow_lane}=3",
                          "-e", "DASYURE_FAULT_HANG=hold:tmp:3:60"]
        restarted_capped = time.time()
        xeno.start()
        xeno.extra_env = []
        wait_spool_started(restarted_capped - 1, failures, "crash")
        stub.inbox_delay["crash-0"] = 4.0
        before: list[str] = []
        loaded = time.time()
        killed_at = loaded + 8 + random.random() * 6
        while time.time() < killed_at:
            marker = f"crash-before-{time.time_ns()}"
            post(marker)
            before.append(marker)
            deliver(f"crash-before-in-{time.time_ns()}")
            time.sleep(0.5)
        stub.inbox_delay.pop("crash-0", None)
        subprocess.run(["docker", "kill", "-s", "KILL", CONTAINER],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        xeno.earlier_log = xeno.log()
        restarted = time.time()
        xeno.start()
        started = None
        while time.time() < restarted + CRASH_START_S + 5:
            found = [item for item in log_lines_since(restarted - 1)
                     if item.get("context") == "spool.memory" and item.get("info") in ("started", "start-failed")]
            if found:
                started = found[0]
                break
            time.sleep(0.5)
        if started is None or started.get("info") != "started":
            failures.append(f"crash: the spool did not start within {CRASH_START_S} s ({started})")
            return failures
        took = started["t"] - restarted
        refused = int(started.get("refused", 0))
        if took > CRASH_START_S:
            failures.append(f"crash: the start took {took:.1f} s, over {CRASH_START_S}")
        if refused:
            failures.append(f"crash: the replay refused {refused} journal lines")
        after = []
        for index in range(4):
            marker = f"crash-after-{index}-{time.time_ns()}"
            after.append(marker)
            post(marker)
        deadline = time.time() + 60
        missing = [(m, o) for m in after for o in owners]
        while missing and time.time() < deadline:
            time.sleep(1)
            missing = [(m, o) for m in after for o in owners if not received_at(stub, o, m)]
        if missing:
            failures.append(f"crash: {len(missing)} deliveries after the restart never arrived")
        # What was answered 200 before the kill arrives too, at least once.
        deadline = time.time() + 120
        early = [(m, o) for m in before if m in posted for o in owners]
        late = early
        while late and time.time() < deadline:
            time.sleep(2)
            late = [(m, o) for m, o in early if not received_at(stub, o, m)]
        twice = [(m, o) for m, o in early if len(received_at(stub, o, m)) > 1]
        if late:
            failures.append(f"crash: {len(late)} deliveries of posts made before the kill never arrived")
        phase(f"crash: posts before the kill: {len(early)} deliveries due, {len(late)} missing, "
              f"{len(twice)} delivered twice")
        phase(f"crash: killed under load, spool started in {took:.1f} s, "
              f"{started.get('live')} live, {refused} refused, {started.get('torn')} torn, "
              f"{len(after) * len(owners) - len(missing)}/{len(after) * len(owners)} delivered after")
    finally:
        for path in known:
            path.unlink(missing_ok=True)
    return failures


def forged_authors(xeno: Dasyure, stub: PeerStub, token: str, artifacts: Path, certificate: Path, key: Path) -> None:
    """A server speaks for its own people and for nobody else's.  A post it
    serves, relays or hands over in an outbox that names a person of another
    server is neither stored nor shown, whichever way it is met; next to
    each goes an honest one the same way, which is."""
    marker = f"forged{time.time_ns()}"
    with PeerStub(authority_host=LANE_HOSTS[0]) as other, \
            tls_fixture(artifacts, other.port, certificate, key) as (port, _):
        other.expose("https", port)
        victim = other.add_actor("victim")
        forger = stub.add_actor("forger", shared_inbox=False)
        hollow = stub.add_actor("hollow", shared_inbox=False)
        stub.actors["hollow"]["type"] = "Group"
        stub.actors["hollow"]["postingRestrictedToMods"] = False

        def pair(way: str) -> list[dict]:
            false = stub.note("forger", f"never-said-{way} {marker}", ident=f"{marker}-false-{way}")
            false["attributedTo"] = victim
            return [false, stub.note("forger", f"really-said-{way} {marker}", ident=f"{marker}-true-{way}")]

        def stolen(way: str) -> dict:
            """Inline, and under an id of the victim's own server."""
            return {**stub.note("forger", f"never-said-{way} {marker}", ident=f"{marker}-stolen-{way}"),
                    "id": f"{other.base}/objects/{marker}-{way}", "attributedTo": victim}

        def send(who: str, kind: str, obj, ident: str) -> None:
            code, answer = stub.deliver(who, xeno.inbox, stub.activity(
                who, kind, obj, ident=f"{marker}-{ident}", to=[PUBLIC, xeno.actor]))
            if code not in (200, 202):
                raise AssertionError(f"forged authors: {ident} answered {code} {answer!r}")

        def stored(text: str) -> bool:
            for path in (xeno.data / "object").rglob("*.json"):
                try:
                    if f"{text} {marker}" in path.read_text(errors="ignore"):
                        return True
                except OSError:
                    pass
            return False

        def settle(ways: list[str]) -> list[str]:
            """Wait for the honest ones, then name the false ones kept."""
            deadline = time.monotonic() + 60
            waiting = list(ways)
            while waiting and time.monotonic() < deadline:
                time.sleep(1)
                waiting = [way for way in waiting if not stored(f"really-said-{way}")]
            if waiting:
                raise AssertionError(f"honest posts not stored: {waiting}")
            time.sleep(6)
            return [way for way in ways if stored(f"never-said-{way}")]

        def search(q: str, **more) -> dict:
            status, seen = xeno.api("GET", "/api/v2/search?" + urllib.parse.urlencode(
                {"q": q, "resolve": "true", **more}), token)
            if status != 200:
                raise AssertionError(f"forged authors: search for {q} answered {status}")
            return seen

        account = search(f"forger@{stub.authority}", type="accounts")["accounts"][0]["id"]

        # Met by a reader who follows nobody there: the post answered, the
        # post quoted, a link looked for, the posts of a profile.
        for number, (parent, quoted) in enumerate(zip(pair("reply"), pair("quote"))):
            mention = [{"type": "Mention", "href": xeno.actor, "name": f"@{UID}@{xeno.host}"}]
            for way, extra in (("reply", {"inReplyTo": parent["id"]}),
                               ("quote", {"quoteUrl": quoted["id"], "quote": quoted["id"], "quoteUri": quoted["id"]})):
                bait = stub.note("forger", f"bait {marker}", ident=f"{marker}-bait-{way}-{number}")
                bait.update({**extra, "to": [PUBLIC, xeno.actor], "tag": mention})
                send("forger", "Create", bait, f"bait-{way}-{number}")
        for note in pair("search"):
            search(note["id"])
        stub.outboxes["forger"] = [
            stub.activity("forger", "Create", note, ident=f"{marker}-profile-{number}")
            for number, note in enumerate([*pair("profile"), stolen("profile")])]
        status, _ = xeno.api("GET", f"/api/v1/accounts/{account}/statuses", token)
        if status != 200:
            raise AssertionError(f"forged authors: the profile's posts answered {status}")
        kept = settle(["reply", "quote", "search", "profile"])

        # Then followed, as a person and as a community: the old posts of
        # the outbox, and what is boosted or relayed after.
        def relayed(way: str) -> list[dict]:
            return [stub.activity("hollow", "Announce",
                                  {"id": f"{note['id']}/create", "type": "Create", "actor": note["attributedTo"],
                                   "object": {**note, "audience": hollow}, "to": [PUBLIC], "cc": [hollow]},
                                  ident=f"{marker}-{way}-{number}", to=[PUBLIC], cc=[f"{stub.base}/followers/hollow"])
                    for number, note in enumerate(pair(way))]
        stub.outboxes["forger"] = [
            stub.activity("forger", "Create", note, ident=f"{marker}-outbox-{number}")
            for number, note in enumerate([stolen("outbox"), *pair("outbox")])]
        stub.outboxes["hollow"] = relayed("threads")
        group = search(f"hollow@{stub.authority}", type="accounts")["accounts"][0]["id"]
        for who in (account, group):
            status, _ = xeno.api("POST", f"/api/v1/accounts/{who}/follow", token, "")
            if status != 200:
                raise AssertionError(f"forged authors: follow answered {status}")
        kept += settle(["outbox", "threads"])
        boosts = pair("boost")
        for number, note in enumerate(boosts):
            send("forger", "Announce", note["id"], f"boost-{number}")
        for activity in relayed("relay"):
            code, _ = stub.deliver("hollow", xeno.inbox, activity)
            if code not in (200, 202):
                raise AssertionError(f"forged authors: the community's relay answered {code}")
        kept += settle(["boost", "relay"])

        # Kept honest, then gone from here and changed there: asked for
        # again, it comes back in another's name.
        again = boosts[1]
        path = xeno.data / "object" / (hashlib.md5(again["id"].encode()).hexdigest() + ".json")
        path.unlink()
        again.update({"attributedTo": victim, "content": f"<p>never-said-again {marker}</p>"})
        (xeno.data / "consistency").mkdir(parents=True, exist_ok=True)
        (xeno.data / "consistency" / "last-run").write_text(str(int(time.time()) - 7 * 3600))

        def asked() -> bool:
            return path.exists() or any(
                again["id"] in line and "content-author-of-another-origin" in line
                for line in xeno.log().splitlines())
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and not asked():
            time.sleep(1)
        if not asked():
            raise AssertionError("the post gone from the store was never asked for again")
        if stored("never-said-again"):
            kept.append("again")
        if kept:
            raise AssertionError(f"posts naming another server's person were stored: {kept}")
        for timeline in ("/api/v1/timelines/home?limit=80", "/api/v1/dasyure/groups", "/api/v1/notifications?limit=40"):
            status, items = xeno.api("GET", timeline, token)
            if status != 200 or "never-said" in json.dumps(items) and marker in json.dumps(
                    [item for item in items if "never-said" in json.dumps(item)]):
                raise AssertionError(f"a post naming another server's person is shown: {timeline} {status}")
        for who in (account, group):
            xeno.api("POST", f"/api/v1/accounts/{who}/unfollow", token, "")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--settle-ms", type=int, default=6000, help="pause between S2S delivery and C2S check")
    parser.add_argument("--no-operf", action="store_true")
    parser.add_argument("--no-nuclei", action="store_true", help="skip the nuclei DAST stage")
    parser.add_argument("--no-crash", action="store_true", help="skip the SIGKILL-under-load restart")
    parser.add_argument("--only-fanout", action="store_true",
                        help="after the start, only the fan-out's metadata count (to compare images)")
    # Opt-in: the phase adds about twelve minutes, so it runs when memory
    # or queue code changes (--leak-rounds 10), not on every gate.
    parser.add_argument("--leak-rounds", type=int, default=0,
                        help=f"fan-outs in the leak phase (off by default; {LEAK_ROUNDS} to run it)")
    parser.add_argument("--leak-settle", type=float, default=5.0,
                        help="seconds after a leak round before memory is taken (65: after the trim)")
    parser.add_argument("--leak-prefill", default="",
                        help="inbound activities sent before the first leak round, in stages "
                             "measured apart (e.g. 6000,6000)")
    parser.add_argument("--only-feeds", action="store_true",
                        help="only the check of feed accounts")
    parser.add_argument("--only-quotes", action="store_true", help="run only the checks of the quotes")
    parser.add_argument("--only-pages", action="store_true", help="run only the check of a Page as a post")
    parser.add_argument("--only-short-public", action="store_true",
                        help="run only the check of the short spellings of the public address")
    parser.add_argument("--only-tag-boost", action="store_true",
                        help="run only the check of a boosted post with a followed hashtag")
    parser.add_argument("--only-bridgy", action="store_true",
                        help="run only the checks of a boost, its Undo and a reply about a post we never fetch")
    parser.add_argument("--only-unanswered", action="store_true",
                        help="run only the checks of the follows nobody answers")
    parser.add_argument("--only-forwarded", action="store_true", help="run only the check of forwarded replies")
    parser.add_argument("--only-forum", action="store_true", help="run only the check of the forum view")
    parser.add_argument("--only-gallery", action="store_true", help="run only the check of the gallery")
    parser.add_argument("--only-profile", action="store_true",
                        help="run only the check that a profile tells each reader of their own likes")
    parser.add_argument("--only-hidden", action="store_true",
                        help="run only the check that a hidden post stays out of Home")
    parser.add_argument("--only-put-off", action="store_true",
                        help="run only the check that a fetch tried later says which post and why")
    parser.add_argument("--only-restarts", action="store_true",
                        help="only what --no-stall and --no-crash leave out: with another "
                             "XENO_CONTAINER it can go at the same time as the rest")
    parser.add_argument("--only-forged", action="store_true",
                        help="only the check that no server speaks for another's people")
    parser.add_argument("--only-self-delete", action="store_true",
                        help="only the checks of an account's Delete of itself")
    parser.add_argument("--only-likes", action="store_true",
                        help="only the check that likes and boosts survive reading Home again")
    parser.add_argument("--only-big-payload", type=int, default=0,
                        help="only the big-payload heap rounds, this many")
    parser.add_argument("--only-federated-leak", type=int, default=0,
                        help="only the federated view's leak rounds, this many")
    parser.add_argument("--only-leak", action="store_true",
                        help="after the start, only the leak rounds")
    parser.add_argument("--idle-minutes", type=int, default=0,
                        help="only: build a spool tree shaped as production's, then let the server "
                             "sit idle this many minutes and print its memory samples")
    parser.add_argument("--leak-mix", type=int, default=0,
                        help="rounds per series of the leak mix (the production inbox's kinds, "
                             "same and new actors); with it, only the leak mix runs")
    parser.add_argument("--media-burst", type=int, default=0,
                        help="only: rounds of parallel GETs of a user's large media, heap after each")
    parser.add_argument("--purge-burst", type=int, default=0,
                        help="only: rounds of a flag row, a Purge and an erase, heap after each")
    parser.add_argument("--no-stall", action="store_true",
                        help="skip the stall test (four hangs, about five minutes)")
    args = parser.parse_args()
    root = Path(os.environ.get("DASYURE_SMOKE_ARTIFACTS", "/dev/shm"))
    artifacts = Path(tempfile.mkdtemp(prefix="dasyure-smoke-", dir=root))
    print(f"artifacts {artifacts}", flush=True)
    vjm = os.environ.get("DASYURE_VJM") or shutil.which("vjm")
    if not vjm:
        raise RuntimeError("vjm not found")
    operf = None if args.no_operf else shutil.which("operf")

    upstream = free_port()
    certificate, key = make_certificate(artifacts, ("localhost", "localhost.localdomain", *LANE_HOSTS))
    os.environ["SSL_CERT_FILE"] = str(certificate)
    with PeerStub() as stub, \
            tls_fixture(artifacts, upstream, certificate, key) as (tls_port, _), \
            tls_fixture(artifacts, stub.port, certificate, key) as (stub_tls_port, _):
        stub.expose("https", stub_tls_port)
        stub.add_actor("alice")
        stub.add_actor("mallory")
        stub.add_actor("eve", shared_inbox=False)  # deliveries to eve hit /inbox/eve, which will answer 410
        stub.add_actor("zoe")  # known to nobody until a search is told to resolve her
        stub.add_actor("quinn")  # follows, unfollows and blocks; nobody else touches her
        stub.add_actor("rhea")  # rejects a follow; nobody else touches her
        for name in ("ivan", "judy", "kim"):  # imported: blocked, followed, muted
            stub.add_actor(name)
        xeno = Dasyure(artifacts, upstream, f"localhost:{tls_port}", certificate)
        if args.media_burst or args.purge_burst:
            xeno.extra_env = ["--cpus", "1"]
        try:
            xeno.start()
            phase("dasyure, tls fixture and stub up")
            # An idle server leaves its filesystem alone: its first passes
            # done, nothing arriving, the metadata calls it makes in a
            # window are counted and must stay under the ceiling.
            time.sleep(IDLE_SETTLE_S)
            idle_calls, idle_report = idle_metadata_ops()
            (artifacts / "idle-strace.txt").write_text(idle_report)
            if idle_calls is None:
                phase(f"idle metadata calls not counted: {idle_report}")
            elif idle_calls > IDLE_CEILING:
                raise AssertionError(
                    f"an idle server made {idle_calls} metadata calls in {IDLE_WINDOW_S} s, "
                    f"over the ceiling of {IDLE_CEILING}:\n{idle_report}")
            else:
                phase(f"an idle server made {idle_calls} metadata calls in {IDLE_WINDOW_S} s "
                      f"(ceiling {IDLE_CEILING})")
            # Minute buckets emptied long ago are taken away while the
            # server runs, not only at its next start: each one left was
            # listed again, with its sixteen shards, on every pass.
            gone_by = []
            for minutes in (30, 31, 32):
                bucket = xeno.data / "spool" / "p-g" / "rate" / time.strftime(
                    "%Y%m%dT%H%MZ", time.gmtime(time.time() - minutes * 60))
                for shard in "0123456789ABCDEF":
                    (bucket / shard).mkdir(parents=True, exist_ok=True)
                gone_by.append(bucket)

            cookie = xeno.oauth_token()
            status, me = xeno.api("GET", "/api/v1/accounts/verify_credentials", cookie)
            if status != 200:
                raise AssertionError(f"verify_credentials: {status}")
            ACCOUNT["id"] = me["id"]
            if args.only_feeds:
                feed_accounts(xeno, stub, cookie)
                print("PASS feeds-only", flush=True)
                return 0
            if args.only_likes:
                likes_survive_reload(xeno, stub, cookie)
                print("PASS likes-only", flush=True)
                return 0
            if args.only_quotes:
                quotes(xeno, stub, cookie)
                quote_consent(xeno, stub, cookie)
                print("PASS quotes-only", flush=True)
                return 0
            if args.only_forwarded:
                forwarded_reply(xeno, stub, cookie)
                print("PASS forwarded-only", flush=True)
                return 0
            if args.only_unanswered:
                unanswered_follow(xeno, stub, cookie)
                unanswered_follow_by_hand(xeno, stub, cookie)
                print("PASS unanswered-only", flush=True)
                return 0
            if args.only_bridgy:
                unfetchable_boost(xeno, stub)
                reply_to_unfetchable(xeno, stub, cookie)
                undo_unfetchable_boost(xeno, stub, cookie)
                print("PASS bridgy-only", flush=True)
                return 0
            if args.only_short_public:
                short_public_address(xeno, stub, cookie)
                print("PASS short-public-only", flush=True)
                return 0
            if args.only_tag_boost:
                boost_with_followed_hashtag(xeno, stub, cookie)
                print("PASS tag-boost-only", flush=True)
                return 0
            if args.only_pages:
                page_is_a_post(xeno, stub, cookie)
                print("PASS pages-only", flush=True)
                return 0
            if args.only_forum:
                forum(xeno, stub, cookie)
                print("PASS forum-only", flush=True)
                return 0
            if args.only_gallery:
                gallery(xeno, stub, cookie)
                print("PASS gallery-only", flush=True)
                return 0
            if args.only_profile:
                profile_to_each_reader(xeno, cookie)
                print("PASS profile-only", flush=True)
                return 0
            if args.only_hidden:
                hidden_from_home(xeno, stub, cookie)
                print("PASS hidden-only", flush=True)
                return 0
            if args.only_put_off:
                object_put_off(xeno, stub)
                print("PASS put-off-only", flush=True)
                return 0
            if args.only_forged:
                forged_authors(xeno, stub, cookie, artifacts, certificate, key)
                print("PASS forged-only", flush=True)
                return 0
            if args.only_self_delete:
                unknown_self_delete(xeno, stub)
                gone_self_delete(xeno, stub)
                print("PASS self-delete-only", flush=True)
                return 0
            if args.only_big_payload:
                big_payload_rounds(xeno, stub, cookie, args.only_big_payload)
                print("DONE big-payload", flush=True)
                return 0
            if args.only_federated_leak:
                only = []
                federated_leak_rounds(xeno, stub, cookie, args.only_federated_leak, only)
                for failure in only:
                    print(f"FAIL: {failure}", flush=True)
                print(("PASS" if not only else "FAIL") + " federated-leak-only", flush=True)
                return 0 if not only else 1
            if args.only_leak:
                only = []
                leak_follow_alice(xeno, stub, cookie)
                leak_rounds(xeno, stub, cookie, args.leak_rounds or LEAK_ROUNDS, args.leak_settle, only, artifacts,
                            tuple(int(n) for n in args.leak_prefill.split(",") if n))
                for failure in only:
                    print(f"FAIL: {failure}", flush=True)
                print(("PASS" if not only else "FAIL") + " leak-only", flush=True)
                return 0 if not only else 1
            if args.idle_minutes:
                # Production's tree: 28 partitions, each state a folder of
                # 16 shards, a few hundred files in the slow states.
                spool = xeno.data / "spool"
                states = ["tmp", "ingress", "validation", "ready", "local", "logical", "rate",
                          "tarpit", "scheduling", "terminal"] + [f"egress-{k}" for k in range(8)] + [f"audience-{k}" for k in range(4)]
                for part in range(28):
                    for state in states:
                        for shard in "0123456789ABCDEF":
                            (spool / f"p-idle{part}" / state / shard).mkdir(parents=True, exist_ok=True)
                for index in range(2000):
                    target = spool / "p-idle0" / ("logical" if index % 4 else "tarpit") / "0"
                    (target / f"idle-{index}.json").write_text("{}")
                phase(f"idle: {sum(1 for _ in spool.rglob('*'))} spool entries; sitting {args.idle_minutes} min")
                time.sleep(args.idle_minutes * 60)
                for line in (xeno.data / "stats" / "memory.txt").read_text().splitlines():
                    fields = line.split("\t")
                    print(f"idle sample {time.strftime('%H:%M', time.localtime(int(fields[0])))} "
                          f"heap={int(fields[1]) / 2**20:.2f} MiB rss={int(fields[2]) / 2**20:.1f} {fields[4]}",
                          flush=True)
                return 0
            if args.media_burst:
                media_burst(xeno, args.media_burst)
                print("DONE media-burst", flush=True)
                return 0
            if args.purge_burst:
                purge_burst(xeno, stub, cookie, args.purge_burst)
                print("DONE purge-burst", flush=True)
                return 0
            if args.leak_mix:
                leak_mix(xeno, stub, cookie, args.leak_mix, args.leak_settle, artifacts)
                print("DONE leak-mix", flush=True)
                return 0
            if args.only_fanout:
                only: list[str] = []
                fanout_metadata(xeno, stub, cookie, only, artifacts)
                for failure in only:
                    print(f"FAIL: {failure}", flush=True)
                print(("PASS" if not only else "FAIL") + " fanout-only", flush=True)
                return 0 if not only else 1
            # The local user follows alice (the stub auto-accepts) so alice's
            # posts reach Home; alice follows back so local posts reach the stub.
            status, found = xeno.api("GET", f"/api/v2/search?q=alice@{stub.authority}&type=accounts&resolve=true", cookie)
            if status != 200 or not found.get("accounts"):
                raise AssertionError(f"account search: {status} {found!r}")
            alice_id = found["accounts"][0]["id"]
            status, _ = xeno.api("POST", f"/api/v1/accounts/{alice_id}/follow", cookie, "")
            if status != 200:
                raise AssertionError(f"follow alice: {status}")
            stub.wait_for("Follow", actor=xeno.actor, timeout=30)
            follow = stub.activity("alice", "Follow", xeno.actor, ident=f"follow-{time.time_ns()}", to=[xeno.actor], cc=[])
            status, data = stub.deliver("alice", xeno.inbox, follow)
            if status != 202:
                raise AssertionError(f"alice follow delivery: {status} {data!r}")
            stub.wait_for("Accept", actor=xeno.actor, timeout=30)
            if args.only_restarts:
                failures: list[str] = []
                hang_phases(xeno, stub, cookie, failures, artifacts)
                failures.extend(crash_tests(xeno, stub, cookie))
                for failure in failures:
                    print(f"FAIL: {failure}", flush=True)
                print(("PASS" if not failures else "FAIL") + " restarts-only", flush=True)
                return 0 if not failures else 1
            local_uris = []
            for what in ("target", "like", "boost", "reply", "undo", "unboost",
                         "react", "hate", "unhate"):
                status, posted = xeno.api("POST", "/api/v1/statuses", cookie,
                                          f"status=local%20{what}%20{time.time_ns()}&visibility=public")
                if status != 200:
                    raise AssertionError(f"local status: {status} {posted!r}")
                local_uris.append(posted["uri"])
            local_uri, local_id = local_uris[0], posted["id"]
            stub.wait_for("Create", actor=xeno.actor, timeout=30)

            # The hate button, from this side.  The target has to be one of
            # alice's notes: a Dislike is addressed to the author, so hating
            # one's own status would deliver to nobody.
            hated = stub.note("alice", f"hateable {time.time_ns()}", ident=f"hateable-{time.time_ns()}")
            create = stub.activity("alice", "Create", hated, ident=f"hateable-create-{time.time_ns()}")
            body_text = json.dumps(create)
            code, _, _ = http_json(
                "POST", xeno.base + "/inbox",
                {"Host": xeno.host, "Content-Type": "application/activity+json",
                 **stub.signed_headers("alice", "POST", "/inbox", xeno.host, body_text.encode())},
                body_text.encode())
            if code not in (200, 202):
                raise AssertionError(f"delivering the hate target: {code}")
            hated_id = ""
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and not hated_id:
                _, home = xeno.api("GET", "/api/v1/timelines/home?limit=80", cookie)
                for entry in home if isinstance(home, list) else []:
                    if entry.get("uri") == hated["id"]:
                        hated_id = entry["id"]
                        break
                if not hated_id:
                    time.sleep(0.5)
            if not hated_id:
                raise AssertionError("the hate target never reached Home")
            status, body = xeno.api("POST", f"/api/v1/statuses/{hated_id}/dislike", cookie, "{}")
            if status != 200 or not body.get("disliked"):
                raise AssertionError(f"C2S dislike: {status} {body!r}")
            stub.wait_for("Dislike", actor=xeno.actor, timeout=30)
            # The vote is also an opinion about the host it came from, and
            # that is what the tarpit reads.  Per reader and not per total:
            # the undo below has to remove the person, not just decrement a
            # number, or breadth would count voices that have gone quiet.
            reputation = (xeno.data / "reputation" /
                          (hashlib.md5(stub.authority.encode()).hexdigest() + ".json"))
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline and not reputation.exists():
                time.sleep(0.2)
            if not reputation.exists():
                raise AssertionError(f"dislike left no reputation at {reputation}")
            recorded = json.loads(reputation.read_text())
            if recorded.get("host") != stub.authority:
                raise AssertionError(f"reputation host: {recorded!r}")
            if list(recorded.get("dislikes", {}).values()) != [1]:
                raise AssertionError(f"reputation after dislike: {recorded!r}")
            voter = next(iter(recorded["dislikes"]))

            status, body = xeno.api("POST", f"/api/v1/statuses/{hated_id}/undislike", cookie, "{}")
            if status != 200 or body.get("disliked"):
                raise AssertionError(f"C2S undislike: {status} {body!r}")
            stub.wait_for("Undo", actor=xeno.actor, timeout=30)

            # Taking it back removes the reader entirely: their last dislike
            # was the only thing making them one of the voices that count.
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                recorded = json.loads(reputation.read_text())
                if voter not in recorded.get("dislikes", {}):
                    break
                time.sleep(0.2)
            if voter in recorded.get("dislikes", {}):
                raise AssertionError(f"undislike left the voter behind: {recorded!r}")
            # Saving one settings panel must write that panel and leave
            # the other fifteen alone.  This is the failure the split
            # introduced and hid: the page said "Settings updated" and
            # wrote nothing, and the other branch would have switched
            # off every checkbox belonging to a page not on screen.
            user_json = xeno.data / "user" / UID / "user.json"
            before = json.loads(user_json.read_text())
            settled = f"smoke bio {time.time_ns()}"
            code, _, _ = http_json(
                "POST", f"{xeno.base}/{UID}/admin/settings/profile",
                {"Host": xeno.host,
                 "Authorization": "Basic " + base64.b64encode(
                     f"{UID}:{xeno.password}".encode()).decode(),
                 "Cookie": xeno.guard,
                 "Content-Type": "application/x-www-form-urlencoded"},
                urllib.parse.urlencode({"name": before.get("name", UID),
                                        "bio": settled}).encode())
            if code not in (200, 302, 303):
                raise AssertionError(f"saving the profile panel: {code}")
            after = json.loads(user_json.read_text())
            if after.get("bio") != settled:
                raise AssertionError(f"the panel did not save: {after.get('bio')!r}")
            for kept in ("bot", "private", "approve_followers", "auto_boost",
                         "repair_follows"):
                if after.get(kept) != before.get(kept):
                    raise AssertionError(
                        f"saving the profile changed {kept}: "
                        f"{before.get(kept)!r} -> {after.get(kept)!r}")
            # A post's own address must open in a browser.  Every note
            # names it as the url a reader should follow, and the whole
            # path below the actor used to be ActivityPub only -- so
            # every link this instance published died on arrival.
            status, posted = xeno.api("POST", "/api/v1/statuses", cookie,
                                      f"status=permalink%20{time.time_ns()}&visibility=public")
            if status != 200:
                raise AssertionError(f"post for the permalink check: {status}")
            code, _, page = http_json(
                "GET", posted["url"],
                {"Host": xeno.host, "Accept": "text/html"})
            if code != 200:
                raise AssertionError(
                    f"the post's own url answers {code} to a browser: {posted['url']}")
            if b"<html" not in page.lower():
                raise AssertionError("the permalink did not render a page")
            code, _, _ = http_json(
                "GET", posted["url"],
                {"Host": xeno.host, "Accept": "application/activity+json"})
            if code != 200:
                raise AssertionError(f"the same url stopped serving ActivityPub: {code}")
            phase("a post's url opens for people and for machines")

            phase("settings panels save in isolation")

            phase("relationships and local target ready")

            # Blocked accounts.  "mallory": followed, then blocked by hand.
            # "eve": follower whose inbox answers 410 to everything we deliver;
            # after three such rejections a "block" row is written for her.
            blocked_targets = {}
            for name in ("mallory", "eve"):
                status, found = xeno.api("GET", f"/api/v2/search?q={name}@{stub.authority}&type=accounts&resolve=true", cookie)
                if status != 200 or not found.get("accounts"):
                    raise AssertionError(f"cannot resolve {name}: {status} {found!r}")
                account = found["accounts"][0]["id"]
                xeno.api("POST", f"/api/v1/accounts/{account}/follow", cookie, "")
                stub.wait_for("Follow", timeout=30, actor=xeno.actor)
                status, posted = xeno.api("POST", "/api/v1/statuses", cookie,
                                          f"status=target%20for%20blocked%20{name}%20{time.time_ns()}&visibility=public")
                blocked_targets[name] = posted["uri"]
                if name == "mallory":
                    status, _ = xeno.api("POST", f"/api/v1/accounts/{account}/block", cookie, "")
                    if status != 200:
                        raise AssertionError(f"block mallory: {status}")
                    # Blocking and muting were one operation, so "blocked"
                    # was reported from the mute list and the two could
                    # never be told apart.  They are separate states now:
                    # a block must say so, and must not claim a mute.
                    status, rel = xeno.api("GET", f"/api/v1/accounts/relationships?id={account}", cookie)
                    if status != 200 or not rel:
                        raise AssertionError(f"relationship after block: {status} {rel!r}")
                    if not rel[0].get("blocking") or rel[0].get("muting"):
                        raise AssertionError(
                            f"block did not register as a block: {rel[0]!r}")
                    # Blocking ends the relationship: we followed mallory a
                    # moment ago, and a blocked account that stays in the
                    # People list is one that still receives everything we
                    # post.  The Undo of our Follow is stopped like
                    # everything else to a blocked side.
                    if rel[0].get("following") or rel[0].get("followed_by"):
                        raise AssertionError(
                            f"block left the follow standing: {rel[0]!r}")
                    mallory_actor = stub.actor_id("mallory")
                    deadline = time.monotonic() + 30
                    while time.monotonic() < deadline and not stopped_going_out(xeno, mallory_actor, "Undo"):
                        time.sleep(0.5)
                    if not stopped_going_out(xeno, mallory_actor, "Undo"):
                        raise AssertionError("the Undo to a blocked account was not stopped")
                    status, following = xeno.api(
                        "GET", "/api/v1/accounts/" + ACCOUNT["id"] + "/following?limit=80", cookie)
                    if status != 200:
                        raise AssertionError(f"following after block: {status}")
                    if any(a["id"] == account for a in following):
                        raise AssertionError(
                            "a blocked account is still in People you follow")
                    # Nothing is refused at the door: the delivery is
                    # taken (202), the row stops it after validation, and
                    # it ends in terminal.  Nothing of it reaches the
                    # user's own files.
                    marker = f"blocked-must-not-land-{time.time_ns()}"
                    # Written to the user: a row on a sender holds for
                    # what comes to the reader who wrote it.
                    refused = stub.note("mallory", marker, ident=marker)
                    refused["to"] = [xeno.actor]
                    refused["cc"] = []
                    refused["tag"] = [{"type": "Mention", "href": xeno.actor}]
                    code, _ = stub.deliver(
                        "mallory", f"{xeno.base}/{UID}/inbox",
                        stub.activity("mallory", "Create", refused,
                                      ident=f"{marker}-create", to=[xeno.actor], cc=[]))
                    if code not in (200, 202):
                        raise AssertionError(
                            f"a blocked account's delivery answered {code}, "
                            "want it taken in")
                    deadline = time.monotonic() + 30
                    stopped = []
                    while time.monotonic() < deadline and not stopped:
                        # Stopped by the row: the validator's account check
                        # or the gate, whichever asks first.
                        stopped = [f for f in spool_files_with(xeno, "terminal", marker)
                                   if '"verdict":"rejected"' in f.read_text().replace(" ", "")]
                        time.sleep(0.5)
                    if not stopped:
                        raise AssertionError(
                            "a blocked account's delivery did not stop in terminal")
                    landed = subprocess.run(
                        ["grep", "-rl", "--exclude-dir=spool", marker, str(xeno.data / "user")],
                        stdout=subprocess.PIPE, text=True).stdout.strip()
                    if landed:
                        raise AssertionError(
                            "a blocked account's post was written to the user's files: "
                            + landed)
                if name == "eve":
                    # The other half of the same distinction, on an account
                    # we do not block: muting must not claim a block.
                    status, _ = xeno.api("POST", f"/api/v1/accounts/{account}/mute", cookie, "")
                    if status != 200:
                        raise AssertionError(f"mute eve: {status}")
                    status, rel = xeno.api("GET", f"/api/v1/accounts/relationships?id={account}", cookie)
                    if status != 200 or not rel:
                        raise AssertionError(f"relationship after mute: {status} {rel!r}")
                    if not rel[0].get("muting") or rel[0].get("blocking"):
                        raise AssertionError(
                            f"mute did not register as a mute: {rel[0]!r}")
                    # Undone at once: eve is the actor of the automatic
                    # block scenario below, and a mute placed by hand
                    # would stand in the way of the machinery that has to
                    # block her on its own.  Unmuting also proves the
                    # state is reversible, which a block is not.
                    status, _ = xeno.api("POST", f"/api/v1/accounts/{account}/unmute", cookie, "")
                    if status != 200:
                        raise AssertionError(f"unmute eve: {status}")
                    status, rel = xeno.api("GET", f"/api/v1/accounts/relationships?id={account}", cookie)
                    if status != 200 or not rel or rel[0].get("muting"):
                        raise AssertionError(
                            f"unmute left the mute standing: {rel!r}")
            stub.inbox_status["eve"] = 410
            # Dasyure stops delivering to an actor after its first permanent
            # failure and retries only days later, so the third consecutive
            # 410 cannot be produced in a smoke run: start the counter at two
            # (the file Dasyure keeps per account) and let the next 410 be
            # the third.
            health = xeno.data / "user" / UID / "account-health"
            health.mkdir(exist_ok=True)
            (health / (hashlib.md5(stub.actor_id("eve").encode()).hexdigest() + ".json")).write_text(
                json.dumps({"actor": stub.actor_id("eve"), "rejections": 2}))
            follow = stub.activity("eve", "Follow", xeno.actor, ident=f"eve-follow-{time.time_ns()}", to=[xeno.actor], cc=[])
            stub.deliver("eve", xeno.inbox, follow)
            stub.wait_for("Accept", timeout=60, actor=xeno.actor)  # eve is a follower now (her inbox said 410)
            xeno.api("POST", "/api/v1/statuses", cookie, f"status=to%20followers%20{time.time_ns()}&visibility=public")
            eve_row = xeno.data / "user" / UID / "policy" / (
                hashlib.md5(stub.actor_id("eve").encode()).hexdigest() + ".json")

            def eve_blocked() -> bool:
                try:
                    item = json.loads(eve_row.read_text())
                except (OSError, ValueError):
                    return False
                return flag_of(item) == "None" and not item.get("resurrected")

            deadline = time.monotonic() + 60
            while time.monotonic() < deadline and not eve_blocked():
                time.sleep(0.5)
            if not eve_blocked():
                raise AssertionError("eve got no block row after three 410s")
            stub.inbox_status.pop("eve")
            phase("mallory blocked by hand, eve blocked automatically")

            account_lists(xeno, stub, cookie)
            phase("account lists exported and imported")

            refused_actor_fetch(xeno, stub)
            phase("an author whose server refuses our fetch with 403 is dropped at once, not retried")

            page_is_a_post(xeno, stub, cookie)
            phase("a Page is a post, and every kind of post follows the rules of a Note")

            short_public_address(xeno, stub, cookie)
            phase("a post to as:Public, as Ghost writes it, is as public as with the whole address")

            boost_with_followed_hashtag(xeno, stub, cookie)
            phase("a boosted post with a followed hashtag is in Home once")

            groups_page(xeno, stub, cookie)
            phase("a followed group is listed and left from the Groups page")

            group_post(xeno, stub, cookie)
            phase("a new post that mentions a community reaches it as a titled Page")

            group_timeline(xeno, stub, cookie)
            phase("a community's threads, old and new, go to the groups timeline only; its comments notify and answers reach it")
            group_menu_post(xeno, stub, cookie)
            phase("a group chosen in the menu gets the post as a public titled Page")
            group_moderation(xeno, stub)
            phase("a community that stops members posting says so, and a ban from it leaves it")
            group_crosspost(xeno, stub, cookie)
            phase("a post for two communities is two posts, one in each")
            lemmy_reads(xeno, stub)
            phase("everything sent to a community reads as Lemmy 0.19.11 reads it")

            outbox_on_follow(xeno, stub, cookie)
            phase("following a person brings the last posts of their outbox, links fetched together")
            unanswered_follow(xeno, stub, cookie)
            phase("a follow unanswered for three days puts the account in the tarpit")
            unanswered_follow_by_hand(xeno, stub, cookie)
            phase("a flag removed by hand stays away, and nobody follows themselves")
            pending_unfollow(xeno, stub, cookie)
            phase("an unfollow before the Accept undoes the Follow sent, to the account")
            rotated_key(xeno, stub)
            phase("a rotated key is read again once and believed; a key not published stays refused")
            remote_policy(xeno, stub, cookie)
            phase("a sender over its maximum waits in rate; a blocked one stops in terminal and loses its follow")
            policy_pages(xeno, stub)
            phase("rows are added, changed and removed by hand on both pages of rules, and flags on their own")
            graph_repair(xeno, stub, cookie)
            phase("a follow lost on our side is asked again; an unfollow stays")

            profile_images(xeno)
            phase("profile avatar and header uploaded from the settings page")

            markdown_mention(xeno, stub, cookie)
            phase("a Markdown mention is linked, not a mailto")

            status_search(xeno, cookie)
            phase("search finds posts by their words, newest first, and pages on")

            share_intent(xeno)
            phase("the share intent the WebFinger names asks who shares and opens their Home")

            activity_intents(xeno, cookie)
            phase("every FEP-3b86 intent is named for the account and the instance, and only asks")

            web_client_sign_in(xeno)
            phase("the web clients' sign-in: apps from a form or JSON with scopes, and /api/v2/instance")

            declared_capabilities(xeno)
            phase("the actor's generator declares RFC 9421 signatures (FEP-844e)")

            followers_sync_sent(xeno, stub, cookie)
            phase("a post to followers carries their digest, signed, and the list answers only the signed (FEP-8fcf)")

            rfc9421_deliveries(xeno, stub, cookie)
            phase("deliveries are signed RFC 9421 where the peer declares it, and again the older way when refused")

            #  After the signatures: a 403 also has the server sign the
            #  older way for that host from then on.
            refused_delivery(xeno, stub)
            phase("a delivery refused with 403 is one warning, not an error")

            followers_sync(xeno, stub, cookie)
            phase("a digest of followers that differs has the list read and the follows mended (FEP-8fcf)")

            search_consent(xeno, stub, cookie)
            phase("search finds a Federated post only as its author allows, by the copy's name first (FEP-5feb, FEP-268d)")

            problem_details(xeno, stub)
            phase("the inbox refuses in Problem Details, with its status and a title only (FEP-c180)")

            thread_backfill(xeno, stub, cookie)
            phase("a thread opened is read again from its context, once in six hours, and ours is served (FEP-f228)")

            forwarded_reply(xeno, stub, cookie)
            phase("a reply forwarded by another server is read from its author's, never as it was told")

            account_move(xeno, stub)
            phase("an account moves from the Resettling card, is read-only, and after 45 days leaves a tombstone (FEP-7628)")

            remote_emoji(xeno, stub, cookie)
            phase("the custom emoji of a post are fetched together and each cached here")

            quotes(xeno, stub, cookie)
            phase("a quote shows the quoted post, and one written here goes to followers only")

            quote_consent(xeno, stub, cookie)
            phase("a quote is shown with its author's consent, asked for, given and withdrawn both ways (FEP-044f)")

            forum(xeno, stub, cookie)
            phase("Home and a hashtag grouped by discussion, with the replies that are new")

            gallery(xeno, stub, cookie)
            phase("the photos a user chose, seen by that user alone, until their author takes them away")

            profile_to_each_reader(xeno, cookie)
            phase("a profile tells each reader of their own likes and boosts, and a visitor of none")

            hidden_from_home(xeno, stub, cookie)
            phase("a post hidden by its reader stays out of Home when Home is read again")

            object_put_off(xeno, stub)
            phase("a post whose server does not answer is tried later, and the log says which and why")

            like_once(xeno, stub, cookie)
            phase("a post liked twice by one account notifies once, and the Undo removes it")

            notification_dismiss(xeno, cookie)
            phase("a notification is dismissed alone, the Mastodon way")

            delete_answered(xeno, stub, cookie)
            phase("a post that was answered is deleted like any other")

            gone_self_delete(xeno, stub)
            phase("a gone account's Delete of itself is taken, anything else it signs is refused")

            unknown_self_delete(xeno, stub)
            phase("an unknown account's Delete of itself is taken without its key, a known one's is verified")

            blocked_marked(xeno, stub, cookie)
            phase("whom the user blocked stays in the federated timeline marked for the user only, and leaves a thread")

            block_form(xeno, stub, cookie)
            phase("a Block is applied only in its exact form, says its outcome, and an Undo leaves it standing")

            federated_user_rule(xeno, stub, cookie)
            phase("a message is in its users' timelines or in the federated one, never both")

            home_filters(xeno, stub, cookie)
            phase("Home filters: exclude_direct, exclude_reblogs, exclude_quotes, exclude_replies; a thread stays")

            only_languages(xeno, stub, cookie)
            phase("posts in a language the reader does not take leave Home; none named, or naming the reader, stay")

            likes_survive_reload(xeno, stub, cookie)
            phase("a like and a boost stay shown on reading Home again, on a post and on a boosted post")

            purge_clears_disk(xeno, stub, cookie)
            phase("a flag with Purge clears the disk of an account and keeps it off")

            erase_from_server(xeno, stub, cookie)
            phase("a remote post deleted from the server by the administrator leaves nothing on the disk")

            authorized_fetch(xeno, stub, cookie)
            phase("authorized fetch: signed GETs only, key-only actors, blocked signers refused, keys fetched as /actor")

            slow_clients(xeno)
            phase("slow clients: silent, trickled headers, late or slow bodies dropped; 100 requests per connection")
            long_target(xeno)
            phase("an over-long request target is answered 414 and warned about")

            follow_again(xeno, stub, cookie)
            phase("a follower who follows again gets its Accept again")
            remove_follower(xeno, stub, cookie)
            phase("a follower removed by the owner leaves the list and gets a Reject")
            same_activity_at_once(xeno, stub)
            phase("one Announce at three inboxes at once: no error for the race")
            optional_garbage_quiet(xeno, stub, cookie)
            phase("an optional count answered with HTML is quiet, at debug")

            unfetched_author(xeno, stub, cookie)
            phase("a post and an author never fetched both open")
            boost_shows_booster(xeno, stub, cookie)
            phase("a boost by someone followed shows in Home as theirs, and goes when taken back")

            unfetchable_boost(xeno, stub)
            phase("a boost of an object we never fetch is let go")

            reply_to_unfetchable(xeno, stub, cookie)
            phase("a mention in a reply to an object we never fetch is notified")

            undo_unfetchable_boost(xeno, stub, cookie)
            phase("the Undo of a boost of an unfetchable post is done at once, not retried")

            consistency_removes_broken(xeno, stub, cookie)
            phase("the consistency run removes an entry and a notification broken for days")

            consistency_removes_own_deleted(xeno, stub, cookie)
            phase("a notification about a purged own post goes at the next consistency run, nobody asked")
            feed_accounts(xeno, stub, cookie)
            phase("a feed is an account: added from a page, read, capped at 40, migrated, deleted")

            cases = expand_cases(awaited(build_cases(xeno, stub, local_uris, local_id, args.settle_ms)))
            status, before = xeno.api("GET", "/api/v1/notifications?limit=80", cookie)
            for name, label in (("mallory", "manual"), ("eve", "automatic")):
                already = sum(1 for n in (before if status == 200 else []) if name in (n.get("account") or {}).get("acct", ""))
                cases.update(expand_cases(awaited(blocked_actor_cases(
                    xeno, stub, name, label, blocked_targets[name], args.settle_ms,
                    already))))
            # One local target per recorded peer, so replayed conversations never
            # share counters; the local user follows each replaying actor so the
            # replayed posts reach Home, as the peer's did during recording.
            from record_peers import PEERS
            targets = {}
            for peer in sorted(p.name for p in CORPUS.iterdir() if (p / "s2s").is_dir()):
                actor_name = f"{peer}-{PEERS[peer]['uid']}"
                stub.add_actor(actor_name)
                status, found = xeno.api("GET", f"/api/v2/search?q={actor_name}@{stub.authority}&type=accounts&resolve=true", cookie)
                if status != 200 or not found.get("accounts"):
                    raise AssertionError(f"cannot resolve {actor_name}: {status} {found!r}")
                xeno.api("POST", f"/api/v1/accounts/{found['accounts'][0]['id']}/follow", cookie, "")
                count = len(list((CORPUS / peer / "s2s").glob("*.json")))
                targets[peer] = []
                for index in range(count):
                    status, posted = xeno.api("POST", "/api/v1/statuses", cookie,
                                              f"status=target%20{index}%20for%20{peer}%20{time.time_ns()}&visibility=public")
                    if status == 200:
                        targets[peer].append(posted["uri"])
            for peer in targets:
                stub.wait_for("Accept", timeout=30, actor=xeno.actor)  # our follows were accepted
            phase(f"following {len(targets)} replaying actors")
            # For each recorded Mastodon-API peer: its own stub actor (so the
            # replayed follow/unfollow/block never touch another session's
            # relationship) and a note by it already known to Dasyure, the
            # target the recorded client calls liked, boosted and replied to.
            ids = {}
            for peer in sorted(p.name for p in CORPUS.iterdir() if (p / "c2s.json").exists()):
                exchanges = json.loads((CORPUS / peer / "c2s.json").read_text())
                recorded_note = next((urllib.parse.unquote(e["path"].split("q=", 1)[1].split("&", 1)[0])
                                      for e in exchanges if e["label"] == "search_status"), "")
                if not recorded_note:
                    continue
                actor = f"c2s-{peer}"
                stub.add_actor(actor)
                known = stub.note(actor, f"known note {time.time_ns()}", ident=f"known-{peer}-{time.time_ns()}")
                stub.deliver(actor, xeno.inbox, stub.activity(actor, "Create", known, ident=f"create-known-{peer}-{time.time_ns()}"))
                status, found = xeno.api("GET", f"/api/v2/search?q={actor}@{stub.authority}&type=accounts&resolve=true", cookie)
                if status != 200 or not found.get("accounts"):
                    raise AssertionError(f"cannot resolve {actor}: {status} {found!r}")
                note_id = None
                for _ in range(30):
                    status, hits = xeno.api("GET", f"/api/v2/search?q={urllib.parse.quote(known['id'], safe='')}&type=statuses&resolve=true", cookie)
                    if status == 200 and hits.get("statuses"):
                        note_id = hits["statuses"][0]["id"]
                        break
                    time.sleep(1)
                if not note_id:
                    raise AssertionError(f"dasyure never showed {actor}'s known note")
                ids[peer] = {"actor": actor, "actor_id": found["accounts"][0]["id"], "note_id": note_id,
                             "note_url": known["id"], "recorded_note_url": recorded_note}
            cases.update(expand_cases(c2s_corpus_sessions(xeno, stub, ids, args.settle_ms)))
            phase("c2s corpus sessions ready")
            cases.update(expand_cases(awaited(corpus_sessions(xeno, stub, targets, args.settle_ms))))
            # Stagger the session starts: 27 clients hitting the C2S API in the
            # same millisecond trip Dasyure's rate limiter (429), which no
            # real client population does.
            for index, steps in enumerate(cases.values()):
                steps.insert(0, {"pause_ms": 200 * index})  # spread the burst: dispatch latency grows with it
            # The version the instance reports is declared in one place,
            # and this is that place -- read, not repeated.  It used to
            # be typed into the nodeinfo assertions as well, so renaming
            # a release meant remembering two files and finding out
            # about the second from a failing gate.
            declared = (ROOT / "src/app/dasyure_version.ads").read_text()
            version = "+".join(
                re.search(rf'\b{name}\s*:\s*constant String\s*:=\s*"([^"]+)"', declared).group(1)
                for name in ("Version", "Codename"))
            cases.update(expand_cases(json.loads(
                (ROOT / "smoketest/http_cases.json").read_text()
                .replace("__XENO_VERSION__", version))))
            book, coverage = compile_book(fragments=(), http_cases=cases)
            book.write(artifacts / "smoke.jmx", encoding="utf-8", xml_declaration=True)
            (artifacts / "coverage.json").write_text(json.dumps(coverage, indent=1))
            (artifacts / "fixture.properties").write_text(
                f"app_host=localhost\napp_scheme=https\napp_port={tls_port}\ncanonical_host={xeno.host}\n"
                #  UTC, because the server counts its synthetic days from
                #  its own clock: between local midnight and UTC midnight
                #  the local date is a day ahead, and the bound this feeds
                #  moves out from under the answer.
                f"synthetic_days={max(0, (datetime.now(timezone.utc).date() - date(2026, 8, 25)).days)}\n"
                f"login_password_encoded={urllib.parse.quote(xeno.password, safe='')}\ntoken={cookie}\n")
            phase(f"book compiled: {len(cases)} sessions")

            profiler = None
            if operf:
                (artifacts / "oprofile").mkdir()
                # Coarser sampling than the default: the default rate throttles and loses samples.
                profiler = subprocess.Popen([operf, "-p", str(xeno.pid()), "-d", str(artifacts / "oprofile"),
                                             "--events=cpu_clk_unhalted:30000045", "--callgraph"],
                                            stdout=(artifacts / "operf.log").open("w"), stderr=subprocess.STDOUT)
                time.sleep(1)
            with (artifacts / "vjm.log").open("w") as log:
                result = subprocess.run([vjm, "-t", str(artifacts / "smoke.jmx"), "-p", str(artifacts / "fixture.properties"),
                                         "-l", str(artifacts / "results.bin")],
                                        stdout=log, stderr=subprocess.STDOUT, timeout=600)
            if profiler:
                profiler.send_signal(signal.SIGINT)
                profiler.wait(timeout=60)
            phase(f"vjm finished exit={result.returncode}")

            dead_instances(xeno, stub, cookie)
            phase("a Missing Host is not contacted, what it sends is stopped, and its row is removed by hand")

            known_stranger_gets_audience(xeno, stub, cookie)
            phase("audience: a public post and its Delete reach a known server where nobody follows, a followers-only post does not")

            named_reply_is_no_vote(xeno, stub, cookie)
            phase("a titled reply to a post that is no poll is a reply, not a vote")

            eight_lanes(xeno, stub, cookie)
            phase("four servers in four lanes are delivered to at once, each one at a time and in order")

            upgrade_into_lanes(xeno, stub, cookie)
            phase("deliveries left in the old egress and deferred move into their lanes at start and go out")

            stats_page(xeno)
            phase("the stats page shows the run to the administrator and to nobody else")

            follow_requests(xeno, stub, cookie)
            phase("a locked account is asked, answers, and the asker is told either way")

            account_expiry(xeno)
            phase("accounts past the administrator's days without posts or a profile are removed, and no other")

            forged_authors(xeno, stub, cookie, artifacts, certificate, key)
            phase("a post naming another server's person is not stored or shown, whichever way it comes")

            # ---- instance policy: shut out, and the one road back ----
            #
            # An automatic instance block means the probes found this peer
            # blocks or silences us.  What must then be true, and what no
            # case above covers, is that nothing it sends is taken in --
            # not accepted and hidden, refused.  That is what is checked
            # here; the road back is covered below.  Run last all the
            # same, because a block severs every follow with that host
            # and the cases above need theirs.
            phase("instance policy: reciprocal block")
            policy_failures = []
            left = [bucket.name for bucket in gone_by if bucket.exists()]
            if left:
                policy_failures.append(f"empty minute buckets of long ago were not taken away: {left}")
            peer_host = stub.authority_host
            peer_digest = hashlib.md5(peer_host.encode()).hexdigest()
            table = xeno.data / "policy"
            table.mkdir(exist_ok=True)

            # The state under test, not the probe that leads to it: a
            # "block" row on the peer, as the conversion writes one.
            stub.policy_stance = "silence"
            stub.policy_subjects = [xeno.host.split(":")[0]]
            (table / (peer_digest + ".json")).write_text(json.dumps(
                {"schema": 1, "target": peer_host, "reason": "block", "origin": "automatic",
                 "resurrected": False, "created": int(time.time()), "changed": int(time.time())}))

            # Taken in, never refused at the door, and stopped in terminal.
            shut_id = f"policy-shut-{time.time_ns()}"
            shut = stub.activity(
                "mallory", "Create",
                stub.note("mallory", "shut out", ident=f"{shut_id}-note"),
                ident=shut_id)
            status, _ = stub.deliver("mallory", xeno.inbox, shut)
            if status not in (200, 202):
                policy_failures.append(
                    f"a blocked instance was refused at the door: {status}")
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and not spool_files_with(xeno, "terminal", shut_id):
                time.sleep(0.5)
            if not spool_files_with(xeno, "terminal", shut_id):
                policy_failures.append("what a blocked instance sent did not stop in terminal")

            # Readmission is not driven from here.  It needs the sweep
            # running inside the server, and a probe published from
            # another process is not noticed by a running one -- so a
            # scenario that asked for it from outside would prove
            # nothing.  The sweep's own halves are covered by
            # dasyure_instance_sweep_selftest: the lists are read, and
            # a host read off one becomes a probe job in the spool.
            stub.policy_stance = "clear"
            stub.policy_subjects = []
            phase(f"instance policy: {len(policy_failures)} failures")

            # A malformed Cookie header makes libmicrohttpd say so; what it
            # says is an XULF line like every other, not bare text.
            # Not "cookie": that name holds the OAuth token the checks
            # after this one sign with.
            for bad_cookie in ("a=b c", 'a="b', ";;=;", "a=b;c", "\x01=\x02"):
                try:
                    http_json("GET", f"{xeno.base}/", {"Host": xeno.host, "Cookie": bad_cookie})
                except (OSError, ValueError):
                    pass
            time.sleep(1)
            library = [line for line in xeno.log().splitlines() if "Cookie header" in line]
            bare = [line for line in library if not line.startswith("{")]
            if bare:
                policy_failures.append(f"libmicrohttpd wrote bare lines: {bare[:2]!r}")
            if "is not the first option" in xeno.log():
                policy_failures.append("libmicrohttpd: the logger is not its first option")
            phase(f"library messages: {len(library)} as XULF, {len(bare)} bare")

            try:
                protocol_health(xeno, stub, cookie)
                phase("a domain answering badly more than one time in ten is flagged Malformed ActivityPub, once")
            except AssertionError as error:
                policy_failures.append(str(error))

            failures = list(policy_failures)
            try:
                check_results(artifacts / "results.jtl", cases)
            except AssertionError as error:
                failures.append(str(error))
            log = xeno.log()
            (artifacts / "dasyure.log").write_text(log)
            errors = [line for line in log.splitlines() if '"level":"error"' in line]
            if errors:
                failures.append(f"{len(errors)} error lines in dasyure log (see dasyure.log)")
            stub.dump(artifacts)
            # A refusal the stub was told to make is not ours to count.
            bad_signatures = [item for item in stub.inbox if item["signature"] not in ("ok", "refused-rfc9421")]
            if bad_signatures:
                failures.append(f"{len(bad_signatures)} deliveries from dasyure failed signature verification")
            phase(f"checks done: {len(stub.inbox)} activities received by stub, {len(errors)} log errors")

            if not args.no_nuclei:
                failures.extend(nuclei_dast(xeno, cookie, local_id, artifacts))

            # Last: it restarts the server with hangs armed, and the errors
            # those hangs make are what it is looking for.
            if not args.no_stall:
                hang_phases(xeno, stub, cookie, failures, artifacts)
            # Memory held after work comes back: the fan-out again and again.
            if args.leak_rounds:
                try:
                    leak_rounds(xeno, stub, cookie, args.leak_rounds, args.leak_settle, failures,
                                artifacts)
                except AssertionError as error:
                    failures.append(f"leak rounds: {error}")
            # After the hangs: a SIGKILL under load, and the start again.
            if not args.no_crash:
                failures.extend(crash_tests(xeno, stub, cookie))

            if profiler and (artifacts / "oprofile").exists():
                session = ["--session-dir", str(artifacts / "oprofile")]
                report = subprocess.run(["opreport", *session, "--long-filenames"],
                                        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout
                (artifacts / "opreport-libraries.txt").write_text(report)
                print(report[:2000], flush=True)
                # Symbols and callers come from the unstripped twin shipped in the image.
                images = artifacts / "img"
                images.mkdir(exist_ok=True)
                subprocess.run(["docker", "cp", f"{CONTAINER}:/usr/local/lib/dasyure/dasyure", str(images / "dasyure")],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                if (images / "dasyure").exists():
                    symbols = subprocess.run(["opreport", *session, "-l", f"--image-path={images}", "/usr/local/bin/dasyure"],
                                             text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout
                    (artifacts / "opreport-symbols.txt").write_text(symbols)
                    callers = subprocess.run(["opreport", *session, "-c", f"--image-path={images}", "/usr/local/bin/dasyure"],
                                             text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout
                    (artifacts / "opreport-callgraph.txt").write_text(callers)
                    print("\n".join(symbols.splitlines()[:25]), flush=True)
                phase("oprofile report")
            for failure in failures:
                print(f"FAIL: {failure}", flush=True)
            print(("PASS" if not failures else "FAIL") + f" smoke; artifacts {artifacts}", flush=True)
            return 0 if not failures else 1
        finally:
            # Keep the log even when a phase fails before the checks.
            (artifacts / "dasyure.log").write_text(xeno.log())
            stub.dump(artifacts)
            xeno.stop()


if __name__ == "__main__":
    sys.exit(main())
