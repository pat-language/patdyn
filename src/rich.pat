# names: HttpUrl EmailStr UUID rich_kind http_url_check email_check uuid_check
"""pydantic's string types: a URL, an e-mail address, a UUID. Each is a
class holding its normalized text; patdyn reads and writes it as a JSON
string and validates it as pydantic does (`decode_json`), and a
framework writes its JSON Schema (`format`: `uri`, `email`, `uuid`).

    from patdyn.rich import HttpUrl, EmailStr, UUID

    class Image:
        url: HttpUrl
        name: str
"""

@clone
class HttpUrl:
    """An http or https URL, normalized as pydantic normalizes one (the
    WHATWG URL standard: the scheme and the host in lower case, the
    default port left out, the path's dot segments resolved and its
    characters percent-encoded, an empty path as `/`).

    url: the URL.
    """
    url: str

    def __str__(self) -> str:
        """The URL.

        returns: it.
        """
        return self.url

@clone
class EmailStr:
    """An e-mail address (pydantic's `EmailStr`): one `@`, a local part, a
    domain of dotted labels; the domain in lower case.

    email: the address.
    """
    email: str

    def __str__(self) -> str:
        """The address.

        returns: it.
        """
        return self.email

@clone
class UUID:
    """A UUID, as its 36-character lower-case text
    (`ff97dd87-a4a5-4a12-b412-cde99f33e00e`).

    hex: the text.
    """
    hex: str

    def __str__(self) -> str:
        """The text.

        returns: it.
        """
        return self.hex

def rich_kind(name: str) -> str:
    """Which of these types a class is, by its name (bare or qualified by
    its module).

    name: the class's name.
    returns: "url", "email", "uuid", or "" for another class.
    """
    var base = name
    var dot = last_find(base, ".")
    if dot >= 0:
        base = base.byte_slice(dot + 1, base.byte_len())
    if base == "HttpUrl":
        return "url"
    if base == "EmailStr":
        return "email"
    if base == "UUID":
        return "uuid"
    return ""

def last_find(s: str, sub: str) -> int:
    """Where a text last occurs in another.

    s: the text searched.
    sub: the text found.
    returns: its byte offset, -1 when absent.
    """
    var at = -1
    var i = s.find(sub)
    while i >= 0:
        at = i
        i = s.find_from(sub, i + 1)
    return at

def hex_digit(v: int) -> str:
    """One upper-case hex digit.

    v: 0 to 15.
    returns: it.
    """
    return "0123456789ABCDEF".byte_slice(v, v + 1)

def pct(b: int) -> str:
    """A byte percent-encoded.

    b: the byte.
    returns: `%XX`.
    """
    return "%" + hex_digit(b >> 4) + hex_digit(b & 15)

def encode_set(s: str, extra: str) -> str:
    """A text with the bytes of a WHATWG percent-encode set encoded: the
    C0 controls, space, the bytes above 0x7E, and the given characters.

    s: the text.
    extra: the set's printable characters.
    returns: it.
    """
    var out = ""
    for i in range(s.byte_len()):
        var b = int(s.byte(i))
        if b <= 32 or b > 126 or extra.find(s.byte_slice(i, i + 1)) >= 0:
            out += pct(b)
        else:
            out += s.byte_slice(i, i + 1)
    return out

def punycode(label: str) -> str:
    """A label's Punycode (RFC 3492), without the `xn--` prefix.

    label: the label (its code points).
    returns: it.
    """
    var cps: list[int] = []
    for c in label:
        cps.append(int(c))
    var out = ""
    var basic = 0
    for cp in cps:
        if cp < 128:
            out += str(char(cp))
            basic += 1
    var h = basic
    if basic > 0:
        out += "-"
    var n = 128
    var delta = 0
    var bias = 72
    var total = len(cps)
    while h < total:
        var m = 1114112
        for cp in cps:
            if cp >= n and cp < m:
                m = cp
        delta += (m - n) * (h + 1)
        n = m
        for cp in cps:
            if cp < n:
                delta += 1
            if cp == n:
                var q = delta
                var k = 36
                while true:
                    var t = 1 if k <= bias else (26 if k >= bias + 26 else k - bias)
                    if q < t:
                        break
                    var d = t + (q - t) % (36 - t)
                    out += str(char(d + 22 + 75 * (1 if d < 26 else 0)))
                    q = (q - t) / (36 - t)
                    k += 36
                out += str(char(q + 22 + 75 * (1 if q < 26 else 0)))
                # adapt the bias
                var dd = delta / 700 if h == basic else delta / 2
                dd += dd / (h + 1)
                var kk = 0
                while dd > 455:
                    dd = dd / 35
                    kk += 36
                bias = kk + (36 * dd) / (dd + 38)
                delta = 0
                h += 1
        delta += 1
        n += 1
    return out

