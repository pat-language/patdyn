# names: TType TypeSet ClassType EnumType parse_type_desc parse_type
"""Static types as values: `parse_type_desc` reads the text pat's
`type_desc(x)` writes (the type on the first line, then one line per
class or enum it reaches) into a `TypeSet` a framework walks — to check
a JSON body against a model, to build the model's instance, to write an
OpenAPI schema, to line a handler's parameters up with a route's.
"""

@clone
class TType:
    """A type.

    kind: "int", "float", "bool", "str", "char", "none", "num" (a
        fixed-width number: `name` says which), "list", "set", "dict",
        "option", "result", "tuple", "fn" (args: the parameters, then the
        result), "class", "enum", or "other" (anything else: `name` has
        its spelling).
    name: a class's or an enum's name (with its type arguments when
        generic: `Pair[int, str]`), a fixed-width number's, or the
        spelling of an "other".
    args: the type arguments: a list's element, a dict's key and value,
        an option's value, a result's two, a tuple's items, a function's
        parameters then result.
    """
    kind: str
    name: str
    args: list[TType]

    def spell(self) -> str:
        """The type as pat spells it.

        returns: the text.
        """
        if self.kind == "list" or self.kind == "set":
            return self.kind + "[" + self.args[0].spell() + "]"
        if self.kind == "class" or self.kind == "enum" or self.kind == "num" or self.kind == "other":
            return self.name
        match self.kind:
            case "dict":
                return "dict[" + self.args[0].spell() + ", " + self.args[1].spell() + "]"
            case "option":
                return "Option[" + self.args[0].spell() + "]"
            case "result":
                return "Result[" + self.args[0].spell() + ", " + self.args[1].spell() + "]"
            case "tuple":
                var parts: list[str] = []
                for a in self.args:
                    parts.append(a.spell())
                return "(" + ", ".join(parts) + ")"
            case "fn":
                var parts: list[str] = []
                for i in range(len(self.args) - 1):
                    parts.append(self.args[i].spell())
                return "fn(" + ", ".join(parts) + ") -> " + self.args[len(self.args) - 1].spell()
            case _:
                return self.kind

    def storage(self) -> char:
        """How a container or a class stores a value of this type: 'i'
        int, 'f' float, 'o' bool, 'c' char, a fixed-width number's tag,
        'b' a box (the runtime's kinds).

        returns: the kind.
        """
        match self.kind:
            case "int":
                return 'i'
            case "float":
                return 'f'
            case "bool":
                return 'o'
            case "char":
                return 'c'
            case _:
                return 'b'

@clone
class ClassType:
    """A class: its name and its fields in order.

    name: the name (with its type arguments when generic).
    fields: (name, type) per field.
    defaults: the fields with a literal default, by name: the default as
        JSON text (`[]`, `0`, `"x"`, `null`; a unit enum variant as its
        name in quotes).
    constraints: the fields with constraints (pat's `int[ge=0]`), by
        name: a JSON object's text (`{"ge":0}`).
    meta: the class's `@schema(...)` settings, a JSON object's text
        ("" for none).
    """
    name: str
    fields: list[(str, TType)]
    defaults: dict[str, str] = {}
    constraints: dict[str, str] = {}
    meta: str = ""

@clone
class EnumType:
    """An enum: its name and its variants in order.

    name: the name (with its type arguments when generic).
    variants: (name, payload types) per variant.
    meta: the enum's `@schema(...)` settings, a JSON object's text ("" for
        none): `union`, `discriminator`.
    """
    name: str
    variants: list[(str, list[TType])]
    meta: str = ""

@clone
class TypeSet:
    """A type with the classes and enums it reaches.

    root: the type.
    classes: the classes, by name.
    enums: the enums, by name.
    """
    root: TType
    classes: dict[str, ClassType]
    enums: dict[str, EnumType]

    def class_of(self, t: TType) -> Option[ClassType]:
        """The class a "class" type names.

        t: the type.
        returns: its definition, or none.
        """
        if t.kind != "class":
            return None
        return self.classes.get(t.name)

    def enum_of(self, t: TType) -> Option[EnumType]:
        """The enum an "enum" type names.

        t: the type.
        returns: its definition, or none.
        """
        if t.kind != "enum":
            return None
        return self.enums.get(t.name)

NUMS = ["int8", "int16", "int32", "int64", "uint8", "uint16", "uint32", "uint64", "float16", "bfloat16", "float32", "float64"]

