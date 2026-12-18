import json
import unittest
from pathlib import Path


class LibraryFlowTest(unittest.TestCase):
    def test_book_lookup_after_renewal(self):
        for carrier in ("asterisk", "telnyx"):
            with self.subTest(carrier=carrier):
                source = json.loads(
                    Path(__file__).with_name(f"flow-{carrier}.json").read_text()
                )
                participants = source["participants"]
                desk = participants["receptionist"]
                results = participants["p1"]
                self.assertEqual(
                    results["tools"].get("search_books"), desk["tools"]["search_books"]
                )
                self.assertNotIn("data_request", results["tools"])
                self.assertEqual(results["transfers"], ["receptionist"])
                self.assertNotIn("variable_permissions", desk)
                self.assertIn("read_variables", results["prompt"])
                self.assertNotIn("Do not use any tool", results["prompt"])
                self.assertIn("@tool:search_books", results["prompt"])
                for mention in results["prompt_mentions"]:
                    text = (
                        results["prompt"]
                        .encode()[mention["start"] : mention["end"]]
                        .decode()
                    )
                    self.assertEqual(text, mention["text"])
                searches = [
                    mention["target"]
                    for mention in results["prompt_mentions"]
                    if mention.get("tool_ref") == "search_books"
                ]
                self.assertEqual(searches, [desk["tools"]["search_books"]])