def host_ascii(host: str) -> str:
    """A host in lower case, each label with characters beyond ASCII as
    Punycode (`xn--...`).

    host: the host.
    returns: it.
    """
    var labels: list[str] = []
    for label in host.lower().split("."):
        var ascii = true
        for c in label:
            if int(c) >= 128:
                ascii = false
        labels.append(label if ascii else "xn--" + punycode(label))
    return ".".join(labels)

def http_url_check(input: str) -> (str, str, str):
    """Validate and normalize an http(s) URL as pydantic's `HttpUrl`.

    input: the text.
    returns: (the URL, "", "") or ("", the error type, its detail):
        `url_parsing` with the parser's reason, `url_scheme`.
    """
    var s = input.trim()
    if s == "":
        return ("", "url_parsing", "input is empty")
    var colon = s.find(":")
    var ok = colon > 0
    if ok:
        for i in range(colon):
            var b = int(s.byte(i))
            var alpha = (b >= 65 and b <= 90) or (b >= 97 and b <= 122)
            if not alpha and (i == 0 or not ((b >= 48 and b <= 57) or b == 43 or b == 45 or b == 46)):
                ok = false
    if not ok:
        return ("", "url_parsing", "relative URL without a base")
    var scheme = s.byte_slice(0, colon).lower()
    var rest = s.byte_slice(colon + 1, s.byte_len())
    if scheme != "http" and scheme != "https":
        if not rest.starts_with("/") and scheme != "ftp" and scheme != "ws" and scheme != "wss" and scheme != "file":
            # an opaque URL (mailto:x): a URL, not an http one
            return ("", "url_scheme", "")
        return ("", "url_scheme", "")
    # a special scheme: any slashes before the authority
    var i = 0
    while i < rest.byte_len() and (rest.byte(i) == 47 or rest.byte(i) == 92):
        i += 1
    rest = rest.byte_slice(i, rest.byte_len())
    var end = rest.byte_len()
    for j in range(rest.byte_len()):
        var b = rest.byte(j)
        if b == 47 or b == 92 or b == 63 or b == 35:
            end = j
            break
    var authority = rest.byte_slice(0, end)
    var tail = rest.byte_slice(end, rest.byte_len())
    var userinfo = ""
    var at = last_find(authority, "@")
    if at >= 0:
        userinfo = authority.byte_slice(0, at)
        authority = authority.byte_slice(at + 1, authority.byte_len())
    var host = authority
    var port = ""
    var pc = last_find(authority, ":")
    if pc >= 0 and not authority.ends_with("]"):
        host = authority.byte_slice(0, pc)
        port = authority.byte_slice(pc + 1, authority.byte_len())
    if host == "":
        return ("", "url_parsing", "empty host")
    if port != "":
        match port.parse_int():
            case Some(p):
                if p < 0 or p > 65535 or port.starts_with("+") or port.starts_with("-"):
                    return ("", "url_parsing", "invalid port number")
                port = str(p)
            case None:
                return ("", "url_parsing", "invalid port number")
        if scheme == "http" and port == "80" or scheme == "https" and port == "443":
            port = ""
    for c in host:
        if " #%/:<>?@[\\]^|".find(str(c)) >= 0:
            return ("", "url_parsing", "invalid domain character")
    host = host_ascii(host)
    # the path, the query, the fragment
    var path = tail
    var query = ""
    var fragment = ""
    var hash = path.find("#")
    var has_fragment = hash >= 0
    if has_fragment:
        fragment = path.byte_slice(hash + 1, path.byte_len())
        path = path.byte_slice(0, hash)
    var qm = path.find("?")
    var has_query = qm >= 0
    if has_query:
        query = path.byte_slice(qm + 1, path.byte_len())
        path = path.byte_slice(0, qm)
    var segs: list[str] = []
    var parts = path.replace("\\", "/").split("/")
    for k in range(len(parts)):
        var seg = parts[k]
        if k == 0 and seg == "":
            continue
        var low = seg.lower()
        if seg == "." or low == "%2e":
            if k == len(parts) - 1:
                segs.append("")
            continue
        if seg == ".." or low == ".%2e" or low == "%2e." or low == "%2e%2e":
            if len(segs) > 0:
                segs.pop()
            if k == len(parts) - 1:
                segs.append("")
            continue
        segs.append(encode_set(seg, "\"#<>?`{}"))
    var out = scheme + "://"
    if userinfo != "":
        var uc = userinfo.find(":")
        if uc >= 0:
            out += encode_set(userinfo.byte_slice(0, uc), "\"#<>?`{}/:;=@[\\]^|") + ":" + encode_set(userinfo.byte_slice(uc + 1, userinfo.byte_len()), "\"#<>?`{}/:;=@[\\]^|") + "@"
        else:
            out += encode_set(userinfo, "\"#<>?`{}/:;=@[\\]^|") + "@"
    out += host
    if port != "":
        out += ":" + port
    out += "/" + "/".join(segs)
    if has_query:
        out += "?" + encode_set(query, "\"#<>'")
    if has_fragment:
        out += "#" + encode_set(fragment, "\"<>`")
    return (out, "", "")

