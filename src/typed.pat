# names: FieldError encode_box decode_json call_typed release_box CallResult
"""Values by their static type: a framework turns a pat value into JSON
(`encode_box`) and JSON into a pat value (`decode_json`) by walking the
type `type_desc` gave (patdyn.types), not by guessing from the boxes;
and calls a function value with such values (`call_typed`).

A value crosses as a box address (an `int`) whose reference this code
owns: `decode_json` returns a new reference, `call_typed` borrows its
arguments and returns its result's new reference, and `release_box`
lets one go. The boxes' layouts are the runtime's (runtime/c/internal.h,
read the way patdyn.dyn reads them).

The runtime caches class and variant lookups by the address of their
name strings, so every name handed to it comes from `cname`: one C
string per name, made once and never freed.
"""

from std.json import Json, JsonNull, JsonBool, JsonInt, JsonFloat, JsonStr, JsonArray, JsonObject, json_loads, json_dumps
from std.re import regex
from types import TType, TypeSet, ClassType, EnumType
from rich import rich_kind, http_url_check, email_check, uuid_check, date_kind, parse_date_part, parse_time_part, from_timestamp, iso_time, iso_offset, iso_duration, pad
from dyn import value_tag, value_payload, value_str, value_list_len, value_list_kind, value_list_slot, value_dict_len, value_dict_kkind, value_dict_vkind, value_dict_key_slot, value_dict_val_slot, value_enum_name, value_class_nfields, value_class_field_slot, exception_name, exception_message, c_str

extern "C":
    fn __c_pat_release(v: int)
    fn __c_pat_retain(v: int) -> int
    fn __c_pat_list_append(l: int, e: int)
    fn __c_pat_index_set(d: int, k: int, v: int)
    fn __c_pat_dict_new_k(kk: int, vk: int) -> int
    fn __c_pat_set_new_k(k: int) -> int
    fn __c_pat_set_add(s: int, e: int)
    fn __c_pat_enum_new(en: ptr[uint8], v: ptr[uint8], payload: ptr[int], n: int) -> int
    fn __c_pat_tuple_new(items: ptr[int], n: int) -> int
    fn __c_pat_class_new(name: ptr[uint8], fields: ptr[uint8], n: int, kinds: ptr[uint8]) -> int
    fn __c_pat_box_char(cp: int) -> int
    fn __c_pat_call_closure(closure: int, args: ptr[int], nargs: int) -> int
    fn __c_pat_call_closure_catching(closure: int, args: ptr[int], nargs: int, msg: ptr[int]) -> int
    fn __c_pat_call_method(recv: int, name: ptr[uint8], args: ptr[int], nargs: int) -> int
    fn __c_memcpy(dest: ptr[uint8], src: ptr[uint8], n: int) -> ptr[uint8]

TAG_INT = 0
TAG_FLOAT = 1
TAG_BOOL = 2
TAG_STR = 3
TAG_NONE = 4
TAG_LIST = 5
TAG_CLASS = 6
TAG_DICT = 7
TAG_CHAR = 8
TAG_SET = 9
TAG_ENUM = 10
TAG_EXCEPTION = 11
TAG_TUPLE = 16

var __cnames: dict[str, int] = {}

def cname(s: str) -> ptr[uint8]:
    """A name as a C string that lives as long as the program (the same
    address for the same name).

    s: the name.
    returns: its bytes, NUL-terminated.
    """
    unsafe:
        match __cnames.get(s):
            case Some(a):
                return ptr_at(a)
            case None:
                var n = s.byte_len()
                var buf: ptr[uint8] = alloc(n + 1)
                var src: ptr[uint8] = ptr_at(__str_text_addr(s))
                __c_memcpy(buf, src, n)
                buf[n] = uint8(0)
                __cnames[s] = buf.addr()
                return buf

