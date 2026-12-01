"""Tests for lambda/signup.py with a fake boto3 (nothing is sent).

Run:  python3 -m unittest discover -s tests -v
"""

import importlib
import json
import os
import sys
import types
import unittest
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "lambda"))

SECRET = "test-secret"


class FakeSES:
    def __init__(self):
        self.sent = []
        self.fail = False

    def send_email(self, **kwargs):
        if self.fail:
            raise RuntimeError("SES down")
        self.sent.append(kwargs)
        return {"MessageId": "x"}


def load(cap="3"):
    ses = FakeSES()
    fake_boto3 = types.ModuleType("boto3")
    fake_boto3.client = lambda name: ses
    sys.modules["boto3"] = fake_boto3
    os.environ.update(
        RECIPIENTS="a@example.com, b@example.com",
        FROM_ADDRESS="website@example.org",
        ORIGIN_SECRET=SECRET,
        DAILY_CAP=cap,
    )
    sys.modules.pop("signup", None)
    mod = importlib.import_module("signup")
    return mod, ses


def event(data=None, json_body=True, wants_json=True, secret=SECRET, method="POST", raw=None):
    headers = {"x-origin-verify": secret} if secret is not None else {}
    if json_body:
        headers["content-type"] = "application/json"
        body = raw if raw is not None else json.dumps(data or {})
    else:
        headers["content-type"] = "application/x-www-form-urlencoded"
        body = raw if raw is not None else urllib.parse.urlencode(data or {})
    if wants_json:
        headers["accept"] = "application/json"
    return {"headers": headers, "body": body, "requestContext": {"http": {"method": method}}}


GOOD = {"first": "Ann", "last": "Lee", "email": "ann@example.com"}