def email_check(input: str) -> (str, str):
    """Validate an e-mail address as pydantic's `EmailStr` (through
    email-validator, without its DNS check).

    input: the text.
    returns: (the address with its domain in lower case, "") or ("", the
        reason).
    """
    var s = input.trim()
    var n = 0
    for c in s:
        if c == '@':
            n += 1
    if n != 1:
        return ("", "The email address is not valid. It must have exactly one @-sign.")
    var at = s.find("@")
    var local = s.byte_slice(0, at)
    var domain = s.byte_slice(at + 1, s.byte_len())
    if local == "":
        return ("", "There must be something before the @-sign.")
    if domain == "":
        return ("", "There must be something after the @-sign.")
    if local.starts_with(".") or local.ends_with(".") or local.contains(".."):
        return ("", "The email address contains invalid characters before the @-sign: '.'.")
    if domain.find(".") < 0:
        return ("", "The part after the @-sign is not valid. It should have a period.")
    for label in domain.split("."):
        if label == "":
            return ("", "An email address cannot have two periods in a row.")
        if label.starts_with("-") or label.ends_with("-"):
            return ("", "An email address cannot have a hyphen immediately after the @-sign.")
    return (local + "@" + domain.lower(), "")

def uuid_check(input: str) -> (str, str):
    """Validate a UUID's text as pydantic does: 32 hex digits, with or
    without its hyphens, in braces, or after `urn:uuid:`.

    input: the text.
    returns: (its 36-character lower-case text, "") or ("", the reason).
    """
    var s = input
    if s.lower().starts_with("urn:uuid:"):
        s = s.byte_slice(9, s.byte_len())
    if s.starts_with("{") and s.ends_with("}"):
        s = s.byte_slice(1, s.byte_len() - 1)
    var digits = ""
    var groups = 1
    for i in range(s.byte_len()):
        var b = int(s.byte(i))
        if b == 45:
            groups += 1
            continue
        var ok = (b >= 48 and b <= 57) or (b >= 65 and b <= 70) or (b >= 97 and b <= 102)
        if not ok:
            return ("", f"invalid character: expected an optional prefix of `urn:uuid:` followed by [0-9a-fA-F-], found `{s.byte_slice(i, i + 1)}` at {i + 1}")
        digits += s.byte_slice(i, i + 1).lower()
    if groups != 1 and groups != 5:
        return ("", f"invalid group count: expected 5, found {groups}")
    if digits.byte_len() != 32:
        return ("", f"invalid length: expected length 32 for simple format, found {digits.byte_len()}")
    return (digits.byte_slice(0, 8) + "-" + digits.byte_slice(8, 12) + "-" + digits.byte_slice(12, 16) + "-" + digits.byte_slice(16, 20) + "-" + digits.byte_slice(20, 32), "")

# ---------------------------------------------------------------- dates

