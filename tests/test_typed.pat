"""patdyn.types and patdyn.typed: type descriptions, values to and from
JSON by their type, typed calls."""

from std.json import Json, JsonNull, JsonBool, JsonInt, JsonFloat, JsonStr, JsonArray, JsonObject, json_loads, json_dumps
from patdyn.types import TType, TypeSet, parse_type_desc
from patdyn.typed import FieldError, encode_box, decode_json, call_typed, release_box, gen_call, box_int
from patdyn.dyn import fn_addr, jbox, junbox

@clone
class Point:
    """A point.

    x: x.
    y: y.
    label: its label.
    """
    x: float
    y: float
    label: str = "p"

enum Mark:
    """A mark.

    none_mark: no mark.
    pin: a pin with its point.
    """
    none_mark
    pin(Point)

@clone
class Shape:
    """A shape.

    name: its name.
    points: its points.
    closed: whether it closes.
    mark: its mark.
    meta: free numbers.
    tag: an optional tag.
    pair: a pair.
    """
    name: str
    points: list[Point]
    closed: bool
    mark: Mark
    meta: dict[str, float]
    tag: Option[str] = None
    pair: (int, str)

def scale(s: Shape, k: float) -> Shape throws ValueError:
    """A scaled copy.

    s: the shape.
    k: the factor.
    returns: the copy.
    throws ValueError: a zero factor.
    """
    if k == 0.0:
        raise ValueError("zero factor")
    var pts: list[Point] = []
    for p in s.points:
        pts.append(Point(p.x * k, p.y * k, p.label))
    return Shape(
        s.name,
        pts,
        s.closed,
        none_mark,
        s.meta.clone(),
        s.tag.clone(),
        (s.pair[0], s.pair[1]),
    )

def test_describe() throws ValueError:
    """A function's description: its parameters, result, classes, enums
    and field defaults.

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(scale))
    assert ts.root.spell() == "fn(Shape, float) -> Shape", ts.root.spell()
    var p = ts.classes["Point"]
    assert p.defaults.get("label").unwrap_or("") == "\"p\"", type_desc(scale)
    assert ts.classes["Shape"].fields[3][1].kind == "enum"
    assert len(ts.enums["Mark"].variants) == 2

def test_roundtrip_and_call() throws ValueError:
    """JSON to a Shape, a call, the result back to JSON; many times, the
    references balanced.

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(scale))
    var st = ts.root.args[0]
    var body = json_loads(
        "{\"name\": \"tri\", \"points\": [{\"x\": 1, \"y\": 2.5}, {\"x\": 0, \"y\": 0, \"label\": \"o\"}], \"closed\": true, \"mark\": {\"pin\": {\"x\": 3, \"y\": 4}}, \"meta\": {\"area\": 1.5}, \"pair\": [7, \"s\"]}",
    )
    var f = fn_addr(scale)
    for i in range(500):
        var errs: list[FieldError] = []
        var s = decode_json(body, st, ts, [], errs)
        assert len(errs) == 0
        if i == 0:
            assert json_dumps(encode_box(s, st, ts), ensure_ascii = false, separators = (",", ":")) == "{\"name\":\"tri\",\"points\":[{\"x\":1.0,\"y\":2.5,\"label\":\"p\"},{\"x\":0.0,\"y\":0.0,\"label\":\"o\"}],\"closed\":true,\"mark\":{\"pin\":{\"x\":3.0,\"y\":4.0,\"label\":\"p\"}},\"meta\":{\"area\":1.5},\"tag\":null,\"pair\":[7,\"s\"]}"
        var k = decode_json(JsonInt(2), ts.root.args[1], ts, [], errs)
        var r = call_typed(f, [s, k])
        assert r.ok
        if i == 0:
            assert json_dumps(encode_box(r.value, ts.root.args[2], ts), ensure_ascii = false, separators = (",", ":")) == "{\"name\":\"tri\",\"points\":[{\"x\":2.0,\"y\":5.0,\"label\":\"p\"},{\"x\":0.0,\"y\":0.0,\"label\":\"o\"}],\"closed\":true,\"mark\":\"none_mark\",\"meta\":{\"area\":1.5},\"tag\":null,\"pair\":[7,\"s\"]}"
        release_box(r.value)
        release_box(s)
        release_box(k)

