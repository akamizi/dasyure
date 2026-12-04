"""Launch the response-only testbook. No Python HTTP client or assertions.

The JTL gate checks execution completeness and VJM's assertion results.
Vegeta marks expected 4xx responses unsuccessful even when their assertions
pass, so status alone and the JTL success column are not the verdict.
"""
import csv
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import socket
import time
from contextlib import contextmanager
from datetime import date
from urllib.parse import quote

from testbook import ROOT, compile_book, expand_cases


def make_certificate(artifacts, names=("localhost",)):
    cert, key = artifacts / "tls-cert.pem", artifacts / "tls-key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                    "-days", "1", "-subj", f"/CN={names[0]}",
                    "-addext", "subjectAltName=" + ",".join(f"DNS:{n}" for n in names),
                    "-keyout", str(key), "-out", str(cert)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return cert, key


@contextmanager
def tls_fixture(artifacts, upstream_port, cert=None, key=None):
    """A trusted local TLS proxy, as in production behind the ingress.

    The fixture advertises https and issues Secure cookies: don't weaken
    cookie policy or bypass certificate checks just to test through HTTP.
    """
    if cert is None:
        cert, key = make_certificate(artifacts)
    with socket.socket() as reserved:
        reserved.bind(("127.0.0.1", 0))
        port = reserved.getsockname()[1]
    with (artifacts / "tls.log").open("w") as log:
        proc = subprocess.Popen(["socat",
            f"OPENSSL-LISTEN:{port},bind=127.0.0.1,reuseaddr,fork,cert={cert},key={key},verify=0",
            f"TCP:127.0.0.1:{int(upstream_port)}"], stdout=log, stderr=log)
        try:
            for _ in range(100):
                if proc.poll() is not None:
                    raise RuntimeError("TLS fixture failed; see tls.log")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                        break
                except OSError:
                    time.sleep(0.05)
            else:
                raise TimeoutError("TLS fixture did not start")
            yield port, cert
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


def check_results(path, cases):
    expected = {f"{name}/{index}": str(request["status"])
                for name, requests in cases.items()
                for index, request in enumerate(requests) if "pause_ms" not in request}
    expected.update({f"{name}/{index}/json": "200"
                     for name, requests in cases.items()
                     for index, request in enumerate(requests) if "json_check" in request})
    expected.update({f"{name}/{index}/await": "200"
                     for name, requests in cases.items()
                     for index, request in enumerate(requests) if request.get("await")})
    seen = set()
    problems = []
    with Path(path).open(newline="") as stream:
        for row in csv.DictReader(stream):
            label = row["label"]
            if label not in expected or label in seen:
                problems.append(f"unexpected or duplicate VJM result: {label}")
                continue
            seen.add(label)
            if row["responseCode"] != expected[label]:
                problems.append(f"{label}: HTTP {row['responseCode']}, expected {expected[label]}")
            elif row["failureMessage"] or row["responseMessage"] != "OK":
                problems.append(f"{label}: {row['failureMessage']} {row['responseMessage']}")
    if seen != expected.keys():
        problems.append(f"missing VJM results: {sorted(expected.keys() - seen)}")
    if problems:
        # Every mismatch, not just the first: one run must say everything.
        raise AssertionError("\n".join(problems))


def run_response_book(host, port, login_password=""):
    executable = os.environ.get("STABBYPOSSUM_VJM") or shutil.which("vjm")
    if not executable:
        raise RuntimeError("VJM is required: install vjm or set STABBYPOSSUM_VJM")
    cases = expand_cases(json.loads((ROOT / "smoketest/http_cases.json").read_text()))
    artifact_root = Path(os.environ.get("STABBYPOSSUM_SMOKE_ARTIFACTS", tempfile.gettempdir()))
    artifact_root.mkdir(parents=True, exist_ok=True)
    artifacts = Path(tempfile.mkdtemp(prefix="stabbypossum-vjm-", dir=artifact_root))
    book, coverage = compile_book(fragments=(), http_cases=cases)
    book.write(artifacts / "http-testbook.jmx", encoding="utf-8", xml_declaration=True)
    (artifacts / "coverage.json").write_text(json.dumps(coverage, indent=2))
    if any(ch in host for ch in "\r\n"):
        raise ValueError("Invalid fixture hostname")
    with tls_fixture(artifacts, port) as (tls_port, certificate):
        (artifacts / "fixture.properties").write_text(
            f"app_host=localhost\napp_scheme=https\napp_port={tls_port}\ncanonical_host={host}\n"
            f"synthetic_days={max(0, (date.today() - date(2026, 8, 25)).days)}\n"
            f"login_password_encoded={quote(login_password, safe='')}\n")
        with (artifacts / "vjm.log").open("w") as log:
            subprocess.run([executable, "-t", str(artifacts / "http-testbook.jmx"),
                            "-p", str(artifacts / "fixture.properties"),
                            "-l", str(artifacts / "results.bin")],
                           check=True, timeout=120, stdout=log, stderr=subprocess.STDOUT,
                           env={**os.environ, "SSL_CERT_FILE": str(certificate)})
    check_results(artifacts / "results.jtl", cases)
    print(f"ok VJM: {len(cases)} HTTP scenarios; artifacts={artifacts}", flush=True)