def date_kind(name: str) -> str:
    """Which of std.datetime's types a class is (pydantic's datetime,
    date, time, timedelta), by its name.

    name: the class's name.
    returns: "datetime", "date", "time", "timedelta", or "".
    """
    var parts = name.split(".")
    match parts[len(parts) - 1]:
        case "DateTime":
            return "datetime"
        case "Date":
            return "date"
        case "Time":
            return "time"
        case "TimeDelta":
            return "timedelta"
        case _:
            return ""

def is_leap(y: int) -> bool:
    """Whether a year is a leap year.

    y: the year.
    returns: it.
    """
    return y % 4 == 0 and (y % 100 != 0 or y % 400 == 0)

def month_days(y: int, m: int) -> int:
    """A month's days.

    y: the year.
    m: the month.
    returns: them.
    """
    if m == 2:
        return 29 if is_leap(y) else 28
    if m == 4 or m == 6 or m == 9 or m == 11:
        return 30
    return 31

def digits_at(s: str, at: int, n: int) -> int:
    """The number n ASCII digits spell at a byte offset, -1 when one is
    not a digit or the text is too short.

    s: the text.
    at: the offset.
    n: how many digits.
    returns: the number, or -1.
    """
    if at + n > s.byte_len():
        return -1
    var v = 0
    for i in range(n):
        var b = int(s.byte(at + i))
        if b < 48 or b > 57:
            return -1
        v = v * 10 + b - 48
    return v

def parse_date_part(s: str) -> (list[int], str):
    """A date at the start of a text, as speedate reads it (pydantic's
    parser): `YYYY-MM-DD`.

    s: the text.
    returns: ([year, month, day], "") or ([], speedate's error).
    """
    if s.byte_len() < 10:
        for i in range(min(4, s.byte_len())):
            if digits_at(s, i, 1) < 0:
                return ([], "invalid character in year")
        return ([], "input is too short")
    var y = digits_at(s, 0, 4)
    if y < 0:
        return ([], "invalid character in year")
    if s.byte(4) != 45:
        return ([], "invalid date separator, expected `-`")
    var m = digits_at(s, 5, 2)
    if m < 0:
        return ([], "invalid character in month")
    if s.byte(7) != 45:
        return ([], "invalid date separator, expected `-`")
    var d = digits_at(s, 8, 2)
    if d < 0:
        return ([], "invalid character in day")
    if m < 1 or m > 12:
        return ([], "month value is outside expected range of 1-12")
    if d < 1 or d > month_days(y, m):
        return ([], "day value is outside expected range")
    return ([y, m, d], "")

def parse_time_part(s: str, at: int) -> (list[int], str):
    """A time from a byte offset to the end, as speedate reads it:
    `HH:MM[:SS[.ffffff]][Z|±HH[:]MM]`.

    s: the text.
    at: where the time starts.
    returns: ([hour, minute, second, microsecond, has an offset (0/1),
        offset seconds], "") or ([], speedate's error).
    """
    var n = s.byte_len()
    if n - at < 5:
        return ([], "input is too short")
    var h = digits_at(s, at, 2)
    if h < 0:
        return ([], "invalid character in hour")
    if s.byte(at + 2) != 58:
        return ([], "invalid time separator, expected `:`")
    var mi = digits_at(s, at + 3, 2)
    if mi < 0:
        return ([], "invalid character in minute")
    var i = at + 5
    var sec = 0
    var us = 0
    if i < n and s.byte(i) == 58:
        sec = digits_at(s, i + 1, 2)
        if sec < 0:
            return ([], "invalid character in second")
        i += 3
        if i < n and (s.byte(i) == 46 or s.byte(i) == 44):
            i += 1
            var k = 0
            var start = i
            while i < n and digits_at(s, i, 1) >= 0:
                if k < 6:
                    us = us * 10 + digits_at(s, i, 1)
                    k += 1
                i += 1
            if i == start:
                return ([], "invalid character in second fraction")
            while k < 6:
                us *= 10
                k += 1
    if h > 23:
        return ([], "hour value is outside expected range of 0-23")
    if mi > 59:
        return ([], "minute value is outside expected range of 0-59")
    if sec > 59:
        return ([], "second value is outside expected range of 0-59")
    var has_tz = 0
    var off = 0
    if i < n:
        var b = s.byte(i)
        if b == 90 or b == 122:
            has_tz = 1
            i += 1
        elif b == 43 or b == 45:
            var oh = digits_at(s, i + 1, 2)
            if oh < 0:
                return ([], "invalid timezone hour")
            var j = i + 3
            if j < n and s.byte(j) == 58:
                j += 1
            var om = digits_at(s, j, 2) if j < n else 0
            if om < 0:
                return ([], "invalid timezone minute")
            if j < n:
                j += 2
            off = (oh * 3600 + om * 60) * (1 if b == 43 else -1)
            has_tz = 1
            i = j
        else:
            return ([], "unexpected extra characters at the end of the input")
    if i < n:
        return ([], "unexpected extra characters at the end of the input")
    return ([h, mi, sec, us, has_tz, off], "")