def __str_text_addr(s: str) -> int:
    """The address of a string's bytes.

    s: the string.
    returns: the address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(__addr(s))
        return o[2]

@clone
class FieldError:
    """A value that does not fit its type, as pydantic reports it.

    loc: where: the keys (strings) and indexes (ints) from the root.
    kind: pydantic's error type (`missing`, `int_parsing`, `enum`, ...).
    msg: pydantic's message.
    input: the value that does not fit.
    ctx: the error's context (`{"expected": ...}`), null when none.
    """
    loc: list[Json]
    kind: str
    msg: str
    input: Json
    ctx: Json

def release_box(a: int):
    """Let a reference go.

    a: the box's address (0: nothing).
    """
    if a != 0:
        unsafe:
            __c_pat_release(a)

def retain_box(a: int) -> int:
    """Take a new reference.

    a: the box's address.
    returns: it.
    """
    unsafe:
        return __c_pat_retain(a)

# ---------------------------------------------------------------- encode

def float_of_bits(b: int) -> float:
    """A float's 64 bits as the float.

    b: the bits.
    returns: the float.
    """
    unsafe:
        var p: ptr[int] = alloc(1)
        p[0] = b
        var f: ptr[float] = ptr_at(p.addr())
        var x = f[0]
        p.free()
        return x

def bits_of_float(x: float) -> int:
    """A float as its 64 bits.

    x: the float.
    returns: the bits.
    """
    unsafe:
        var p: ptr[float] = alloc(1)
        p[0] = x
        var i: ptr[int] = ptr_at(p.addr())
        var b = i[0]
        p.free()
        return b

def encode_raw(word: int, kind: char, t: TType) -> Json:
    """A raw slot's value (its payload bits, stored at kind).

    word: the bits.
    kind: the storage kind ('i', 'f', 'o', 'c', or a fixed-width tag).
    t: the slot's type.
    returns: the JSON.
    """
    if kind == 'i':
        return JsonInt(word)
    if kind == 'f':
        return JsonFloat(float_of_bits(word))
    if kind == 'o':
        return JsonBool(word & 255 != 0)
    if kind == 'c':
        return JsonStr(str(char(word)))
    var k = int(kind)
    if k >= 32 and k <= 34:
        return JsonFloat(float_of_bits(word))
    return JsonInt(word)

def encode_slot(word: int, kind: char, t: TType, ts: TypeSet) -> Json:
    """A slot's value: a box for kind 'b', raw bits otherwise.

    word: the slot.
    kind: its storage kind.
    t: its type.
    ts: the classes and enums.
    returns: the JSON.
    """
    if kind == 'b':
        return encode_box(word, t, ts)
    return encode_raw(word, kind, t)

def key_text(word: int, kind: char) -> str:
    """A dict key as an object member's name.

    word: the key's slot.
    kind: its storage kind.
    returns: the name.
    """
    if kind == 'b':
        unsafe:
            if value_tag(word) == TAG_STR:
                return value_str(word)
            return str(value_payload(word))
    if kind == 'c':
        return str(char(word))
    if kind == 'o':
        return "true" if word & 255 != 0 else "false"
    if kind == 'f':
        return str(float_of_bits(word))
    return str(word)

def encode_box(a: int, t: TType, ts: TypeSet) -> Json:
    """A value as JSON, by its static type: a class is an object of its
    fields, an option its value or null, a list or a set an array, a
    tuple an array, a dict an object (keys as text), a unit enum
    variant its name, a variant with a payload `{"Variant": payload}`.

    a: the value's box address (borrowed).
    t: its type.
    ts: the classes and enums.
    returns: the JSON.
    """
    unsafe:
        var tag = value_tag(a)
        if tag == TAG_NONE:
            return JsonNull
        match t.kind:
            case "int":
                return JsonInt(value_payload(a))
            case "float":
                if tag == TAG_INT:
                    return JsonFloat(float(value_payload(a)))
                return JsonFloat(float_of_bits(value_payload(a)))
            case "bool":
                return JsonBool(value_payload(a) & 255 != 0)
            case "char":
                return JsonStr(str(char(value_payload(a))))
            case "str":
                return JsonStr(value_str(a))
            case "none":
                return JsonNull
            case "num":
                if t.name.starts_with("float") or t.name == "bfloat16":
                    return JsonFloat(float_of_bits(value_payload(a)))
                return JsonInt(value_payload(a))
            case "list":
                return encode_items(a, t.args[0], ts)
            case "set":
                return encode_items(a, t.args[0], ts)
            case "tuple":
                var out: list[Json] = []
                for i in range(value_list_len(a)):
                    out.append(encode_box(value_list_slot(a, i), t.args[i], ts))
                return JsonArray(out)
            case "dict":
                var kk = value_dict_kkind(a)
                var vk = value_dict_vkind(a)
                var members: dict[str, Json] = {}
                for i in range(value_dict_len(a)):
                    members[key_text(value_dict_key_slot(a, i), kk)] = encode_slot(
                        value_dict_val_slot(a, i),
                        vk,
                        t.args[1],
                        ts,
                    )
                return JsonObject(members)
            case "option":
                if tag != TAG_ENUM or value_enum_name(a) != "Some":
                    return JsonNull
                return encode_box(enum_payload(a, 0), t.args[0], ts)
            case "result":
                var which = value_enum_name(a)
                var inner = t.args[0] if which == "Ok" else t.args[1]
                return JsonObject(
                    {"ok" if which == "Ok" else "err": encode_box(enum_payload(a, 0), inner, ts)},
                )
            case "class":
                match ts.classes.get(t.name):
                    case Some(c):
                        var o = encode_class(a, c, ts)
                        if date_kind(t.name) != "":
                            return JsonStr(date_text(o, date_kind(t.name)))
                        if rich_kind(t.name) != "":
                            # a URL, an e-mail address, a UUID: its text
                            match o:
                                case JsonObject(members):
                                    for k in members:
                                        return members[k].clone()
                                case _:
                                    pass
                        return o
                    case None:
                        return JsonNull
            case "enum":
                match ts.enums.get(t.name):
                    case Some(e):
                        if is_json_enum(e):
                            return json_of_encoded(encode_enum(a, e, ts))
                        return encode_enum(a, e, ts)
                    case None:
                        return JsonNull
            case _:
                return JsonNull

def is_json_enum(e: EnumType) -> bool:
    """Whether an enum is std.json's `Json` (its name and its variants):
    a value of it is JSON as it is.

    e: the enum.
    returns: true for Json.
    """
    if e.name != "Json" or len(e.variants) != 7:
        return false
    var names: list[str] = []
    for v in e.variants:
        names.append(v[0])
    return ",".join(names) == "JsonNull,JsonBool,JsonInt,JsonFloat,JsonStr,JsonArray,JsonObject"

def json_of_encoded(j: Json) -> Json:
    """A `Json` value from its enum encoding (`"JsonNull"`,
    `{"JsonInt": 3}`, `{"JsonArray": [...]}`, `{"JsonObject": {...}}`),
    whose nested values are already JSON (they were encoded as Json too).

    j: the encoding.
    returns: the JSON it holds.
    """
    match j:
        case JsonObject(members):
            if len(members) != 1:
                return JsonNull
            for k in members:
                return members[k].clone()
            return JsonNull
        case _:
            return JsonNull

def encode_items(a: int, elem: TType, ts: TypeSet) -> Json:
    """A list's or a set's elements as an array.

    a: the box.
    elem: the element type.
    ts: the classes and enums.
    returns: the array.
    """
    unsafe:
        var kind = value_list_kind(a)
        var out: list[Json] = []
        for i in range(value_list_len(a)):
            out.append(encode_slot(value_list_slot(a, i), kind, elem, ts))
        return JsonArray(out)

def class_kinds(a: int) -> str:
    """A class instance's field storage kinds.

    a: the box.
    returns: one character per field.
    """
    unsafe:
        var o: ptr[int] = ptr_at(a)
        var cd: ptr[int] = ptr_at(o[2])
        return c_str(ptr_at(cd[4]))

def encode_class(a: int, c: ClassType, ts: TypeSet) -> Json:
    """A class instance as an object of its fields.

    a: the box.
    c: the class.
    ts: the classes and enums.
    returns: the object.
    """
    unsafe:
        var kinds = class_kinds(a)
        var members: dict[str, Json] = {}
        var n = value_class_nfields(a)
        for i in range(min(n, len(c.fields))):
            members[c.fields[i][0]] = encode_slot(
                value_class_field_slot(a, i),
                kinds[i],
                c.fields[i][1],
                ts,
            )
        return JsonObject(members)

def enum_payload(a: int, i: int) -> int:
    """An enum value's payload slot i (always a box).

    a: the box.
    i: the index.
    returns: the payload's box address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(a)
        var ed: ptr[int] = ptr_at(o[2])
        var pl: ptr[int] = ptr_at(ed[2])
        return pl[i]

def enum_npayload(a: int) -> int:
    """An enum value's payload count.

    a: the box.
    returns: it.
    """
    unsafe:
        var o: ptr[int] = ptr_at(a)
        var ed: ptr[int] = ptr_at(o[2])
        return ed[3]

def encode_enum(a: int, e: EnumType, ts: TypeSet) -> Json:
    """An enum value: a unit variant's name, else `{"Variant": payload}`
    (one payload value as itself, several as an array).

    a: the box.
    e: the enum.
    ts: the classes and enums.
    returns: the JSON.
    """
    unsafe:
        var v = value_enum_name(a)
        for var_def in e.variants:
            if var_def[0] == v:
                var ps = var_def[1]
                if len(ps) == 1 and is_union(e):
                    # a union: the payload alone
                    return encode_box(enum_payload(a, 0), ps[0], ts)
                if len(ps) == 0:
                    return JsonStr(v)
                if len(ps) == 1:
                    return JsonObject({v: encode_box(enum_payload(a, 0), ps[0], ts)})
                var items: list[Json] = []
                for i in range(len(ps)):
                    items.append(encode_box(enum_payload(a, i), ps[i], ts))
                return JsonObject({v: JsonArray(items)})
        return JsonStr(v)

# ---------------------------------------------------------------- decode

def kind_name(j: Json) -> str:
    """A JSON value's kind, for messages.

    j: the value.
    returns: "null", "a boolean", ...
    """
    match j:
        case JsonNull:
            return "null"
        case JsonBool(_):
            return "a boolean"
        case JsonInt(_):
            return "an integer"
        case JsonFloat(_):
            return "a number"
        case JsonStr(_):
            return "a string"
        case JsonArray(_):
            return "an array"
        case JsonObject(_):
            return "an object"

def fail(errs: var list[FieldError], loc: list[Json], kind: str, msg: str, input: Json) -> int:
    """Record an error.

    errs: the errors.
    loc: where.
    kind: its type.
    msg: its message.
    input: the value.
    returns: 0 (no value).
    """
    errs.append(FieldError(loc.clone(), kind, msg, input.clone(), JsonNull))
    return 0

def fail_ctx(
    errs: var list[FieldError],
    loc: list[Json],
    kind: str,
    msg: str,
    input: Json,
    ctx: Json,
) -> int:
    """Record an error with its context.

    errs: the errors.
    loc: where.
    kind: its type.
    msg: its message.
    input: the value.
    ctx: the context.
    returns: 0 (no value).
    """
    errs.append(FieldError(loc.clone(), kind, msg, input.clone(), ctx.clone()))
    return 0

def at(loc: list[Json], part: str) -> list[Json]:
    """A location one key further.

    loc: the location.
    part: the key.
    returns: the new location.
    """
    var out = loc.clone()
    out.append(JsonStr(part))
    return out

def at_i(loc: list[Json], i: int) -> list[Json]:
    """A location one index further.

    loc: the location.
    i: the index.
    returns: the new location.
    """
    var out = loc.clone()
    out.append(JsonInt(i))
    return out