def test_raise_comes_back() throws ValueError:
    """A raise in the callee is the call's error, by name and message.

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(scale))
    var errs: list[FieldError] = []
    var s = decode_json(
        json_loads("{\"name\": \"x\", \"points\": [], \"closed\": false, \"mark\": \"none_mark\", \"meta\": {}, \"tag\": \"t\", \"pair\": [1, \"a\"]}"),
        ts.root.args[0],
        ts,
        [],
        errs,
    )
    assert len(errs) == 0
    var k = decode_json(JsonInt(0), ts.root.args[1], ts, [], errs)
    var r = call_typed(fn_addr(scale), [s, k])
    assert not r.ok
    assert r.error_name == "ValueError" and r.error_message == "zero factor", r.error_name + ": " + r.error_message
    release_box(r.value)
    release_box(s)
    release_box(k)

def test_errors_name_their_place() throws ValueError:
    """Every mismatch is reported at its path.

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(scale))
    var errs: list[FieldError] = []
    var s = decode_json(
        json_loads("{\"name\": 1, \"points\": [{\"x\": \"a\"}], \"closed\": 2, \"mark\": \"star\", \"meta\": {\"a\": \"b\"}, \"pair\": [1]}"),
        ts.root.args[0],
        ts,
        [],
        errs,
    )
    assert s == 0
    var got: list[str] = []
    for e in errs:
        got.append(
            json_dumps(JsonArray(e.loc.clone()), ensure_ascii = false, separators = (",", ":")) + " " + e.kind + ": " + e.msg,
        )
    var text = "; ".join(got)
    assert text == "[\"name\"] string_type: Input should be a valid string; [\"points\",0,\"x\"] float_parsing: Input should be a valid number, unable to parse string as a number; [\"points\",0,\"y\"] missing: Field required; [\"closed\"] bool_parsing: Input should be a valid boolean, unable to interpret input; [\"mark\"] value_error: expected one of none_mark, pin; [\"meta\",\"a\"] float_parsing: Input should be a valid number, unable to parse string as a number; [\"pair\"] too_short: Tuple should have at least 2 items after validation, not 1", text

def echo_json(j: Json) -> Json:
    """Return what it gets.

    j: any JSON.
    returns: it, with a member added when an object.
    """
    match j:
        case JsonObject(members):
            var out = members.clone()
            out["seen"] = JsonBool(true)
            return JsonObject(out)
        case _:
            return j.clone()

def test_json_type_passes_through() throws ValueError:
    """A parameter or a result of type Json is the JSON as it is (not the
    enum's encoding).

    throws ValueError: TODO
    """
    var ts = parse_type_desc(type_desc(echo_json))
    var errs: list[FieldError] = []
    var text = "{\"a\":[1,2.5,\"x\",null,{\"b\":false}],\"c\":{}}"
    var v = decode_json(json_loads(text), ts.root.args[0], ts, [JsonStr("body")], errs)
    assert len(errs) == 0
    var r = call_typed(fn_addr(echo_json), [v])
    var out = json_dumps(
        encode_box(r.value, ts.root.args[1], ts),
        ensure_ascii = false,
        separators = (",", ":"),
    )
    assert out == "{\"a\":[1,2.5,\"x\",null,{\"b\":false}],\"c\":{},\"seen\":true}", out
    release_box(r.value)
    release_box(v)

class Result:
    """A class of the program's named like the builtin.

    n: a number.
    """
    n: int

def give_result() -> Result:
    """One.

    returns: it.
    """
    return Result(7)