def days_to_civil(z0: int) -> (int, int, int):
    """The date a day count since 1970-01-01 falls on (Howard Hinnant's
    civil_from_days).

    z0: the days.
    returns: (year, month, day).
    """
    var z = z0 + 719468
    var era = (z if z >= 0 else z - 146096) / 146097
    var doe = z - era * 146097
    var yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    var y = yoe + era * 400
    var doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    var mp = (5 * doy + 2) / 153
    var d = doy - (153 * mp + 2) / 5 + 1
    var m = mp + 3 if mp < 10 else mp - 9
    return (y + 1 if m <= 2 else y, m, d)

def from_timestamp(t: float) -> list[int]:
    """A Unix timestamp's UTC fields (pydantic's: seconds, or
    milliseconds beyond 2e10).

    t: the timestamp.
    returns: [year, month, day, hour, minute, second, microsecond].
    """
    var secs = t / 1000.0 if t > 20000000000.0 or t < -20000000000.0 else t
    var whole = int(secs)
    if float(whole) > secs:
        whole -= 1
    var us = int((secs - float(whole)) * 1000000.0 + 0.5)
    var days = whole / 86400
    var rem = whole - days * 86400
    if rem < 0:
        rem += 86400
        days -= 1
    var c = days_to_civil(days)
    return [c[0], c[1], c[2], rem / 3600, rem % 3600 / 60, rem % 60, us]

def pad(n: int, w: int) -> str:
    """A number with leading zeros.

    n: the number.
    w: the width.
    returns: it.
    """
    var s = str(n)
    while s.byte_len() < w:
        s = "0" + s
    return s

def iso_time(h: int, m: int, s: int, us: int) -> str:
    """A time of day as ISO 8601 (the microseconds when there are).

    h: the hour.
    m: the minute.
    s: the second.
    us: the microsecond.
    returns: it.
    """
    var out = pad(h, 2) + ":" + pad(m, 2) + ":" + pad(s, 2)
    if us != 0:
        out += "." + pad(us, 6)
    return out

def iso_offset(has: bool, off: int) -> str:
    """A UTC offset as pydantic writes it: `Z` for UTC, `+HH:MM`.

    has: whether there is one.
    off: the offset in seconds.
    returns: it ("" for none).
    """
    if not has:
        return ""
    if off == 0:
        return "Z"
    var a = off if off >= 0 else -off
    return ("+" if off >= 0 else "-") + pad(a / 3600, 2) + ":" + pad(a % 3600 / 60, 2)

def iso_duration(days: int, seconds: int, us: int) -> str:
    """A duration as pydantic writes it (ISO 8601: `PT5M`, `P2DT55M`,
    `-PT1S`, `PT0.0015S`).

    days: the days (the sign there, as Python's timedelta).
    seconds: the seconds beyond them.
    us: the microseconds beyond those.
    returns: it.
    """
    var total = (days * 86400 + seconds) * 1000000 + us
    var sign = ""
    if total < 0:
        sign = "-"
        total = -total
    var d = total / 86400000000
    var rest = total - d * 86400000000
    var h = rest / 3600000000
    rest -= h * 3600000000
    var m = rest / 60000000
    rest -= m * 60000000
    var out = sign + "P"
    if d > 0:
        out += str(d) + "D"
    var t = ""
    if h > 0:
        t += str(h) + "H"
    if m > 0:
        t += str(m) + "M"
    if rest > 0:
        var s = rest / 1000000
        var f = rest % 1000000
        var text = str(s)
        if f > 0:
            var frac = pad(f, 6)
            while frac.ends_with("0"):
                frac = frac.byte_slice(0, frac.byte_len() - 1)
            text += "." + frac
        t += text + "S"
    if t != "":
        out += "T" + t
    if out == sign + "P":
        out += "T0S"
    return out