def loc_of(parts: list[str]) -> list[Json]:
    """A location of keys.

    parts: the keys.
    returns: the location.
    """
    var out: list[Json] = []
    for p in parts:
        out.append(JsonStr(p))
    return out

def bool_word(s: str) -> Option[bool]:
    """pydantic's words for a boolean (any case).

    s: the text.
    returns: the boolean, or none.
    """
    var l = s.lower()
    if ["1", "on", "t", "true", "y", "yes"].contains(l):
        return Some(true)
    if ["0", "off", "f", "false", "n", "no"].contains(l):
        return Some(false)
    return None

def expected_list(names: list[str]) -> str:
    """pydantic's list of the expected values: `'a', 'b' or 'c'`.

    names: the values.
    returns: the text.
    """
    var quoted: list[str] = []
    for n in names:
        quoted.append("'" + n + "'")
    if len(quoted) <= 1:
        return "".join(quoted)
    return ", ".join(quoted[0:len(quoted) - 1]) + " or " + quoted[len(quoted) - 1]

def box_int(i: int) -> int:
    """A new int box.

    i: the value.
    returns: its address.
    """
    unsafe:
        return __box(i)

def box_float(f: float) -> int:
    """A new float box.

    f: the value.
    returns: its address.
    """
    unsafe:
        return __box(f)

def box_bool(b: bool) -> int:
    """A bool box.

    b: the value.
    returns: its address.
    """
    unsafe:
        return __box(b)

def box_json(j: Json) -> int:
    """A new reference to a Json value (a parameter of type Json takes the
    request's JSON as it is).

    j: the value.
    returns: its address.
    """
    unsafe:
        return __box(j)

def box_str(s: str) -> int:
    """A new str box.

    s: the value.
    returns: its address.
    """
    unsafe:
        return __box(s)

def box_none() -> int:
    """The none box.

    returns: its address.
    """
    unsafe:
        return __box(none)

def new_list(kind: char) -> int:
    """A new empty list storing kind.

    kind: 'i', 'f', 'o', 'c' or 'b'.
    returns: its address.
    """
    unsafe:
        if kind == 'i':
            var a: list[int] = []
            return __box(a)
        if kind == 'f':
            var b: list[float] = []
            return __box(b)
        if kind == 'o':
            var c: list[bool] = []
            return __box(c)
        if kind == 'c':
            var d: list[char] = []
            return __box(d)
        var e: list[str] = []
        return __box(e)

def raw_bits(a: int, kind: char) -> int:
    """A scalar box's payload bits at a raw storage kind.

    a: the box (int, float, bool or char).
    kind: the kind.
    returns: the bits.
    """
    unsafe:
        var p = value_payload(a)
        if kind == 'o':
            return p & 255
        return p

def supported(t: TType, ts: TypeSet) -> str:
    """Why a type cannot cross as JSON ("" when it can).

    t: the type.
    ts: the classes and enums.
    returns: the reason.
    """
    match t.kind:
        case "num":
            return t.name + " (a fixed-width number: use int or float)"
        case "fn":
            return "a function"
        case "other":
            return t.name
        case "result":
            return "a Result"
        case _:
            for a in t.args:
                var r = supported(a, ts)
                if r != "":
                    return r
            return ""

def decode_json(j: Json, t: TType, ts: TypeSet, loc: list[Json], errs: var list[FieldError]) -> int:
    """A JSON value as a pat value of type t, validated by pydantic's rules
    in lax mode (an int takes an integer, an integral number, a string of
    one or a boolean; a float any number or a string of one; a bool a
    boolean, 0, 1 or one of pydantic's words; a class an object whose
    fields are all present — an Option field or a field with a default
    may be missing — and whose extra keys are ignored; an enum of unit
    variants a variant's name, else `{"Variant": payload}`); an error is
    pydantic's (type, message, input, context).

    j: the JSON (borrowed).
    t: the type.
    ts: the classes and enums.
    loc: where j is, for errors.
    errs: the errors, appended to.
    returns: a new reference to the value, or 0 with errors recorded.
    """
    match t.kind:
        case "int":
            match j:
                case JsonInt(i):
                    return box_int(i)
                case JsonFloat(f):
                    if f == float(int(f)) and f > -9.2e18 and f < 9.2e18:
                        return box_int(int(f))
                    return fail(
                        errs,
                        loc,
                        "int_from_float",
                        "Input should be a valid integer, got a number with a fractional part",
                        j,
                    )
                case JsonStr(s):
                    match s.trim().parse_int():
                        case Some(i):
                            return box_int(i)
                        case None:
                            return fail(
                                errs,
                                loc,
                                "int_parsing",
                                "Input should be a valid integer, unable to parse string as an integer",
                                j,
                            )
                case JsonBool(b):
                    return box_int(1 if b else 0)
                case _:
                    return fail(errs, loc, "int_type", "Input should be a valid integer", j)
        case "float":
            match j:
                case JsonInt(i):
                    return box_float(float(i))
                case JsonFloat(f):
                    return box_float(f)
                case JsonStr(s):
                    match s.trim().parse_float():
                        case Some(f):
                            return box_float(f)
                        case None:
                            return fail(
                                errs,
                                loc,
                                "float_parsing",
                                "Input should be a valid number, unable to parse string as a number",
                                j,
                            )
                case JsonBool(b):
                    return box_float(1.0 if b else 0.0)
                case _:
                    return fail(errs, loc, "float_type", "Input should be a valid number", j)
        case "bool":
            match j:
                case JsonBool(b):
                    return box_bool(b)
                case JsonInt(i):
                    if i == 0 or i == 1:
                        return box_bool(i == 1)
                    return fail(
                        errs,
                        loc,
                        "bool_parsing",
                        "Input should be a valid boolean, unable to interpret input",
                        j,
                    )
                case JsonFloat(f):
                    if f == 0.0 or f == 1.0:
                        return box_bool(f == 1.0)
                    return fail(
                        errs,
                        loc,
                        "bool_parsing",
                        "Input should be a valid boolean, unable to interpret input",
                        j,
                    )
                case JsonStr(s):
                    match bool_word(s):
                        case Some(b):
                            return box_bool(b)
                        case None:
                            return fail(
                                errs,
                                loc,
                                "bool_parsing",
                                "Input should be a valid boolean, unable to interpret input",
                                j,
                            )
                case _:
                    return fail(errs, loc, "bool_type", "Input should be a valid boolean", j)
        case "str":
            match j:
                case JsonStr(s):
                    return box_str(s)
                case _:
                    return fail(errs, loc, "string_type", "Input should be a valid string", j)
        case "char":
            match j:
                case JsonStr(s):
                    if len(s) == 1:
                        unsafe:
                            return __c_pat_box_char(int(s[0]))
                    return fail_ctx(
                        errs,
                        loc,
                        "string_too_long" if len(s) > 1 else "string_too_short",
                        "String should have at least 1 character" if len(s) == 0 else "String should have at most 1 character",
                        j,
                        JsonObject({"min_length" if len(s) == 0 else "max_length": JsonInt(1)}),
                    )
                case _:
                    return fail(errs, loc, "string_type", "Input should be a valid string", j)
        case "none":
            match j:
                case JsonNull:
                    return box_none()
                case _:
                    return fail(errs, loc, "none_required", "Input should be None", j)
        case "option":
            match j:
                case JsonNull:
                    return option_none()
                case _:
                    var inner = decode_json(j, t.args[0], ts, loc, errs)
                    if inner == 0:
                        return 0
                    return option_some(inner)
        case "list":
            return decode_items(j, t.args[0], ts, loc, errs, false)
        case "set":
            return decode_items(j, t.args[0], ts, loc, errs, true)
        case "tuple":
            return decode_tuple(j, t, ts, loc, errs)
        case "dict":
            return decode_dict(j, t, ts, loc, errs)
        case "class":
            match ts.classes.get(t.name):
                case Some(c):
                    var rk = rich_kind(t.name)
                    if rk != "":
                        return decode_rich(j, rk, c, loc, errs)
                    var dk = date_kind(t.name)
                    if dk != "":
                        return decode_date(j, dk, c, loc, errs)
                    return decode_class(j, c, ts, loc, errs)
                case None:
                    return fail(errs, loc, "value_error", "unknown class " + t.name, j)
        case "enum":
            match ts.enums.get(t.name):
                case Some(e):
                    if is_json_enum(e):
                        return box_json(j)
                    return decode_enum(j, e, ts, loc, errs)
                case None:
                    return fail(errs, loc, "value_error", "unknown enum " + t.name, j)
        case _:
            return fail(errs, loc, "value_error", "cannot take " + t.spell() + " from JSON", j)