class SignupTests(unittest.TestCase):
    def setUp(self):
        self.m, self.ses = load()

    def call(self, *a, **kw):
        r = self.m.handler(event(*a, **kw), None)
        body = json.loads(r["body"]) if r.get("body", "").startswith("{") else r.get("body")
        return r, body

    # --- access and method ---
    def test_missing_secret_is_403(self):
        r, _ = self.call(GOOD, secret=None)
        self.assertEqual(r["statusCode"], 403)
        self.assertEqual(self.ses.sent, [])

    def test_wrong_secret_is_403(self):
        r, _ = self.call(GOOD, secret="nope")
        self.assertEqual(r["statusCode"], 403)

    def test_get_is_405(self):
        r, _ = self.call(GOOD, method="GET")
        self.assertEqual(r["statusCode"], 405)

    # --- happy paths ---
    def test_json_signup_sends_email(self):
        r, b = self.call(GOOD)
        self.assertEqual(r["statusCode"], 200)
        self.assertTrue(b["ok"])
        msg = self.ses.sent[0]
        self.assertEqual(msg["Destination"]["ToAddresses"], ["a@example.com", "b@example.com"])
        self.assertEqual(msg["ReplyToAddresses"], ["ann@example.com"])
        self.assertIn("Ann Lee", msg["Content"]["Simple"]["Subject"]["Data"])

    def test_form_post_redirects_to_thank_you(self):
        r, _ = self.call(GOOD, json_body=False, wants_json=False)
        self.assertEqual(r["statusCode"], 303)
        self.assertEqual(r["headers"]["Location"], "/prayer-letters/thank-you/")

    def test_whitespace_collapsed(self):
        self.call({"first": " Ann\n\tB ", "last": "Lee", "email": "ann@example.com"})
        self.assertIn("Ann B Lee", self.ses.sent[0]["Content"]["Simple"]["Subject"]["Data"])

    # --- bad input: "check your details" ---
    def test_missing_name_is_400_with_message(self):
        r, b = self.call({"first": "", "last": "Lee", "email": "ann@example.com"})
        self.assertEqual(r["statusCode"], 400)
        self.assertIn("valid email", b["error"])
        self.assertEqual(self.ses.sent, [])

    def test_bad_email_form_post_redirects_to_check_details(self):
        r, _ = self.call({**GOOD, "email": "nope"}, json_body=False, wants_json=False)
        self.assertEqual(r["headers"]["Location"], "/prayer-letters/?error=1#signup")

    def test_bad_json_is_400(self):
        r, _ = self.call(raw="{not json")
        self.assertEqual(r["statusCode"], 400)

    # --- honeypot ---
    def test_honeypot_pretends_success(self):
        r, b = self.call({**GOOD, "website": "spam.example"})
        self.assertEqual(r["statusCode"], 200)
        self.assertTrue(b["ok"])
        self.assertEqual(self.ses.sent, [])

    # --- everything else: "try again in 5 minutes" ---
    def test_too_large_is_try_later(self):
        r, b = self.call(raw="x" * 5000)
        self.assertEqual(r["statusCode"], 413)
        self.assertEqual(b["error"], self.m.TRY_LATER)

    def test_ses_failure_is_try_later_and_logged(self):
        self.ses.fail = True
        r, b = self.call(GOOD)
        self.assertEqual(r["statusCode"], 502)
        self.assertEqual(b["error"], self.m.TRY_LATER)

    def test_ses_failure_form_post_redirects_to_busy(self):
        self.ses.fail = True
        r, _ = self.call(GOOD, json_body=False, wants_json=False)
        self.assertEqual(r["headers"]["Location"], "/prayer-letters/?error=busy#signup")

    def test_ses_failure_does_not_use_up_cap(self):
        self.ses.fail = True
        for _ in range(5):
            self.call(GOOD)
        self.ses.fail = False
        r, _ = self.call(GOOD)
        self.assertEqual(r["statusCode"], 200)

    # --- daily cap (DAILY_CAP=3 in these tests) ---
    def test_cap_blocks_after_limit(self):
        for _ in range(3):
            r, _ = self.call(GOOD)
            self.assertEqual(r["statusCode"], 200)
        r, b = self.call(GOOD)
        self.assertEqual(r["statusCode"], 503)
        self.assertEqual(b["error"], self.m.TRY_LATER)
        self.assertEqual(len(self.ses.sent), 3)

    def test_cap_form_post_redirects_to_busy(self):
        for _ in range(3):
            self.call(GOOD)
        r, _ = self.call(GOOD, json_body=False, wants_json=False)
        self.assertEqual(r["headers"]["Location"], "/prayer-letters/?error=busy#signup")

    def test_cap_logs_dropped_signup(self):
        from io import StringIO
        from contextlib import redirect_stdout
        for _ in range(3):
            self.call(GOOD)
        out = StringIO()
        with redirect_stdout(out):
            self.call({"first": "Bo", "last": "Diaz", "email": "bo@example.com"})
            self.call({"first": "Cy", "last": "Ng", "email": "cy@example.com"})
        log = out.getvalue()
        self.assertEqual(log.count("daily cap of 3 reached"), 1)
        self.assertIn("NOT SENT (cap): Bo Diaz <bo@example.com>", log)
        self.assertIn("NOT SENT (cap): Cy Ng <cy@example.com>", log)

    def test_cap_resets_next_day(self):
        for _ in range(4):
            self.call(GOOD)
        self.m._sent["day"] = "2000-01-01"  # pretend the count is from yesterday
        r, _ = self.call(GOOD)
        self.assertEqual(r["statusCode"], 200)

    def test_honeypot_does_not_use_up_cap(self):
        for _ in range(5):
            self.call({**GOOD, "website": "spam"})
        r, _ = self.call(GOOD)
        self.assertEqual(r["statusCode"], 200)

    # --- spam in name fields: pretend success, send nothing ---
    def test_url_in_name_is_dropped(self):
        spam = "New message :https://www.222commission.org/prayer-letters/:"
        r, b = self.call({"first": spam, "last": spam, "email": "spammer@example.com"})
        self.assertEqual(r["statusCode"], 200)
        self.assertTrue(b["ok"])
        self.assertEqual(self.ses.sent, [])

    def test_spam_form_post_redirects_to_thank_you(self):
        r, _ = self.call({"first": "Visit www.example.ru", "last": "x", "email": "a@example.com"},
                         json_body=False, wants_json=False)
        self.assertEqual(r["headers"]["Location"], "/prayer-letters/thank-you/")
        self.assertEqual(self.ses.sent, [])

    def test_spam_variants_dropped(self):
        for name in ["http://x.co", "buy now <b>", "a@b.com", "x" * 51, "cheap.com deals",
                     "[url]", "name=value", "foo/bar", "under_score"]:
            self.call({"first": name, "last": "Lee", "email": "ann@example.com"})
        self.assertEqual(self.ses.sent, [])

    def test_spam_is_logged_and_not_counted(self):
        from io import StringIO
        from contextlib import redirect_stdout
        out = StringIO()
        with redirect_stdout(out):
            for _ in range(5):
                self.call({"first": "http://spam", "last": "x", "email": "s@example.com"})
        self.assertIn("SPAM DROPPED: http://spam x <s@example.com>", out.getvalue())
        for _ in range(3):  # cap is 3 in tests; spam must not have used it up
            r, _ = self.call(GOOD)
            self.assertEqual(r["statusCode"], 200)

    def test_real_names_still_accepted(self):
        self.m, self.ses = load(cap="100")
        names = [("Mary-Jane", "O'Brien"), ("José", "Muñoz"), ("J.R.", "Smith Jr."),
                 ("Anne Marie", "van der Berg"), ("Nguyễn", "Thị Lan"), ("Hubbard", "Harvey")]
        for first, last in names:
            r, _ = self.call({"first": first, "last": last, "email": "ann@example.com"})
            self.assertEqual(r["statusCode"], 200, (first, last))
        self.assertEqual(len(self.ses.sent), len(names))


if __name__ == "__main__":
    unittest.main()
