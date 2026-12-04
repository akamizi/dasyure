#!/usr/bin/env python3
"""Compile HTTP scenarios into one VJM testbook, without issuing HTTP requests.

Fragments retain their assertions and per-session ordering. This compiler is
also used to audit coverage: a missing or malformed fragment is a hard error.
Legacy Python scenarios are not silently counted as migrated.
"""
import argparse
import copy
import json
import re
from pathlib import Path
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
FRAGMENTS = (
    ("boundary", "tests/native_http_boundary.jmx"),
    ("client", "tests/native_http_client.jmx"),
    ("public", "tests/native_http_application.jmx"),
    ("c2s", "tests/native_http_login.jmx"),
    ("media", "tests/native_http_media.jmx"),
    ("s2s-negative", "tests/native_http_s2s.jmx"),
    ("s2s-signed", "tests/native_http_signed_inbox.jmx"),
)


def expand_cases(cases):
    expanded = {}
    for name, requests in cases.items():
        steps = []
        for request in requests:
            if request.get("login"):
                steps.extend([
                    {"path": "/loginuser/admin", "status": 302, "accept": "text/html"},
                    {"path": "/oauth/stabbypossum-ui-login", "status": 200, "body_contains": ["passwd"]},
                    {"path": "/oauth/stabbypossum-ui-login", "method": "POST", "status": 303,
                     "headers": {"Content-Type": "application/x-www-form-urlencoded"},
                     "body": "login=loginuser&passwd=${__P(login_password_encoded)}"}])
            else:
                steps.append(request)
        expanded[name] = steps
    return expanded


#  Asks for the URL until jq finds what is awaited in the answer, read on
#  standard input: Home is longer than one argument may be.
AWAIT = ('url=$1 host=$2 auth=$3; shift 3; n=0; while [ $n -lt 30 ]; do '
         'curl -s -m 10 -H "Host: $host" -H "Authorization: $auth" "$url" '
         '| jq -e "$@" >/dev/null 2>&1 && exit 0; n=$((n+1)); sleep 2; done; exit 1')


def append_await(tree, label, request):
    condition = (f". as $response | {request['json_check']}" if "json_check" in request
                 else "tostring | contains($text)" if "body_contains" in request
                 else "tostring | contains($text) | not")
    arguments = ["-c", AWAIT, "await",
                 "${__P(app_scheme,http)}://${__P(app_host)}:${__P(app_port)}" + request["path"],
                 "${__P(canonical_host)}", request["headers"]["Authorization"],
                 "--arg", "host", "${__P(canonical_host)}"]
    for key, value in (request.get("json_args", {}) if "json_check" in request
                       else {"text": (request.get("body_contains") or request["body_excludes"])[0]}).items():
        arguments.extend(("--arg", key, value))
    arguments.append(condition)
    sampler = ET.SubElement(tree, "SystemSampler", testname=label, enabled="true")
    ET.SubElement(sampler, "boolProp", name="SystemSampler.checkReturnCode").text = "true"
    for key, value in (("command", "sh"), ("expectedReturnCode", "0"), ("timeout", "90000")):
        ET.SubElement(sampler, "stringProp", name="SystemSampler." + key).text = value
    element = ET.SubElement(sampler, "elementProp", name="SystemSampler.arguments", elementType="Arguments")
    values = ET.SubElement(element, "collectionProp", name="Arguments.arguments")
    for value in arguments:
        argument = ET.SubElement(values, "elementProp", name="", elementType="Argument")
        ET.SubElement(argument, "stringProp", name="Argument.value").text = value
    ET.SubElement(tree, "hashTree")