def decode_rich(
    j: Json,
    kind: str,
    c: ClassType,
    loc: list[Json],
    errs: var list[FieldError],
) -> int:
    """A URL, an e-mail address or a UUID from its JSON text, validated
    as pydantic validates one (its error types and messages).

    j: the JSON.
    kind: "url", "email" or "uuid" (patdyn.rich's `rich_kind`).
    c: the class.
    loc: where j is.
    errs: the errors.
    returns: a new reference to the value, or 0 with errors recorded.
    """
    match j:
        case JsonStr(s):
            var text = ""
            if kind == "url":
                var r = http_url_check(s)
                if r[1] == "url_scheme":
                    return fail_ctx(
                        errs,
                        loc,
                        "url_scheme",
                        "URL scheme should be 'http' or 'https'",
                        j,
                        JsonObject({"expected_schemes": JsonStr("'http' or 'https'")}),
                    )
                if r[1] != "":
                    return fail_ctx(
                        errs,
                        loc,
                        r[1],
                        "Input should be a valid URL, " + r[2],
                        j,
                        JsonObject({"error": JsonStr(r[2])}),
                    )
                text = r[0]
            elif kind == "email":
                var r = email_check(s)
                if r[1] != "":
                    return fail_ctx(
                        errs,
                        loc,
                        "value_error",
                        "value is not a valid email address: " + r[1],
                        j,
                        JsonObject({"reason": JsonStr(r[1])}),
                    )
                text = r[0]
            else:
                var r = uuid_check(s)
                if r[1] != "":
                    return fail_ctx(
                        errs,
                        loc,
                        "uuid_parsing",
                        "Input should be a valid UUID, " + r[1],
                        j,
                        JsonObject({"error": JsonStr(r[1])}),
                    )
                text = r[0]
            return new_instance(c, [box_str(text)])
        case _:
            if kind == "url":
                return fail(errs, loc, "url_type", "URL input should be a string or URL", j)
            if kind == "uuid":
                return fail(
                    errs,
                    loc,
                    "uuid_type",
                    "UUID input should be a string, bytes or UUID object",
                    j,
                )
            return fail(errs, loc, "string_type", "Input should be a valid string", j)

def field_int(o: Json, name: str) -> int:
    """An object's integer member (0 when absent).

    o: the object.
    name: the member.
    returns: it.
    """
    match o.get(name):
        case Some(JsonInt(i)):
            return i
        case _:
            return 0

def date_text(o: Json, kind: str) -> str:
    """A std.datetime value (its fields as JSON) as pydantic writes it.

    o: the fields.
    kind: "datetime", "date", "time" or "timedelta".
    returns: the text.
    """
    var off = o.get("offset").unwrap_or(JsonNull)
    var has = false
    var secs = 0
    match off:
        case JsonInt(i):
            has = true
            secs = i
        case _:
            pass
    var date = pad(field_int(o, "year"), 4) + "-" + pad(field_int(o, "month"), 2) + "-" + pad(field_int(o, "day"), 2)
    var time = iso_time(
        field_int(o, "hour"),
        field_int(o, "minute"),
        field_int(o, "second"),
        field_int(o, "microsecond"),
    )
    match kind:
        case "datetime":
            return date + "T" + time + iso_offset(has, secs)
        case "date":
            return date
        case "time":
            return time + iso_offset(has, secs)
        case _:
            return iso_duration(
                field_int(o, "days"),
                field_int(o, "seconds"),
                field_int(o, "microseconds"),
            )

def date_instance(c: ClassType, fields: dict[str, int], has_offset: bool, offset: int) -> int:
    """A std.datetime value from its fields.

    c: its class.
    fields: its integer fields by name.
    has_offset: whether it has a UTC offset.
    offset: the offset in seconds.
    returns: the instance.
    """
    var vals: list[int] = []
    for f in c.fields:
        if f[0] == "offset":
            vals.append(option_some(box_int(offset)) if has_offset else option_none())
        else:
            vals.append(box_int(fields.get(f[0]).unwrap_or(0)))
    return new_instance(c, vals)

def duration_micros(s: str) -> (int, str):
    """A duration's text as microseconds, as pydantic reads one (ISO 8601
    `P...`, `[-]HH:MM:SS[.f]`, or a number of seconds).

    s: the text.
    returns: (the microseconds, "") or (0, speedate's error).
    """
    var t = s.trim()
    var sign = 1
    if t.starts_with("-"):
        sign = -1
        t = t.byte_slice(1, t.byte_len())
    elif t.starts_with("+"):
        t = t.byte_slice(1, t.byte_len())
    if t.starts_with("P") or t.starts_with("p"):
        var total = 0.0
        var in_time = false
        var num = ""
        for c in t.byte_slice(1, t.byte_len()):
            if c == 'T' or c == 't':
                in_time = true
            elif (c >= '0' and c <= '9') or c == '.':
                num += str(c)
            else:
                match num.parse_float():
                    case Some(v):
                        if c == 'D' or c == 'd':
                            total += v * 86400.0
                        elif c == 'W' or c == 'w':
                            total += v * 604800.0
                        elif (c == 'H' or c == 'h') and in_time:
                            total += v * 3600.0
                        elif (c == 'M' or c == 'm') and in_time:
                            total += v * 60.0
                        elif (c == 'S' or c == 's') and in_time:
                            total += v
                        else:
                            return (0, "invalid digit in duration")
                    case None:
                        return (0, "invalid digit in duration")
                num = ""
        if num != "":
            return (0, "invalid digit in duration")
        return (sign * int(total * 1000000.0 + 0.5), "")
    if t.contains(":"):
        var tp = parse_time_part(t, 0)
        if tp[1] != "":
            return (0, tp[1])
        return (sign * ((tp[0][0] * 3600 + tp[0][1] * 60 + tp[0][2]) * 1000000 + tp[0][3]), "")
    match t.parse_float():
        case Some(v):
            return (sign * int(v * 1000000.0 + 0.5), "")
        case None:
            return (0, "invalid digit in duration")