def test_class_named_result() throws ValueError:
    """A class named Result is the class, not the builtin Result[T, E].

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(give_result))
    assert ts.root.args[0].kind == "class", ts.root.args[0].kind
    var r = call_typed(fn_addr(give_result), [])
    assert json_dumps(encode_box(r.value, ts.root.args[0], ts), ensure_ascii = false, separators = (",", ":")) == "{\"n\":7}"
    release_box(r.value)

class Signup:
    """A signup with constrained fields.

    name: 3 to 8 lowercase letters.
    age: at least 0.
    tags: at most 2.
    """
    name: str[min_length=3, max_length=8, pattern="^[a-z]+$"]
    age: int[ge=0, lt=150]
    tags: list[str][max_length=2] = []

def give_signup(s: Signup) -> int:
    """Its age.

    s: the signup.
    returns: the age.
    """
    return s.age

def test_constraints_as_pydantic() throws ValueError:
    """A field's constraints are checked after its type, with pydantic's
    errors (one a field, the first missed).

    throws ValueError: never.
    """
    var ts = parse_type_desc(type_desc(give_signup))
    var bad = [
        ("{\"name\": \"ab\", \"age\": 1}", "[\"name\"] string_too_short: String should have at least 3 characters {\"min_length\":3}"),
        ("{\"name\": \"abcdefghij\", \"age\": 1}", "[\"name\"] string_too_long: String should have at most 8 characters {\"max_length\":8}"),
        ("{\"name\": \"Abc\", \"age\": 1}", "[\"name\"] string_pattern_mismatch: String should match pattern '^[a-z]+$' {\"pattern\":\"^[a-z]+$\"}"),
        ("{\"name\": \"abc\", \"age\": -1}", "[\"age\"] greater_than_equal: Input should be greater than or equal to 0 {\"ge\":0}"),
        ("{\"name\": \"abc\", \"age\": \"150\"}", "[\"age\"] less_than: Input should be less than 150 {\"lt\":150}"),
        ("{\"name\": \"abc\", \"age\": 1, \"tags\": [\"a\", \"b\", \"c\"]}", "[\"tags\"] too_long: List should have at most 2 items after validation, not 3 {\"field_type\":\"List\",\"max_length\":2,\"actual_length\":3}"),
    ]
    for b in bad:
        var errs: list[FieldError] = []
        var v = decode_json(json_loads(b[0]), ts.root.args[0], ts, [], errs)
        assert v == 0, b[0]
        assert len(errs) == 1, b[0]
        var e = errs[0]
        var got = json_dumps(JsonArray(e.loc.clone()), ensure_ascii = false, separators = (",", ":")) + " " + e.kind + ": " + e.msg + " " + json_dumps(e.ctx, ensure_ascii = false, separators = (",", ":"))
        assert got == b[1], got
    var errs: list[FieldError] = []
    var ok = decode_json(
        json_loads("{\"name\": \"abc\", \"age\": \"5\", \"tags\": [\"x\"]}"),
        ts.root.args[0],
        ts,
        [],
        errs,
    )
    assert ok != 0 and len(errs) == 0
    release_box(ok)

class Boom:
    """An error a generator may see.

    what: what happened.
    """
    what: str

    @trait(Error)
    def message(self) -> str:
        """The message.

        returns: it.
        """
        return self.what

def counted(n: int) -> Iterator[int] throws Boom:
    """The numbers below n; a Boom thrown in is raised again with a note.

    n: the bound.
    returns: the numbers.
    throws Boom: one thrown in.
    """
    var i = 0
    while i < n:
        try:
            yield i
        except Boom as b:
            raise Boom("seen: " + b.what)
        i += 1

def test_generators_driven_dynamically():
    """A generator from a dynamic call, resumed by `gen_call`: items, the
    end, an error thrown in and raised again."""
    var r = call_typed(fn_addr(counted), [box_int(2)])
    assert r.ok
    var a = gen_call(r.value, "next")
    assert a[0] == "item" and junbox_int(a[1]) == 0
    release_box(a[1])
    var b = gen_call(r.value, "next")
    assert b[0] == "item" and junbox_int(b[1]) == 1
    release_box(b[1])
    var c = gen_call(r.value, "next")
    assert c[0] == "end"
    release_box(r.value)
    var r2 = call_typed(fn_addr(counted), [box_int(3)])
    var first = gen_call(r2.value, "next")
    release_box(first[1])
    var boom = jbox(Boom("x"))
    var t = gen_call(r2.value, "throw", boom)
    assert t[0] == "error"
    var e: Boom = junbox(t[1])
    assert e.what == "seen: x", e.what
    release_box(t[1])
    release_box(boom)
    release_box(r2.value)

def junbox_int(a: int) -> int:
    """An int box's value.

    a: the box.
    returns: the int.
    """
    var x: int = junbox(a)
    return x