def append_http_cases(destination, cases):
    """Declarative replacements for response-only Python smoke tests.

    Each old test is a separate session. Its requests stay ordered; different
    tests may run concurrently. No request is executed by this compiler.
    """
    coverage = {}
    for name, requests in cases.items():
        group = ET.SubElement(destination, "ThreadGroup", testname=name, enabled="true")
        ET.SubElement(group, "stringProp", name="ThreadGroup.num_threads").text = "1"
        controller = ET.SubElement(group, "elementProp", name="ThreadGroup.main_controller", elementType="LoopController")
        ET.SubElement(controller, "stringProp", name="LoopController.loops").text = "1"
        tree = ET.SubElement(destination, "hashTree")
        ET.SubElement(tree, "CookieManager", testname="isolated-session", enabled="true")
        ET.SubElement(tree, "hashTree")
        assertion_count = 0
        for index, request in enumerate(requests):
            if "pause_ms" in request:
                # Ordered pause inside the session: lets the asynchronous
                # spool settle between an S2S delivery and its C2S check.
                pause = ET.SubElement(tree, "TestAction", testname=f"{name}/{index}/pause", enabled="true")
                for key, value in (("ActionProcessor.action", "1"), ("ActionProcessor.target", "0")):
                    ET.SubElement(pause, "intProp", name=key).text = value
                ET.SubElement(pause, "stringProp", name="ActionProcessor.duration").text = str(int(request["pause_ms"]))
                ET.SubElement(tree, "hashTree")
                continue
            if request.get("await"):
                append_await(tree, f"{name}/{index}/await", request)
            sampler = ET.SubElement(tree, "HTTPSamplerProxy", testname=f"{name}/{index}", enabled="true")
            for field, value in (("domain", "${__P(app_host)}"), ("port", "${__P(app_port)}"),
                                 ("protocol", "${__P(app_scheme,http)}"), ("path", request["path"]), ("method", request.get("method", "GET"))):
                ET.SubElement(sampler, "stringProp", name="HTTPSampler." + field).text = value
            ET.SubElement(sampler, "boolProp", name="HTTPSampler.follow_redirects").text = "false"
            if "body" in request:
                ET.SubElement(sampler, "boolProp", name="HTTPSampler.postBodyRaw").text = "true"
                args = ET.SubElement(sampler, "elementProp", name="HTTPsampler.Arguments", elementType="Arguments")
                collection = ET.SubElement(args, "collectionProp", name="Arguments.arguments")
                arg = ET.SubElement(collection, "elementProp", name="", elementType="HTTPArgument")
                ET.SubElement(arg, "boolProp", name="HTTPArgument.always_encode").text = "false"
                ET.SubElement(arg, "stringProp", name="Argument.value").text = request["body"]
            nested = ET.SubElement(tree, "hashTree")
            manager = ET.SubElement(nested, "HeaderManager", testname="request-headers", enabled="true")
            headers = ET.SubElement(manager, "collectionProp", name="HeaderManager.headers")
            request_headers = {"Host": "${__P(canonical_host)}",
                               "Accept": request.get("accept", "application/activity+json")}
            request_headers.update(request.get("headers", {}))
            for header, value in request_headers.items():
                item = ET.SubElement(headers, "elementProp", name="", elementType="Header")
                ET.SubElement(item, "stringProp", name="Header.name").text = header
                ET.SubElement(item, "stringProp", name="Header.value").text = value
            ET.SubElement(nested, "hashTree")
            checks = [("response_code", 8, str(request["status"]))]
            for key, field, kind in (("body_contains", "response_data", 16),
                                     ("body_excludes", "response_data", 48),
                                     ("headers_contain", "response_headers", 16),
                                     ("headers_match", "response_headers", 2)):
                checks.extend((field, kind, value) for value in request.get(key, []))
            for key, kind in (("body_equals", 8), ("body_match", 1)):
                if key in request:
                    value = request[key]
                    # VJM trims XML character data. Escape edge whitespace
                    # in a fully anchored regex to keep exact byte checks.
                    if key == "body_equals" and value != value.strip():
                        value = "\\A" + re.escape(value).replace("\\\n", "\\n").replace("\\\r", "\\r") + "\\z"
                        kind = 1
                    checks.append(("response_data", kind, value))
            for number, (field, kind, value) in enumerate(checks):
                assertion = ET.SubElement(nested, "ResponseAssertion", testname=f"{name}/{index}/check-{number}", enabled="true")
                strings = ET.SubElement(assertion, "collectionProp", name="Asserion.test_strings")
                ET.SubElement(strings, "stringProp", name="expected").text = value
                ET.SubElement(assertion, "stringProp", name="Assertion.test_field").text = "Assertion." + field
                ET.SubElement(assertion, "intProp", name="Assertion.test_type").text = str(kind)
                ET.SubElement(nested, "hashTree")
            assertion_count += len(checks)
            for variable, expression in request.get("capture_json", {}).items():
                capture = ET.SubElement(nested, "JSONPostProcessor", testname="capture-" + variable, enabled="true")
                for key, value in (("referenceNames", variable), ("jsonPathExprs", expression),
                                   ("match_numbers", "1"), ("defaultValues", "MISSING")):
                    ET.SubElement(capture, "stringProp", name="JSONPostProcessor." + key).text = value
                ET.SubElement(nested, "hashTree")
            if "json_check" in request:
                # Complex JSON invariants remain part of the VJM sequence.
                # jq receives arguments directly (no shell, no HTTP client).
                extractor = ET.SubElement(nested, "RegexExtractor", testname="response-document", enabled="true")
                for key, value in (("refname", "response_document"), ("regex", "(?s)\\A(.*)\\z"),
                                   ("template", "$1$"), ("match_number", "1"),
                                   ("default", "INVALID_JSON"), ("useHeaders", "false")):
                    ET.SubElement(extractor, "stringProp", name="RegexExtractor." + key).text = value
                ET.SubElement(nested, "hashTree")
                check = ET.SubElement(tree, "SystemSampler", testname=f"{name}/{index}/json", enabled="true")
                ET.SubElement(check, "boolProp", name="SystemSampler.checkReturnCode").text = "true"
                for key, value in (("command", "jq"), ("expectedReturnCode", "0"), ("timeout", "5000")):
                    ET.SubElement(check, "stringProp", name="SystemSampler." + key).text = value
                arguments = ET.SubElement(check, "elementProp", name="SystemSampler.arguments", elementType="Arguments")
                values = ET.SubElement(arguments, "collectionProp", name="Arguments.arguments")
                command_args = ["-n", "-e", "--argjson", "response", "${response_document}",
                                "--arg", "host", "${__P(canonical_host)}"]
                for key, value in request.get("json_args", {}).items():
                    command_args.extend(("--arg", key, value))
                command_args.append(request["json_check"])
                for value in command_args:
                    argument = ET.SubElement(values, "elementProp", name="", elementType="Argument")
                    ET.SubElement(argument, "stringProp", name="Argument.value").text = value
                ET.SubElement(tree, "hashTree")
                assertion_count += 1
        coverage[name] = {"source": "smoketest/http_cases.json", "samplers": len(requests), "assertions": assertion_count}
    return coverage