def decode_date(
    j: Json,
    kind: str,
    c: ClassType,
    loc: list[Json],
    errs: var list[FieldError],
) -> int:
    """A datetime, a date, a time or a timedelta, validated as pydantic
    validates one (speedate's formats; a number is a Unix timestamp or a
    count of seconds); std.datetime's class.

    j: the JSON.
    kind: "datetime", "date", "time" or "timedelta".
    c: the class.
    loc: where.
    errs: the errors.
    returns: a new reference to the value, or 0 with errors recorded.
    """
    var f: dict[str, int] = {}
    var num = 0.0
    var is_num = false
    match j:
        case JsonInt(i):
            num = float(i)
            is_num = true
        case JsonFloat(x):
            num = x
            is_num = true
        case JsonStr(s):
            # pydantic reads a numeric string as the number
            match s.trim().parse_float():
                case Some(x):
                    num = x
                    is_num = true
                case None:
                    pass
        case _:
            pass
    if kind == "timedelta":
        var us = 0
        if is_num:
            us = int(num * 1000000.0 + (0.5 if num >= 0.0 else -0.5))
        else:
            match j:
                case JsonStr(s):
                    var d = duration_micros(s)
                    if d[1] != "":
                        return fail_ctx(
                            errs,
                            loc,
                            "time_delta_parsing",
                            "Input should be a valid timedelta, " + d[1],
                            j,
                            JsonObject({"error": JsonStr(d[1])}),
                        )
                    us = d[0]
                case _:
                    return fail(
                        errs,
                        loc,
                        "time_delta_type",
                        "Input should be a valid timedelta",
                        j,
                    )
        var day_us = 86400000000
        var days = us / day_us
        if us < 0 and days * day_us != us:
            days -= 1
        var rest = us - days * day_us
        f["days"] = days
        f["seconds"] = rest / 1000000
        f["microseconds"] = rest % 1000000
        return date_instance(c, f, false, 0)
    if is_num:
        if kind == "time":
            var whole = int(num)
            f["hour"] = whole / 3600
            f["minute"] = whole % 3600 / 60
            f["second"] = whole % 60
            f["microsecond"] = int((num - float(whole)) * 1000000.0 + 0.5)
            return date_instance(c, f, false, 0)
        var ts = from_timestamp(num)
        f["year"] = ts[0]
        f["month"] = ts[1]
        f["day"] = ts[2]
        if kind == "date":
            if ts[3] != 0 or ts[4] != 0 or ts[5] != 0 or ts[6] != 0:
                return fail(
                    errs,
                    loc,
                    "date_from_datetime_inexact",
                    "Datetimes provided to dates should have zero time - e.g. be exact dates",
                    j,
                )
            return date_instance(c, f, false, 0)
        f["hour"] = ts[3]
        f["minute"] = ts[4]
        f["second"] = ts[5]
        f["microsecond"] = ts[6]
        return date_instance(c, f, true, 0)
    match j:
        case JsonStr(s):
            if kind == "time":
                var tp = parse_time_part(s, 0)
                if tp[1] != "":
                    return fail_ctx(
                        errs,
                        loc,
                        "time_parsing",
                        "Input should be in a valid time format, " + tp[1],
                        j,
                        JsonObject({"error": JsonStr(tp[1])}),
                    )
                f["hour"] = tp[0][0]
                f["minute"] = tp[0][1]
                f["second"] = tp[0][2]
                f["microsecond"] = tp[0][3]
                return date_instance(c, f, tp[0][4] == 1, tp[0][5])
            var what = "datetime_from_date_parsing" if kind == "datetime" else "date_from_datetime_parsing"
            var lead = "Input should be a valid datetime or date, " if kind == "datetime" else "Input should be a valid date or datetime, "
            var dp = parse_date_part(s)
            if dp[1] != "":
                return fail_ctx(
                    errs,
                    loc,
                    what,
                    lead + dp[1],
                    j,
                    JsonObject({"error": JsonStr(dp[1])}),
                )
            f["year"] = dp[0][0]
            f["month"] = dp[0][1]
            f["day"] = dp[0][2]
            var has_tz = false
            var off = 0
            if s.byte_len() > 10:
                var sep = s.byte(10)
                var tp = parse_time_part(s, 11) if sep == 84 or sep == 116 or sep == 32 or sep == 95 else ([], "unexpected extra characters at the end of the input")
                if tp[1] != "":
                    # pydantic reports the date reading's error
                    var e = "unexpected extra characters at the end of the input"
                    return fail_ctx(errs, loc, what, lead + e, j, JsonObject({"error": JsonStr(e)}))
                f["hour"] = tp[0][0]
                f["minute"] = tp[0][1]
                f["second"] = tp[0][2]
                f["microsecond"] = tp[0][3]
                has_tz = tp[0][4] == 1
                off = tp[0][5]
                if kind == "date" and (tp[0][0] != 0 or tp[0][1] != 0 or tp[0][2] != 0 or tp[0][3] != 0):
                    return fail(
                        errs,
                        loc,
                        "date_from_datetime_inexact",
                        "Datetimes provided to dates should have zero time - e.g. be exact dates",
                        j,
                    )
            return date_instance(c, f, has_tz and kind == "datetime", off)
        case _:
            var tname = "datetime" if kind == "datetime" else kind
            return fail(errs, loc, tname + "_type", "Input should be a valid " + tname, j)

def option_none() -> int:
    """The None value of an Option.

    returns: its address.
    """
    unsafe:
        var nothing: ptr[int] = alloc(1)
        var r = __c_pat_enum_new(cname("Option"), cname("None"), nothing, 0)
        nothing.free()
        return r

def option_some(inner: int) -> int:
    """`Some(x)`, taking the reference to x.

    inner: x's box.
    returns: the option's address.
    """
    unsafe:
        var p: ptr[int] = alloc(1)
        p[0] = inner
        var r = __c_pat_enum_new(cname("Option"), cname("Some"), p, 1)
        p.free()
        return r

def num_text(j: Json) -> str:
    """A constraint's number as pydantic prints it (`1`, `1.5`).

    j: the number.
    returns: its text.
    """
    return json_dumps(j, ensure_ascii = false, separators = (",", ":"))

def num_of(j: Json) -> float:
    """A JSON number as a float.

    j: the number.
    returns: it (0 for anything else).
    """
    match j:
        case JsonInt(i):
            return float(i)
        case JsonFloat(f):
            return f
        case _:
            return 0.0

