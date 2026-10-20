"""Offline checks: consolidating HTTP scenarios must not drop coverage."""
import unittest
import csv
import tempfile
from pathlib import Path
import xml.etree.ElementTree as ET

from testbook import FRAGMENTS, ROOT, compile_book, localize_settlement_delays, pairs
from vjm_runner import check_results


class TestbookTests(unittest.TestCase):
    def test_jtl_verdict_checks_expected_errors_and_completeness(self):
        cases = {"negative": [{"status": 404}]}
        fields = ["label", "responseCode", "responseMessage", "failureMessage", "success"]
        good = dict(zip(fields, ["negative/0", "404", "OK", "", "false"]))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "result.jtl"
            def save(rows):
                with path.open("w", newline="") as stream:
                    writer = csv.DictWriter(stream, fieldnames=fields)
                    writer.writeheader()
                    writer.writerows(rows)
            save([good])
            check_results(path, cases)
            for rows in ([], [good, good],
                         [dict(good, responseCode="200")],
                         [dict(good, failureMessage="assertion failed")],
                         [dict(good, responseMessage="connection refused")]):
                save(rows)
                with self.assertRaises(AssertionError):
                    check_results(path, cases)

    def test_all_native_samplers_and_assertions_survive(self):
        book, coverage = compile_book()
        samplers = assertions = 0
        for group, filename in FRAGMENTS:
            source = ET.parse(ROOT / filename)
            expected_samplers = len(source.findall(".//HTTPSamplerProxy"))
            expected_assertions = len(source.findall(".//ResponseAssertion"))
            self.assertEqual(coverage[group]["samplers"], expected_samplers)
            self.assertEqual(coverage[group]["assertions"], expected_assertions)
            samplers += expected_samplers
            assertions += expected_assertions
        self.assertEqual(len(book.findall(".//HTTPSamplerProxy")), samplers)
        self.assertEqual(len(book.findall(".//ResponseAssertion")), assertions)

    def test_per_session_request_order_is_preserved(self):
        book, _ = compile_book()
        for group, filename in FRAGMENTS:
            original = ET.parse(ROOT / filename)
            before = [node.get("testname") for node in original.iter("HTTPSamplerProxy")]
            after = [node.get("testname")[len(group) + 1:]
                     for node in book.iter("HTTPSamplerProxy")
                     if node.get("testname", "").startswith(group + "/")]
            self.assertEqual(before, after)

    def test_only_settlement_timer_becomes_ordered_pause(self):
        tree = ET.fromstring('''<hashTree>
          <HTTPSamplerProxy testname="read"/><hashTree>
            <ConstantTimer testname="asynchronous-spool-settlement">
              <stringProp name="ConstantTimer.delay">4000</stringProp>
            </ConstantTimer><hashTree/>
            <ResponseAssertion testname="must exist"/><hashTree/>
          </hashTree>
        </hashTree>''')
        localize_settlement_delays(tree)
        nodes = list(pairs(tree))
        self.assertEqual([node.tag for node, _ in nodes], ["TestAction", "HTTPSamplerProxy"])
        self.assertEqual(nodes[0][0].findtext("stringProp"), "4000")
        self.assertEqual(len(list(nodes[1][1].iter("ResponseAssertion"))), 1)
        self.assertEqual(len(list(tree.iter("ConstantTimer"))), 0)

    def test_malformed_jmx_is_rejected(self):
        for xml in ("<hashTree><TestPlan/></hashTree>",
                    "<hashTree><TestPlan/><stringProp/></hashTree>"):
            with self.assertRaises(ValueError):
                list(pairs(ET.fromstring(xml)))

    def test_missing_fragment_is_not_silently_omitted(self):
        with self.assertRaises(FileNotFoundError):
            compile_book(fragments=(("missing", "does-not-exist.jmx"),))


if __name__ == "__main__":
    unittest.main()