class TypeReader:
    """A reader of one type's spelling.

    text: the spelling.
    pos: the cursor (a byte offset; spellings are ASCII but for names).
    classes: the class names declared by the description.
    enums: the enum names declared by the description.
    """
    text: str
    pos: int
    classes: list[str]
    enums: list[str]

    def skip(var self):
        """Skip spaces."""
        while self.pos < self.text.byte_len() and self.text.byte(self.pos) == uint8(32):
            self.pos += 1

    def at(self, s: str) -> bool:
        """Whether the text continues with s.

        s: the text.
        returns: it.
        """
        return self.text.byte_slice(self.pos, self.pos + s.byte_len()) == s

    def eat(var self, s: str) throws ValueError:
        """Consume s or fail.

        s: the text.
        throws ValueError: not there.
        """
        self.skip()
        if not self.at(s):
            raise ValueError(f"type description: expected `{s}` at {self.pos} in `{self.text}`")
        self.pos += s.byte_len()

    def name(var self) -> str:
        """A name (letters, digits, '_' and '.').

        returns: it.
        """
        self.skip()
        var start = self.pos
        while self.pos < self.text.byte_len():
            var b = int(self.text.byte(self.pos))
            var ok = (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95 or b == 46 or b >= 128
            if not ok:
                break
            self.pos += 1
        return self.text.byte_slice(start, self.pos)

    def args(var self) -> list[TType] throws ValueError:
        """Bracketed type arguments, when there are some.

        returns: them.
        throws ValueError: bad spelling.
        """
        var out: list[TType] = []
        self.skip()
        if not self.at("["):
            return out
        self.pos += 1
        while true:
            out.append(self.ty())
            self.skip()
            if self.at(","):
                self.pos += 1
                continue
            self.eat("]")
            break
        return out

    def ty(var self) -> TType throws ValueError:
        """One type.

        returns: it.
        throws ValueError: bad spelling.
        """
        self.skip()
        if self.at("("):
            self.pos += 1
            var items: list[TType] = []
            self.skip()
            if not self.at(")"):
                while true:
                    items.append(self.ty())
                    self.skip()
                    if self.at(","):
                        self.pos += 1
                        continue
                    break
            self.eat(")")
            return TType("tuple", "", items)
        if self.at("fn("):
            self.pos += 3
            var ps: list[TType] = []
            self.skip()
            if not self.at(")"):
                while true:
                    ps.append(self.ty())
                    self.skip()
                    if self.at(","):
                        self.pos += 1
                        continue
                    break
            self.eat(")")
            self.skip()
            if self.at("throws"):
                # the error types are not part of the shape
                while self.pos < self.text.byte_len() and not self.at("->"):
                    self.pos += 1
            self.eat("->")
            ps.append(self.ty())
            return TType("fn", "", ps)
        var start = self.pos
        var n = self.name()
        var a = self.args()
        if ["int", "float", "bool", "str", "char", "none"].contains(n):
            return TType(n, "", [])
        if n == "list" or n == "set" or n == "dict":
            return TType(n, "", a)
        var full = self.text.byte_slice(start, self.pos)
        # a class or enum of the program's own named Option or Result
        # (`class Result:`) is that one, not the builtin
        if (n == "Option" or n == "Result") and not self.classes.contains(full) and not self.enums.contains(full):
            if n == "Option":
                return TType("option", "", a)
            return TType("result", "", a)
        if NUMS.contains(n):
            return TType("num", n, [])
        if n == "Iterator" and not self.classes.contains(full) and not self.enums.contains(full):
            # a generator's result (pat's `-> Iterator[T]`)
            return TType("iterator", "", a)
        if self.classes.contains(full):
            return TType("class", full, a)
        if self.enums.contains(full):
            return TType("enum", full, a)
        return TType("other", full, a)

def parse_type(text: str, classes: list[str], enums: list[str]) -> TType throws ValueError:
    """One type's spelling as a TType.

    text: the spelling.
    classes: the names that are classes.
    enums: the names that are enums.
    returns: the type.
    throws ValueError: bad spelling.
    """
    var r = TypeReader(text, 0, classes.clone(), enums.clone())
    var t = r.ty()
    r.skip()
    if r.pos < text.byte_len():
        raise ValueError(f"type description: trailing text in `{text}`")
    return t

def head_colon(l: str) -> int:
    """Where a definition line's head ends: its first colon past the
    class's settings (`class F @{"extra":"forbid"}: ...`).

    l: the line.
    returns: the colon's offset, -1 for none.
    """
    var at = l.find(" @{")
    var colon = l.find(":")
    if at >= 0 and at < colon:
        return l.find_from(":", object_end(l, at + 2))
    return colon

def class_head(l: str, colon: int) -> (str, str):
    """A class line's name and settings.

    l: the line (`class Name @{...}: ...`).
    colon: where its head ends.
    returns: (the name, the settings' JSON text or "").
    """
    var head = l.byte_slice(6, colon)
    var at = head.find(" @{")
    if at < 0:
        return (head, "")
    return (head.byte_slice(0, at), head.byte_slice(at + 2, head.byte_len()))

def enum_head(l: str, colon: int) -> (str, str):
    """An enum line's name and settings.

    l: the line (`enum Name @{...}: ...`).
    colon: where its head ends.
    returns: (the name, the settings' JSON text or "").
    """
    var head = l.byte_slice(5, colon)
    var at = head.find(" @{")
    if at < 0:
        return (head, "")
    return (head.byte_slice(0, at), head.byte_slice(at + 2, head.byte_len()))

def object_end(s: str, start: int) -> int:
    """Where a JSON object that starts at a byte offset ends (past its
    closing brace; strings skipped).

    s: the text.
    start: the offset of its `{`.
    returns: the offset after its `}`.
    """
    var depth = 0
    var quoted = false
    var i = start
    var n = s.byte_len()
    while i < n:
        var b = int(s.byte(i))
        i += 1
        if quoted:
            if b == 92:
                i += 1
            elif b == 34:
                quoted = false
            continue
        if b == 34:
            quoted = true
        elif b == 123:
            depth += 1
        elif b == 125:
            depth -= 1
            if depth == 0:
                return i
    return n

def split_top(s: str) -> list[str]:
    """Split on the commas outside brackets, parentheses, braces and
    strings.

    s: the text.
    returns: the parts, trimmed.
    """
    var out: list[str] = []
    var depth = 0
    var start = 0
    var quoted = false
    var n = s.byte_len()
    var i = 0
    while i < n:
        var b = int(s.byte(i))
        i += 1
        if quoted:
            if b == 92:
                i += 1
            elif b == 34:
                quoted = false
            continue
        if b == 34:
            quoted = true
        elif b == 91 or b == 40 or b == 123:
            depth += 1
        elif b == 93 or b == 41 or b == 125:
            depth -= 1
        elif b == 44 and depth == 0:
            out.append(s.byte_slice(start, i - 1).trim())
            start = i
    var last = s.byte_slice(start, n).trim()
    if last != "":
        out.append(last)
    return out

def parse_type_desc(text: str) -> TypeSet throws ValueError:
    """Read a `type_desc(x)` text.

    text: the text.
    returns: the type with its classes and enums.
    throws ValueError: the text is not a type description.
    """
    var lines = text.split("\n")
    var cnames: list[str] = []
    var enames: list[str] = []
    for i in range(1, len(lines)):
        var l = lines[i]
        var colon = head_colon(l)
        if l.starts_with("class ") and colon > 0:
            cnames.append(class_head(l, colon)[0])
        elif l.starts_with("enum ") and colon > 0:
            enames.append(enum_head(l, colon)[0])
    var classes: dict[str, ClassType] = {}
    var enums: dict[str, EnumType] = {}
    for i in range(1, len(lines)):
        var l = lines[i]
        var colon = head_colon(l)
        if colon < 0:
            continue
        var body = l.byte_slice(colon + 1, l.byte_len())
        if l.starts_with("class "):
            var head = class_head(l, colon)
            var name = head[0]
            var fields: list[(str, TType)] = []
            var defaults: dict[str, str] = {}
            var constraints: dict[str, str] = {}
            for part in split_top(body):
                var c = part.find(":")
                if c < 0:
                    raise ValueError(f"type description: bad field `{part}`")
                var fname = part.byte_slice(0, c).trim()
                var rest = part.byte_slice(c + 1, part.byte_len())
                # ` @{...}` after the type: the field's constraints (cut
                # first: a pattern may hold ` = `)
                var at = rest.find(" @{")
                if at >= 0:
                    var end = object_end(rest, at + 2)
                    constraints[fname] = rest.byte_slice(at + 2, end)
                    rest = rest.byte_slice(0, at) + rest.byte_slice(end, rest.byte_len())
                var eq = rest.find(" = ")
                if eq >= 0:
                    var dflt = rest.byte_slice(eq + 3, rest.byte_len()).trim()
                    rest = rest.byte_slice(0, eq)
                    if dflt != "?":
                        defaults[fname] = dflt
                fields.append((fname, parse_type(rest, cnames, enames)))
            classes[name] = ClassType(name, fields, defaults, constraints, head[1])
        elif l.starts_with("enum "):
            var ehead = enum_head(l, colon)
            var name = ehead[0]
            var variants: list[(str, list[TType])] = []
            for part in split_top(body):
                var p = part.find("(")
                if p < 0:
                    variants.append((part, []))
                else:
                    var payload: list[TType] = []
                    for x in split_top(part.byte_slice(p + 1, part.byte_len() - 1)):
                        payload.append(parse_type(x, cnames, enames))
                    variants.append((part.byte_slice(0, p), payload))
            enums[name] = EnumType(name, variants, ehead[1])
    var root = parse_type(lines[0], cnames, enames)
    return TypeSet(root, classes, enums)