def constrain(
    v: int,
    t: TType,
    cons: Json,
    input: Json,
    loc: list[Json],
    errs: var list[FieldError],
) -> bool:
    """Check a decoded value against its constraints (pat's `int[ge=1]`,
    `str[min_length=3, pattern="^a"]`, `list[T][max_length=5]`), as
    pydantic does: one error, the first constraint missed (a string's
    lengths then its pattern; a number's multiple_of, le, lt, ge, gt).
    None passes (an `Option`'s constraints are its value's).

    v: the value's box (borrowed).
    t: its type.
    cons: the constraints (a JSON object; anything else: none).
    input: the value as given (the error's input).
    loc: where.
    errs: the errors.
    returns: whether it passes.
    """
    match cons:
        case JsonObject(_):
            pass
        case _:
            return true
    var ty = t
    unsafe:
        if value_tag(v) == TAG_NONE:
            return true
        if t.kind == "option":
            if value_tag(v) == TAG_ENUM and value_enum_name(v) == "None":
                return true
            return constrain(enum_payload(v, 0), t.args[0], cons, input, loc, errs)
        match cons.get("literal"):
            case Some(JsonArray(allowed)):
                # pydantic's Literal: one of the values
                var names: list[str] = []
                var here = ""
                if ty.kind == "str":
                    here = json_dumps(
                        JsonStr(value_str(v)),
                        ensure_ascii = false,
                        separators = (",", ":"),
                    )
                elif ty.kind == "int":
                    here = str(value_payload(v))
                elif ty.kind == "bool":
                    here = "true" if value_payload(v) != 0 else "false"
                var hit = false
                for a in allowed:
                    if json_dumps(a, ensure_ascii = false, separators = (",", ":")) == here:
                        hit = true
                    match a:
                        case JsonStr(s):
                            names.append(s)
                        case _:
                            names.append(
                                json_dumps(a, ensure_ascii = false, separators = (",", ":")),
                            )
                if not hit:
                    var exp = expected_list(names)
                    fail_ctx(
                        errs,
                        loc,
                        "literal_error",
                        "Input should be " + exp,
                        input,
                        JsonObject({"expected": JsonStr(exp)}),
                    )
                    return false
            case _:
                pass
        if ty.kind == "str" or ty.kind == "list" or ty.kind == "set":
            var n = len(value_str(v)) if ty.kind == "str" else value_list_len(v)
            var what = "String" if ty.kind == "str" else ("List" if ty.kind == "list" else "Set")
            var unit = "character" if ty.kind == "str" else "item"
            match cons.get("min_length"):
                case Some(m):
                    var k = int(num_of(m))
                    if n < k:
                        var plural = "" if k == 1 else "s"
                        if ty.kind == "str":
                            fail_ctx(
                                errs,
                                loc,
                                "string_too_short",
                                f"String should have at least {k} {unit}{plural}",
                                input,
                                JsonObject({"min_length": m.clone()}),
                            )
                        else:
                            fail_ctx(
                                errs,
                                loc,
                                "too_short",
                                f"{what} should have at least {k} {unit}{plural} after validation, not {n}",
                                input,
                                JsonObject({"field_type": JsonStr(what), "min_length": m.clone(), "actual_length": JsonInt(n)}),
                            )
                        return false
                case None:
                    pass
            match cons.get("max_length"):
                case Some(m):
                    var k = int(num_of(m))
                    if n > k:
                        var plural = "" if k == 1 else "s"
                        if ty.kind == "str":
                            fail_ctx(
                                errs,
                                loc,
                                "string_too_long",
                                f"String should have at most {k} {unit}{plural}",
                                input,
                                JsonObject({"max_length": m.clone()}),
                            )
                        else:
                            fail_ctx(
                                errs,
                                loc,
                                "too_long",
                                f"{what} should have at most {k} {unit}{plural} after validation, not {n}",
                                input,
                                JsonObject({"field_type": JsonStr(what), "max_length": m.clone(), "actual_length": JsonInt(n)}),
                            )
                        return false
                case None:
                    pass
            if ty.kind == "str":
                match cons.get("pattern"):
                    case Some(JsonStr(pat)):
                        var ok = false
                        match regex(pat):
                            case Ok(r):
                                ok = r.matches(value_str(v))
                            case Err(_):
                                ok = false
                        if not ok:
                            fail_ctx(
                                errs,
                                loc,
                                "string_pattern_mismatch",
                                f"String should match pattern '{pat}'",
                                input,
                                JsonObject({"pattern": JsonStr(pat)}),
                            )
                            return false
                    case _:
                        pass
            return true
        if ty.kind == "int" or ty.kind == "float":
            var x = float(value_payload(v)) if ty.kind == "int" else float_of_bits(value_payload(v))
            match cons.get("multiple_of"):
                case Some(m):
                    var d = num_of(m)
                    if d != 0.0 and x / d != float(int(x / d)):
                        fail_ctx(
                            errs,
                            loc,
                            "multiple_of",
                            "Input should be a multiple of " + num_text(m),
                            input,
                            JsonObject({"multiple_of": m.clone()}),
                        )
                        return false
                case None:
                    pass
            var checks = [
                ("le", "less_than_equal", "less than or equal to"),
                ("lt", "less_than", "less than"),
                ("ge", "greater_than_equal", "greater than or equal to"),
                ("gt", "greater_than", "greater than"),
            ]
            for c in checks:
                match cons.get(c[0]):
                    case Some(m):
                        var b = num_of(m)
                        var bad = (c[0] == "le" and x > b) or (c[0] == "lt" and x >= b) or (c[0] == "ge" and x < b) or (c[0] == "gt" and x <= b)
                        if bad:
                            fail_ctx(
                                errs,
                                loc,
                                c[1],
                                "Input should be " + c[2] + " " + num_text(m),
                                input,
                                JsonObject({c[0]: m.clone()}),
                            )
                            return false
                    case None:
                        pass
        return true

def decode_items(
    j: Json,
    elem: TType,
    ts: TypeSet,
    loc: list[Json],
    errs: var list[FieldError],
    as_set: bool,
) -> int:
    """An array as a list or a set.

    j: the JSON.
    elem: the element type.
    ts: the classes and enums.
    loc: where.
    errs: the errors.
    as_set: build a set.
    returns: the container, or 0.
    """
    match j:
        case JsonArray(xs):
            var kind = elem.storage()
            var out = 0
            unsafe:
                out = __c_pat_set_new_k(int(kind)) if as_set else new_list(kind)
            var ok = true
            for i in range(len(xs)):
                var v = decode_json(xs[i], elem, ts, at_i(loc, i), errs)
                if v == 0:
                    ok = false
                    continue
                unsafe:
                    if as_set:
                        __c_pat_set_add(out, v)
                    else:
                        __c_pat_list_append(out, v)
                    __c_pat_release(v)
            if not ok:
                release_box(out)
                return 0
            return out
        case _:
            if as_set:
                return fail(errs, loc, "set_type", "Input should be a valid set", j)
            return fail(errs, loc, "list_type", "Input should be a valid list", j)

def decode_tuple(
    j: Json,
    t: TType,
    ts: TypeSet,
    loc: list[Json],
    errs: var list[FieldError],
) -> int:
    """An array as a tuple of its exact length.

    j: the JSON.
    t: the tuple type.
    ts: the classes and enums.
    loc: where.
    errs: the errors.
    returns: the tuple, or 0.
    """
    match j:
        case JsonArray(xs):
            var n = len(t.args)
            var plural = "" if n == 1 else "s"
            if len(xs) < n:
                return fail_ctx(
                    errs,
                    loc,
                    "too_short",
                    f"Tuple should have at least {n} item{plural} after validation, not {len(xs)}",
                    j,
                    JsonObject({"field_type": JsonStr("Tuple"), "min_length": JsonInt(n), "actual_length": JsonInt(len(xs))}),
                )
            if len(xs) > n:
                return fail_ctx(
                    errs,
                    loc,
                    "too_long",
                    f"Tuple should have at most {n} item{plural} after validation, not {len(xs)}",
                    j,
                    JsonObject({"field_type": JsonStr("Tuple"), "max_length": JsonInt(n), "actual_length": JsonInt(len(xs))}),
                )
            var items: list[int] = []
            var ok = true
            for i in range(n):
                var v = decode_json(xs[i], t.args[i], ts, at_i(loc, i), errs)
                if v == 0:
                    ok = false
                items.append(v)
            if not ok:
                for v in items:
                    release_box(v)
                return 0
            unsafe:
                var p: ptr[int] = alloc(n if n > 0 else 1)
                for i in range(n):
                    p[i] = items[i]
                var r = __c_pat_tuple_new(p, n)
                p.free()
                return r
        case _:
            return fail(errs, loc, "tuple_type", "Input should be a valid tuple", j)

def decode_dict(j: Json, t: TType, ts: TypeSet, loc: list[Json], errs: var list[FieldError]) -> int:
    """An object as a dict (keys read as the key type: text, or an int's
    or a float's spelling).

    j: the JSON.
    t: the dict type.
    ts: the classes and enums.
    loc: where.
    errs: the errors.
    returns: the dict, or 0.
    """
    match j:
        case JsonObject(members):
            var kt = t.args[0]
            if kt.kind != "str" and kt.kind != "int" and kt.kind != "float":
                return fail(
                    errs,
                    loc,
                    "value_error",
                    "dict keys from JSON are str, int or float, not " + kt.spell(),
                    j,
                )
            var out = 0
            unsafe:
                out = __c_pat_dict_new_k(int(kt.storage()), int(t.args[1].storage()))
            var ok = true
            for key in members:
                var k = 0
                if kt.kind == "str":
                    k = box_str(key)
                elif kt.kind == "int":
                    match key.trim().parse_int():
                        case Some(i):
                            k = box_int(i)
                        case None:
                            fail(
                                errs,
                                at(at(loc, key), "[key]"),
                                "int_parsing",
                                "Input should be a valid integer, unable to parse string as an integer",
                                JsonStr(key),
                            )
                else:
                    match key.parse_float():
                        case Some(f):
                            k = box_float(f)
                        case None:
                            fail(
                                errs,
                                at(at(loc, key), "[key]"),
                                "float_parsing",
                                "Input should be a valid number, unable to parse string as a number",
                                JsonStr(key),
                            )
                var v = decode_json(members[key], t.args[1], ts, at(loc, key), errs)
                if k == 0 or v == 0:
                    ok = false
                    release_box(k)
                    release_box(v)
                    continue
                unsafe:
                    __c_pat_index_set(out, k, v)
                release_box(k)
                release_box(v)
            if not ok:
                release_box(out)
                return 0
            return out
        case _:
            return fail(errs, loc, "dict_type", "Input should be a valid dictionary", j)

