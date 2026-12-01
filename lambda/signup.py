"""Prayer-letter signup handler for 222commission.org.

Receives the form POST (JSON from the page's script, or a plain form post when
JavaScript is off), validates it, and emails the signup to the ministry via SES.
"""

import base64
import hmac
import json
import os
import re
import urllib.parse
from datetime import datetime, timezone

import boto3

ses = boto3.client("sesv2")

RECIPIENTS = [r.strip() for r in os.environ["RECIPIENTS"].split(",") if r.strip()]
FROM_ADDRESS = os.environ["FROM_ADDRESS"]
ORIGIN_SECRET = os.environ["ORIGIN_SECRET"]

THANK_YOU_PATH = "/prayer-letters/thank-you/"
ERROR_PATH = "/prayer-letters/?error=1#signup"  # bad input: "check your details"
BUSY_PATH = "/prayer-letters/?error=busy#signup"  # anything else: "try again in 5 minutes"
TRY_LATER = "Sorry, we couldn't sign you up right now. Please try again in 5 minutes."
EMAIL_RE = re.compile(r"^[^@\s<>\"',;]+@[^@\s<>\"',;]+\.[A-Za-z]{2,}$")
MAX_BODY = 4096
NAME_MAX = 50

# Real names never contain links or these characters; spam bots put URLs and
# "New message :https://..." text in name fields. Hyphens, apostrophes, periods
# and accented letters stay allowed.
SPAM_NAME_RE = re.compile(r"https?|://|www\.|\.(com|org|net|ru|xyz|info|top)\b|[/\\<>@:\[\]{}=_|]", re.I)

# Daily send cap, kept in this instance's memory (no database). With reserved
# concurrency 1 there is normally one instance; the count resets when AWS
# replaces it (every few hours), so this is a rough brake on cost, not exact.
DAILY_CAP = int(os.environ.get("DAILY_CAP", "50"))
_sent = {"day": None, "count": 0}


def _response(status, payload, wants_json, redirect_to=None):
    if not wants_json and redirect_to:
        return {"statusCode": 303, "headers": {"Location": redirect_to}, "body": ""}
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json", "Cache-Control": "no-store"},
        "body": json.dumps(payload),
    }


def _clean(value, limit):
    if not isinstance(value, str):
        return ""
    # Collapse whitespace/control characters so nothing odd lands in the email.
    return re.sub(r"\s+", " ", value).strip()[:limit]


def handler(event, context):
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    wants_json = "application/json" in headers.get("accept", "")

    # Only accept requests that came through CloudFront.
    if not hmac.compare_digest(headers.get("x-origin-verify", ""), ORIGIN_SECRET):
        return {"statusCode": 403, "body": "Forbidden"}

    method = event.get("requestContext", {}).get("http", {}).get("method", "")
    if method != "POST":
        return _response(405, {"ok": False, "error": "Method not allowed"}, True)

    body = event.get("body") or ""
    if event.get("isBase64Encoded"):
        body = base64.b64decode(body).decode("utf-8", "replace")
    if len(body) > MAX_BODY:
        return _response(413, {"ok": False, "error": TRY_LATER}, wants_json, BUSY_PATH)

    if headers.get("content-type", "").startswith("application/json"):
        try:
            data = json.loads(body)
        except ValueError:
            data = {}
        if not isinstance(data, dict):
            data = {}
    else:
        data = {k: v[0] for k, v in urllib.parse.parse_qs(body).items()}

    # Honeypot: real visitors never see or fill this field. Pretend success.
    if _clean(data.get("website"), 200):
        print("honeypot tripped; dropped")
        return _response(200, {"ok": True}, wants_json, THANK_YOU_PATH)

    first = _clean(data.get("first"), 80)
    last = _clean(data.get("last"), 80)
    email = _clean(data.get("email"), 254)

    # Spam: pretend success (so bots don't adapt), send nothing, don't count it
    # toward the daily cap. Logged so a rare false positive can be found.
    if any(len(n) > NAME_MAX or SPAM_NAME_RE.search(n) for n in (first, last)):
        print(f"SPAM DROPPED: {first[:60]} {last[:60]} <{email}>")
        return _response(200, {"ok": True}, wants_json, THANK_YOU_PATH)

    if not first or not last or not EMAIL_RE.match(email):
        return _response(
            400,
            {"ok": False, "error": "Please enter your first name, last name, and a valid email."},
            wants_json,
            ERROR_PATH,
        )

    now = datetime.now(timezone.utc)
    today = now.strftime("%Y-%m-%d")
    if _sent["day"] != today:
        _sent["day"], _sent["count"] = today, 0
    if _sent["count"] >= DAILY_CAP:
        if _sent["count"] == DAILY_CAP:
            print(f"daily cap of {DAILY_CAP} reached; further signups are logged, not emailed")
            _sent["count"] += 1  # log the cap line once per day
        # Logged so a real signup can be recovered from CloudWatch Logs.
        print(f"NOT SENT (cap): {first} {last} <{email}>")
        return _response(503, {"ok": False, "error": TRY_LATER}, wants_json, BUSY_PATH)

    submitted = now.strftime("%Y-%m-%d %H:%M UTC")
    text = (
        "New prayer letter signup from 222commission.org\n\n"
        f"Name:  {first} {last}\n"
        f"Email: {email}\n"
        f"Date:  {submitted}\n\n"
        "Reply to this email to respond to them directly.\n"
    )

    try:
        ses.send_email(
            FromEmailAddress=f"222 Commission Website <{FROM_ADDRESS}>",
            Destination={"ToAddresses": RECIPIENTS},
            ReplyToAddresses=[email],
            Content={
                "Simple": {
                    "Subject": {"Data": f"Prayer letter signup: {first} {last}", "Charset": "UTF-8"},
                    "Body": {"Text": {"Data": text, "Charset": "UTF-8"}},
                }
            },
        )
    except Exception as exc:  # noqa: BLE001 - log and tell the visitor to retry
        print(f"SES send failed: {exc!r}")
        print(f"NOT SENT (error): {first} {last} <{email}>")
        return _response(502, {"ok": False, "error": TRY_LATER}, wants_json, BUSY_PATH)

    _sent["count"] += 1
    print(f"signup sent for {email}")
    return _response(200, {"ok": True}, wants_json, THANK_YOU_PATH)
