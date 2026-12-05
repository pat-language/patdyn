# patdyn

The dynamic core shared by pat frameworks (patapi, patcli): static
types as values, pat values to and from JSON (std.json's `Json`) by
their type, and typed dynamic calls. pat compiles statically and has no
runtime reflection; a framework reads a handler's or a model's type with
pat's `type_desc(x)` (a compile-time description of the type and of the
classes and enums it reaches), then walks values by that type.

```
patdyn/
  pat.toml        [package] entry = "src/patdyn.pat"; [pat] commit pin
  src/types.pat   TType, ClassType (fields, literal defaults), EnumType,
                  TypeSet, parse_type_desc
  src/typed.pat   encode_box (a value to Json by its type), decode_json
                  (Json to a value, validated, errors with their path),
                  call_typed (a function value called with boxed values;
                  its result, or what it raised with its message),
                  release_box
  src/dyn.pat     the low-level bridge: box tags, slot readers,
                  jbox/junbox/cast, fn_addr
  src/parse.pat   parse_int / parse_float / parse_bool, lower_ascii
  tests/          its own project depending on ../src
```

```toml
[dependencies]
patdyn = { github = "pat-language/patdyn", tag = "v0.1.0" }
```

```pat
from patdyn.types import parse_type_desc
from patdyn.typed import FieldError, decode_json, encode_box, call_typed, release_box
from std.json import JsonFloat, JsonStr, json_loads, json_dumps
from patdyn.dyn import fn_addr

def scale(s: Shape, k: float) -> Shape: ...

var ts = parse_type_desc(type_desc(scale))     # fn(Shape, float) -> Shape, Shape's fields...
var errs: list[FieldError] = []
var s = decode_json(json_loads(body), ts.root.args[0], ts, [JsonStr("body")], errs)
var k = decode_json(JsonFloat(2.0), ts.root.args[1], ts, [], errs)
var r = call_typed(fn_addr(scale), [s, k])
print(json_dumps(encode_box(r.value, ts.root.args[2], ts)))
release_box(r.value)
release_box(s)
release_box(k)
```

## References

A value crosses as a box address (an `int`). `decode_json` returns a new
reference; `call_typed` borrows its arguments and returns a new reference
to its result (or to what it raised); `release_box` lets a reference go.
Containers built here retain what they hold, as the runtime's do, so a
request served through patapi leaves no box behind (patapi's
tools/leak_check.sh measures it).

## Names given to the runtime

The runtime caches class and variant lookups by the address of their
name strings. Every name patdyn hands it comes from one C string per
name, made once and kept for the program's life, so a cached address
always names the same class.

## Layouts

The boxes' layouts are the runtime's (runtime/c/internal.h), read by
word as runtime/core/{value,str,list,dict}.pat read them: Obj = tag,
refcount, payload; tags int 0, float 1, bool 2, str 3, none 4, list 5,
class 6, dict 7, char 8, set 9, enum 10, exception 11, function 12,
tuple 16; a str box's word 2 is its text and word 3 its byte length;
ListData items/len/cap/kind; ClassData name/field_names/nfields/values/
kinds; EnumData enum/variant/payload/npayload; an enum's payload slots
are boxes. A class or a container stores each value at its type's
storage kind ('i', 'f', 'o', 'c' raw, 'b' a box).

Compiled modes only (`pat run`, `patc`): the interpreter keeps its own
values and does not resolve these externs, the same boundary as std.gpu.

## License

Licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or
  <http://www.apache.org/licenses/LICENSE-2.0>)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or
  <http://opensource.org/licenses/MIT>)

at your option.

### Contribution

Unless you explicitly state otherwise, any contribution intentionally
submitted for inclusion in the work by you, as defined in the Apache-2.0
license, shall be dual licensed as above, without any additional terms or
conditions.