def default_value(
    d: str,
    t: TType,
    ts: TypeSet,
    loc: list[Json],
    errs: var list[FieldError],
) -> int:
    """A field's default (its JSON text) as a value.

    d: the default.
    t: the field's type.
    ts: the classes and enums.
    loc: the field's place.
    errs: the errors.
    returns: the value's box, or 0 with errors recorded.
    """
    try:
        var j = json_loads(d)
        return decode_json(j, t, ts, loc, errs)
    except ValueError as e:
        return fail(errs, loc, "value_error", "bad default: " + e.message(), JsonStr(d))

def new_instance(c: ClassType, vals: list[int]) -> int:
    """An instance of a class from its fields' values (the references

    c: the class.
    vals: each field's value, in order.
    taken: a box goes in its slot, a scalar's bits in its raw slot). [not a parameter]
    returns: the instance.
    """
    var names: list[str] = []
    var kinds = ""
    for f in c.fields:
        names.append(f[0])
        kinds += str(f[1].storage())
    var n = len(vals)
    var inst = 0
    unsafe:
        inst = __c_pat_class_new(cname(c.name), cname(",".join(names)), n, cname(kinds))
        var o: ptr[int] = ptr_at(inst)
        var cd: ptr[int] = ptr_at(o[2])
        var slots: ptr[int] = ptr_at(cd[3])
        for i in range(n):
            var k = kinds[i]
            if k == 'b':
                slots[i] = vals[i]
            else:
                slots[i] = raw_bits(vals[i], k)
                __c_pat_release(vals[i])
    return inst

def decode_class(
    j: Json,
    c: ClassType,
    ts: TypeSet,
    loc: list[Json],
    errs: var list[FieldError],
) -> int:
    """An object as an instance of a class: every field present but those
    with a default (taken), extra keys ignored (refused under
    `@schema(extra="forbid")`).

    j: the JSON.
    c: the class.
    ts: the classes and enums.
    loc: where.
    errs: the errors.
    returns: the instance, or 0.
    """
    match j:
        case JsonObject(members):
            var n = len(c.fields)
            var vals: list[int] = []
            var ok = true
            for f in c.fields:
                var v = 0
                if not members.contains(f[0]):
                    # pydantic's: a field without a default is required,
                    # an Option one too
                    if f[0] in c.defaults:
                        v = default_value(c.defaults[f[0]], f[1], ts, at(loc, f[0]), errs)
                    else:
                        fail(errs, at(loc, f[0]), "missing", "Field required", j)
                else:
                    v = decode_json(members[f[0]], f[1], ts, at(loc, f[0]), errs)
                    if v != 0 and f[0] in c.constraints:
                        try:
                            if not constrain(v, f[1], json_loads(c.constraints[f[0]]), members[f[0]], at(loc, f[0]), errs):
                                release_box(v)
                                v = 0
                        except ValueError:
                            pass
                if v == 0:
                    ok = false
                vals.append(v)
            if c.meta != "" and c.meta.contains("\"extra\":\"forbid\""):
                # pydantic's extra="forbid": a key the class lacks
                for key in members:
                    var known = false
                    for f in c.fields:
                        if f[0] == key:
                            known = true
                    if not known:
                        fail(
                            errs,
                            at(loc, key),
                            "extra_forbidden",
                            "Extra inputs are not permitted",
                            members[key],
                        )
                        ok = false
            if not ok:
                for v in vals:
                    release_box(v)
                return 0
            return new_instance(c, vals)
        case _:
            return fail(
                errs,
                loc,
                "model_attributes_type",
                "Input should be a valid dictionary or object to extract fields from",
                j,
            )

def is_union(e: EnumType) -> bool:
    """Whether an enum is a union of its payloads (`@schema(union=true)`
    or `@schema(discriminator=...)`).

    e: the enum.
    returns: it.
    """
    return e.meta.contains("\"union\":true") or e.meta.contains("\"discriminator\":")

def variant_of(e: EnumType, i: int, payload: int) -> int:
    """An enum value of a variant with one payload.

    e: the enum.
    i: the variant's index.
    payload: the payload's box (taken).
    returns: the value.
    """
    unsafe:
        var p: ptr[int] = alloc(1)
        p[0] = payload
        var r = __c_pat_enum_new(cname(e.name), cname(e.variants[i][0]), p, 1)
        p.free()
        return r

def short(name: str) -> str:
    """A class's name without its module.

    name: the name.
    returns: it.
    """
    var parts = name.split(".")
    return parts[len(parts) - 1]

def tag_of(c: ClassType, field: str) -> str:
    """The tag a union member's discriminator field holds: its one
    literal, or its default.

    c: the member.
    field: the discriminator.
    returns: the tag ("" when it has none).
    """
    match c.constraints.get(field):
        case Some(ct):
            try:
                match json_loads(ct).get("literal"):
                    case Some(JsonArray(xs)):
                        match xs[0]:
                            case JsonStr(s):
                                return s
                            case _:
                                pass
                    case _:
                        pass
            except ValueError:
                pass
        case None:
            pass
    match c.defaults.get(field):
        case Some(d):
            try:
                match json_loads(d):
                    case JsonStr(s):
                        return s
                    case _:
                        pass
            except ValueError:
                pass
        case None:
            pass
    return ""

def decode_union(
    j: Json,
    e: EnumType,
    ts: TypeSet,
    loc: list[Json],
    errs: var list[FieldError],
) -> int:
    """A union's value, as pydantic validates one: by its discriminator's
    tag when it has one (the member's errors under the tag), else the
    first member that validates (all the members' errors, each under
    its name, when none does).

    j: the JSON.
    e: the union.
    ts: the classes and enums.
    loc: where.
    errs: the errors.
    returns: the value, or 0.
    """
    var disc = ""
    try:
        match json_loads(e.meta).get("discriminator"):
            case Some(JsonStr(d)):
                disc = d
            case _:
                pass
    except ValueError:
        pass
    if disc != "":
        var tags: list[str] = []
        for v in e.variants:
            var c = ts.classes.get(v[1][0].name) if len(v[1]) == 1 else None
            tags.append(tag_of(c.unwrap(), disc) if c.is_some() else "")
        var given = ""
        match j.get(disc):
            case Some(JsonStr(s)):
                given = s
            case _:
                return fail_ctx(
                    errs,
                    loc,
                    "union_tag_not_found",
                    f"Unable to extract tag using discriminator '{disc}'",
                    j,
                    JsonObject({"discriminator": JsonStr(f"'{disc}'")}),
                )
        for i in range(len(e.variants)):
            if tags[i] == given:
                var x = decode_json(j, e.variants[i][1][0], ts, at(loc, given), errs)
                if x == 0:
                    return 0
                return variant_of(e, i, x)
        var expected = ", ".join(["'" + t + "'" for t in tags])
        return fail_ctx(
            errs,
            loc,
            "union_tag_invalid",
            f"Input tag '{given}' found using '{disc}' does not match any of the expected tags: {expected}",
            j,
            JsonObject({"discriminator": JsonStr(f"'{disc}'"), "tag": JsonStr(given), "expected_tags": JsonStr(expected)}),
        )
    var all: list[FieldError] = []
    for i in range(len(e.variants)):
        if len(e.variants[i][1]) != 1:
            continue
        var t = e.variants[i][1][0]
        var mine: list[FieldError] = []
        var where = at(loc, short(t.name) if t.kind == "class" or t.kind == "enum" else t.spell())
        var x = decode_json(j, t, ts, where, mine)
        if x != 0:
            return variant_of(e, i, x)
        for m in mine:
            all.append(m.clone())
    for m in all:
        errs.append(m.clone())
    return 0

