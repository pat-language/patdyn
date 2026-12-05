"""patdyn's bridge tests (the compiled modes; the interpreter has its own values)."""

from patdyn.dyn import fn_param_names, fn_param_constraints, fn_param_defaults, jbox, junbox, fn_addr, call_fn_addr, value_tag, value_str, jobj_new, jobj_set, jobj_get, as_jobj, TAG_INT, TAG_STR, TAG_LIST, TAG_ENUM, value_enum_name
from patdyn.parse import parse_int, parse_float, parse_bool

def add(a: int, b: int) -> int:
    """Add.

    a: one.
    b: another.
    returns: the sum.
    """
    return a + b

def greet(name: str) -> str:
    """Greet.

    name: the name.
    returns: the greeting.
    """
    return "hi " + name

def boom() -> int throws ValueError:
    """Raise.

    returns: never.
    throws ValueError: always.
    """
    raise ValueError("boom")

def test_box_roundtrip():
    """jbox/junbox round-trip scalars and strings."""
    var a = jbox(41)
    assert value_tag(a) == TAG_INT, str(value_tag(a))
    var n: int = junbox(a)
    assert n == 41
    var s = jbox("hey")
    assert value_tag(s) == TAG_STR
    assert value_str(s) == "hey"
    var t: str = junbox(s)
    assert t == "hey"

def test_call_fn_addr():
    """A dynamic call with boxed args unwraps the Ok payload."""
    var r = call_fn_addr(fn_addr(add), [jbox(20), jbox(22)])
    var n2: int = junbox(r)
    assert n2 == 42
    var g = call_fn_addr(fn_addr(greet), [jbox("ada")])
    var g2: str = junbox(g)
    assert g2 == "hi ada"

def test_call_fn_addr_raise():
    """A raise in the callee comes back as the Err enum box."""
    var r = call_fn_addr(fn_addr(boom), [])
    assert value_tag(r) == TAG_ENUM, str(value_tag(r))
    assert value_enum_name(r) == "Err", value_enum_name(r)

def test_jobj():
    """A pair list works as a map."""
    var o: list[(str, int)] = jobj_new()
    jobj_set(o, "a", jbox(1))
    jobj_set(o, "b", jbox("x"))
    var p = jobj_get(o, "b")
    assert p.is_some()
    var pv: str = junbox(p.unwrap())
    assert pv == "x"
    assert jobj_get(o, "zz").is_none()
    var pairs = as_jobj(jbox(o))
    assert len(pairs) == 2

def test_parse():
    """The strict parsers accept and reject."""
    var i = parse_int(" -42 ")
    assert i.is_some() and i.unwrap() == -42
    assert parse_int("4x").is_none()
    assert parse_int("").is_none()
    var f = parse_float("2.5e3")
    assert f.is_some() and f.unwrap() == 2500.0
    assert parse_float(".").is_none()
    assert parse_bool("TRUE").unwrap() == true
    assert parse_bool("0").unwrap() == false
    assert parse_bool("yes").is_none()

def paged(q: str, skip: int[ge=0] = 0, tags: list[str] = [], best: Option[str] = None, n: int = 2 + 3) -> int:
    """A function with defaults.

    q: no default.
    skip: a literal one.
    tags: an empty list.
    best: None.
    n: not a literal.
    returns: skip.
    """
    return skip

def test_parameter_metadata():
    """A function value carries its parameters' names, constraints and
    literal defaults (`[value]`, `[]` for none or a non-literal one)."""
    var a = fn_addr(paged)
    assert ",".join(fn_param_names(a)) == "q,skip,tags,best,n"
    assert fn_param_constraints(a) == "[null,{\"ge\":0},null,null,null]", fn_param_constraints(a)
    assert fn_param_defaults(a) == "[[],[0],[[]],[null],[]]", fn_param_defaults(a)