def pairs(tree):
    children = list(tree)
    if len(children) % 2:
        raise ValueError("JMX node without matching hashTree")
    for index in range(0, len(children), 2):
        node, nested = children[index:index + 2]
        if nested.tag != "hashTree":
            raise ValueError(f"Missing hashTree after {node.tag}")
        yield node, nested


def localize_settlement_delays(tree):
    """VJM flattens sampler timers; use an ordered pause, not a global delay."""
    rebuilt = []
    for node, nested in pairs(tree):
        if node.tag == "HTTPSamplerProxy":
            for timer, timer_tree in list(pairs(nested)):
                if timer.tag != "ConstantTimer":
                    continue
                if timer.get("testname") != "asynchronous-spool-settlement":
                    continue
                duration = timer.findtext("stringProp[@name='ConstantTimer.delay']")
                if not duration or not duration.isdigit():
                    raise ValueError("Invalid settlement delay")
                pause = ET.Element("TestAction", testname="await-spool", enabled="true")
                for name, value in (("ActionProcessor.action", "1"),
                                    ("ActionProcessor.target", "0")):
                    ET.SubElement(pause, "intProp", name=name).text = value
                ET.SubElement(pause, "stringProp", name="ActionProcessor.duration").text = duration
                rebuilt.extend((pause, ET.Element("hashTree")))
                nested.remove(timer)
                nested.remove(timer_tree)
        localize_settlement_delays(nested)
        rebuilt.extend((node, nested))
    tree[:] = rebuilt


def compile_book(root=ROOT, fragments=FRAGMENTS, http_cases=None):
    result = ET.Element("jmeterTestPlan", version="1.2", properties="5.0", jmeter="5.6.3")
    top = ET.SubElement(result, "hashTree")
    ET.SubElement(top, "TestPlan", testname="Stabbypossum HTTP testbook", enabled="true")
    destination = ET.SubElement(top, "hashTree")
    coverage = {}
    for group, filename in fragments:
        source = ET.parse(root / filename).getroot()
        top_pairs = list(pairs(source.find("hashTree")))
        if len(top_pairs) != 1 or top_pairs[0][0].tag != "TestPlan":
            raise ValueError(f"Unexpected test plan: {filename}")
        members = list(pairs(top_pairs[0][1]))
        globals_ = [(n, t) for n, t in members if not n.tag.endswith("ThreadGroup")]
        groups = [(n, t) for n, t in members if n.tag.endswith("ThreadGroup")]
        if not groups:
            raise ValueError(f"No thread group: {filename}")
        samplers = assertions = 0
        for number, (node, nested) in enumerate(groups):
            node, nested = copy.deepcopy(node), copy.deepcopy(nested)
            node.set("testname", f"{group}/{number}")
            inherited = [copy.deepcopy(item) for pair in globals_ for item in pair]
            nested[:] = inherited + list(nested)
            localize_settlement_delays(nested)
            for sampler in nested.iter("HTTPSamplerProxy"):
                samplers += 1
                sampler.set("testname", group + "/" + sampler.get("testname", "request"))
                for prop in sampler.iter("stringProp"):
                    if prop.get("name") == "HTTPSampler.port":
                        prop.text = "${__P(" + (group if group in ("boundary", "client") else "app") + "_port)}"
                    elif prop.get("name") == "HTTPSampler.domain" and group not in ("boundary", "client"):
                        prop.text = "${__P(app_host)}"
            assertions += len(list(nested.iter("ResponseAssertion")))
            destination.extend((node, nested))
        coverage[group] = {"source": filename, "samplers": samplers, "assertions": assertions}
    if http_cases is not None:
        coverage.update(append_http_cases(destination, http_cases))
    return ET.ElementTree(result), coverage


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--response-only", action="store_true",
                        help="run the migrated response-only cases on an existing fixture")
    args = parser.parse_args()
    cases = expand_cases(json.loads((ROOT / "smoketest/http_cases.json").read_text()))
    book, coverage = compile_book(fragments=() if args.response_only else FRAGMENTS,
                                 http_cases=cases)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    book.write(args.output, encoding="utf-8", xml_declaration=True)
    args.output.with_suffix(".coverage.json").write_text(json.dumps(coverage, indent=2) + "\n")
    print(json.dumps(coverage, indent=2))


if __name__ == "__main__":
    main()