def decode_enum(
    j: Json,
    e: EnumType,
    ts: TypeSet,
    loc: list[Json],
    errs: var list[FieldError],
) -> int:
    """A unit variant's name, or `{"Variant": payload}` (one payload
    value as itself, several as an array), as an enum value.

    j: the JSON.
    e: the enum.
    ts: the classes and enums.
    loc: where.
    errs: the errors.
    returns: the value, or 0.
    """
    if is_union(e):
        return decode_union(j, e, ts, loc, errs)
    var names: list[str] = []
    var units = true
    for v in e.variants:
        names.append(v[0])
        if len(v[1]) > 0:
            units = false
    var choices = "one of " + ", ".join(names)
    var expected = expected_list(names)
    match j:
        case JsonStr(s):
            for v in e.variants:
                if v[0] == s:
                    if len(v[1]) > 0:
                        return fail(
                            errs,
                            loc,
                            "value_error",
                            f"`{s}` takes a payload: {{\"{s}\": ...}}",
                            j,
                        )
                    unsafe:
                        var nothing: ptr[int] = alloc(1)
                        var r = __c_pat_enum_new(cname(e.name), cname(s), nothing, 0)
                        nothing.free()
                        return r
            if units:
                return fail_ctx(
                    errs,
                    loc,
                    "enum",
                    "Input should be " + expected,
                    j,
                    JsonObject({"expected": JsonStr(expected)}),
                )
            return fail(errs, loc, "value_error", "expected " + choices, j)
        case JsonObject(members):
            if len(members) != 1:
                return fail(errs, loc, "value_error", "expected " + choices, j)
            var tag = members.keys()[0]
            for v in e.variants:
                if v[0] == tag and len(v[1]) > 0:
                    var ps = v[1]
                    var items: list[int] = []
                    var ok = true
                    if len(ps) == 1:
                        var x = decode_json(members[tag], ps[0], ts, at(loc, v[0]), errs)
                        ok = x != 0
                        items.append(x)
                    else:
                        match members[tag]:
                            case JsonArray(xs):
                                if len(xs) != len(ps):
                                    return fail(
                                        errs,
                                        at(loc, v[0]),
                                        "value_error",
                                        f"expected {len(ps)} values",
                                        members[tag],
                                    )
                                for i in range(len(ps)):
                                    var x = decode_json(
                                        xs[i],
                                        ps[i],
                                        ts,
                                        at_i(at(loc, v[0]), i),
                                        errs,
                                    )
                                    if x == 0:
                                        ok = false
                                    items.append(x)
                            case _:
                                return fail(
                                    errs,
                                    at(loc, v[0]),
                                    "value_error",
                                    f"expected an array of {len(ps)} values",
                                    members[tag],
                                )
                    if not ok:
                        for x in items:
                            release_box(x)
                        return 0
                    unsafe:
                        var p: ptr[int] = alloc(len(items))
                        for i in range(len(items)):
                            p[i] = items[i]
                        var r = __c_pat_enum_new(cname(e.name), cname(v[0]), p, len(items))
                        p.free()
                        return r
            return fail(errs, loc, "value_error", "expected " + choices, j)
        case _:
            if units:
                return fail_ctx(
                    errs,
                    loc,
                    "enum",
                    "Input should be " + expected,
                    j,
                    JsonObject({"expected": JsonStr(expected)}),
                )
            return fail(
                errs,
                loc,
                "value_error",
                "expected " + choices + ", got " + kind_name(j),
                j,
            )

# ---------------------------------------------------------------- calls

def gen_call(g: int, method: str, arg: int = 0) -> (str, int):
    """Resume a generator through one of its methods (`next`, `throw`
    with an exception, `close`), as its own code would.

    g: the generator's box (borrowed).
    method: "next", "throw" or "close".
    arg: `throw`'s exception's box (borrowed); 0 for the others.
    returns: ("item", the yielded value's new reference), ("end", 0), or
        ("error", the exception it ended with, a new reference).
    """
    unsafe:
        var args: ptr[int] = alloc(1)
        args[0] = arg
        var r = __c_pat_call_method(g, cname(method), args, 1 if arg != 0 else 0)
        args.free()
        var which = value_enum_name(r)
        var payload = enum_payload(r, 0)
        if which == "Err":
            var e = retain_box(payload)
            release_box(r)
            return ("error", e)
        if method == "close":
            release_box(r)
            return ("end", 0)
        if value_tag(payload) == TAG_ENUM and value_enum_name(payload) == "Some":
            var item = retain_box(enum_payload(payload, 0))
            release_box(r)
            return ("item", item)
        release_box(r)
        return ("end", 0)

class CallResult:
    """What a dynamic call gave.

    ok: it returned (else it raised).
    value: the result's or the raised value's box (a reference this
        holds: release it with `release_box`).
    error_name: the raised value's type name ("" when ok).
    error_message: the raised value's message (its `message()`; "" when
        ok).
    """
    ok: bool
    value: int
    error_name: str
    error_message: str

def call_typed(f: int, args: list[int]) -> CallResult:
    """Call a function value with boxed arguments (borrowed: the caller
    still releases them).

    f: the function value's box address.
    args: the arguments' box addresses.
    returns: its result, or what it raised.
    """
    unsafe:
        var n = len(args)
        var argv: ptr[int] = alloc(n if n > 0 else 1)
        for i in range(n):
            argv[i] = args[i]
        var r = __c_pat_call_closure(f, argv, n)
        argv.free()
        return call_outcome(r)

def call_typed_catching(f: int, args: list[int]) -> CallResult:
    """`call_typed` at a framework's boundary (a server's request): a
    panic in the call is caught and comes back as the error "panic" with
    its message (the values the call held are not dropped), where
    `call_typed` lets it end the program.

    f: the function value's box address.
    args: the arguments' box addresses (borrowed).
    returns: its result, what it raised, or the panic.
    """
    unsafe:
        var n = len(args)
        var argv: ptr[int] = alloc(n if n > 0 else 1)
        for i in range(n):
            argv[i] = args[i]
        var msgp: ptr[int] = alloc(1)
        var r = __c_pat_call_closure_catching(f, argv, n, msgp)
        argv.free()
        if r == 0:
            var text: ptr[uint8] = ptr_at(msgp[0])
            var msg = c_str(text) if msgp[0] != 0 else ""
            if msgp[0] != 0:
                text.free()
            msgp.free()
            return CallResult(false, box_none(), "panic", msg)
        msgp.free()
        return call_outcome(r)

def call_outcome(r: int) -> CallResult:
    """A dynamic call's outcome (its Result box, taken) as a CallResult.

    r: the outcome.
    returns: the result.
    """
    unsafe:
        var ok = value_tag(r) == TAG_ENUM and value_enum_name(r) == "Ok"
        var payload = __c_pat_retain(enum_payload(r, 0))
        __c_pat_release(r)
        if ok:
            return CallResult(true, payload, "", "")
        return error_result(payload)

def error_result(payload: int) -> CallResult:
    """A raised value (its box, taken) as a failed call's result: its type
    name and its message.

    payload: the raised value's box.
    returns: the result.
    """
    unsafe:
        var name = ""
        var msg = ""
        if value_tag(payload) == TAG_EXCEPTION:
            name = exception_name(payload)
            msg = exception_message(payload)
        elif value_tag(payload) == TAG_CLASS:
            var o: ptr[int] = ptr_at(payload)
            var cd: ptr[int] = ptr_at(o[2])
            name = c_str(ptr_at(cd[0]))
            # a raised class implements Error: its message()
            var none_args: ptr[int] = alloc(1)
            var m = __c_pat_call_method(payload, cname("message"), none_args, 0)
            none_args.free()
            if value_tag(m) == TAG_ENUM and value_enum_name(m) == "Ok" and value_tag(enum_payload(m, 0)) == TAG_STR:
                msg = value_str(enum_payload(m, 0))
            __c_pat_release(m)
        return CallResult(false, payload, name, msg)
