# names: parse_int parse_float parse_bool
"""String parsing helpers shared by pat frameworks: strict decimal
parsers returning Option (the command line and JSON both want that,
not a raise)."""

def parse_int(s: str) -> Option[int]:
    """Parse a (possibly signed) decimal integer.

    s: the text.
    returns: the value, or none.
    """
    var t = s.trim()
    if t == "":
        return None
    var i = 0
    var neg = false
    if t[0] == '-':
        neg = true
        i = 1
    elif t[0] == '+':
        i = 1
    if i >= len(t):
        return None
    var v = 0
    while i < len(t):
        var c = t[i]
        if c < '0' or c > '9':
            return None
        v = v * 10 + (int(c) - int('0'))
        i += 1
    if neg:
        v = -v
    return Some(v)

def parse_float(s: str) -> Option[float]:
    """Parse a decimal float (a superset check, then float()).

    s: the text.
    returns: the value, or none.
    """
    var t = s.trim()
    if t == "":
        return None
    var i = 0
    if t[0] == '-' or t[0] == '+':
        i = 1
    var digits = 0
    while i < len(t) and t[i] >= '0' and t[i] <= '9':
        digits += 1
        i += 1
    if i < len(t) and t[i] == '.':
        i += 1
        while i < len(t) and t[i] >= '0' and t[i] <= '9':
            digits += 1
            i += 1
    if digits == 0:
        return None
    if i < len(t) and (t[i] == 'e' or t[i] == 'E'):
        i += 1
        if i < len(t) and (t[i] == '+' or t[i] == '-'):
            i += 1
        var ed = 0
        while i < len(t) and t[i] >= '0' and t[i] <= '9':
            ed += 1
            i += 1
        if ed == 0:
            return None
    if i != len(t):
        return None
    return Some(float(t))

def lower_ascii(s: str) -> str:
    """Lower-case the ASCII letters: `s.lower()`.

    s: the text.
    returns: lower-cased.
    """
    return s.lower()

def parse_bool(s: str) -> Option[bool]:
    """Parse a boolean ("true"/"false", "1"/"0", either case).

    s: the text.
    returns: the value, or none.
    """
    var t = lower_ascii(s.trim())
    if t == "true" or t == "1":
        return Some(true)
    if t == "false" or t == "0":
        return Some(false)
    return None
