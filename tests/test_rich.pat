"""patdyn.rich: URLs, e-mail addresses and UUIDs as pydantic reads them
(the expected texts are pydantic 2's, FastAPI 0.163.2)."""

from std.datetime import DateTime, Date, TimeDelta
from patdyn.rich import HttpUrl, EmailStr, UUID, http_url_check, email_check, uuid_check
from patdyn.types import parse_type_desc
from patdyn.typed import FieldError, decode_json, encode_box, release_box
from std.json import Json, JsonStr, JsonInt, JsonArray, JsonObject, json_loads, json_dumps

@clone
class Image:
    """An image.

    url: where.
    name: its name.
    """
    url: HttpUrl
    name: str

def test_urls_normalize_as_pydantic():
    """The WHATWG normalization pydantic applies."""
    assert http_url_check("HTTP://Example.COM:80/a b?x=1#f")[0] == "http://example.com/a%20b?x=1#f"
    assert http_url_check("https://例え.jp/パス")[0] == "https://xn--r8jz45g.jp/%E3%83%91%E3%82%B9"
    assert http_url_check("http://user:pw@host:8080")[0] == "http://user:pw@host:8080/"
    assert http_url_check("http://1.2.3.4:8080/p/../q")[0] == "http://1.2.3.4:8080/q"
    assert http_url_check("https://x.com?a")[0] == "https://x.com/?a"

def test_url_errors() throws ValueError:
    """pydantic's errors, through decode_json.

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc([Image(HttpUrl("http://x/"), "")]))
    var errs: list[FieldError] = []
    var j = json_loads(
        "[{\"url\":\"not a valid url\",\"name\":\"a\"},{\"url\":\"ftp://x.com\",\"name\":\"b\"},{\"url\":\"http://\",\"name\":\"c\"},{\"url\":5,\"name\":\"d\"},{\"url\":\"http://example.com\",\"name\":\"e\"}]",
    )
    var v = decode_json(j, ts.root, ts, [JsonStr("body")], errs)
    assert v == 0
    assert len(errs) == 4, str(len(errs))
    assert errs[0].kind == "url_parsing" and errs[0].msg == "Input should be a valid URL, relative URL without a base", errs[0].msg
    assert errs[1].kind == "url_scheme" and errs[1].msg == "URL scheme should be 'http' or 'https'"
    assert errs[2].msg == "Input should be a valid URL, empty host"
    assert errs[3].kind == "url_type" and errs[3].msg == "URL input should be a string or URL"

def test_url_round_trip() throws ValueError:
    """A valid URL decodes to its normalized text and encodes as a string.

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(Image(HttpUrl("http://x/"), "")))
    var errs: list[FieldError] = []
    var v = decode_json(
        json_loads("{\"url\":\"http://example.com\",\"name\":\"e\"}"),
        ts.root,
        ts,
        [],
        errs,
    )
    assert len(errs) == 0
    assert json_dumps(encode_box(v, ts.root, ts), ensure_ascii = false, separators = (",", ":")) == "{\"url\":\"http://example.com/\",\"name\":\"e\"}"
    release_box(v)

def test_emails_and_uuids():
    """EmailStr's and UUID's readings."""
    assert email_check("foo@Example.COM")[0] == "foo@example.com"
    assert email_check("foo")[1] == "The email address is not valid. It must have exactly one @-sign."
    assert uuid_check("FF97DD87A4A54A12B412CDE99F33E00E")[0] == "ff97dd87-a4a5-4a12-b412-cde99f33e00e"
    assert uuid_check("urn:uuid:ff97dd87-a4a5-4a12-b412-cde99f33e00e")[0] == "ff97dd87-a4a5-4a12-b412-cde99f33e00e"
    assert uuid_check("ff97dd87-a4a5")[1] == "invalid group count: expected 5, found 2"

@clone
class Stamp:
    """Dates as pydantic reads and writes them.

    at: a datetime.
    day: a date.
    every: a duration.
    """
    at: DateTime
    day: Date
    every: TimeDelta

def test_dates_as_pydantic() throws ValueError:
    """speedate's formats and errors, Z for UTC, ISO 8601 durations.

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(Stamp(DateTime(2000, 1, 1), Date(2000, 1, 1), TimeDelta())))
    var errs: list[FieldError] = []
    var v = decode_json(
        json_loads("{\"at\":\"2018-12-22T14:00:00+00:00\",\"day\":\"2026-01-31\",\"every\":300}"),
        ts.root,
        ts,
        [],
        errs,
    )
    assert len(errs) == 0
    assert json_dumps(encode_box(v, ts.root, ts), ensure_ascii = false, separators = (",", ":")) == "{\"at\":\"2018-12-22T14:00:00Z\",\"day\":\"2026-01-31\",\"every\":\"PT5M\"}", json_dumps(encode_box(v, ts.root, ts), ensure_ascii = false, separators = (",", ":"))
    release_box(v)
    var bad = decode_json(
        json_loads("{\"at\":\"not a date\",\"day\":\"2026-1-01\",\"every\":\"abc\"}"),
        ts.root,
        ts,
        [],
        errs,
    )
    assert bad == 0 and len(errs) == 3
    assert errs[0].kind == "datetime_from_date_parsing" and errs[0].msg == "Input should be a valid datetime or date, invalid character in year", errs[0].msg
    assert errs[1].msg == "Input should be a valid date or datetime, input is too short", errs[1].msg
    assert errs[2].kind == "time_delta_parsing" and errs[2].msg == "Input should be a valid timedelta, invalid digit in duration", errs[2].msg
