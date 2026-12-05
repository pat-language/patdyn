# names: value_tag value_payload value_str value_list_len value_list_slot value_dict_len value_dict_key_slot value_dict_val_slot value_class_name value_class_nfields value_class_field_name value_class_field_kind value_new_like value_set_field call_fn_addr fn_addr jbox junbox cast jobj_new jobj_set jobj_get dict_get_any as_jobj value_enum_name TAG_INT TAG_FLOAT TAG_BOOL TAG_STR TAG_NONE TAG_LIST TAG_CLASS TAG_DICT TAG_CHAR TAG_ENUM TAG_EXCEPTION
"""patdyn: walking values dynamically and calling functions by address (the unsafe core of pat frameworks).

pat compiles statically, so a framework (a web router, a CLI builder)
cannot see a handler's signature at runtime; instead it calls handlers
dynamically (the runtime's `pat_call_closure`) with boxed arguments,
and walks result boxes structurally. The box layouts are the runtime's,
read by word the way runtime/core/{value,str,list,dict}.pat read them:

- Obj: word 0 tag, word 1 refcount, word 2 payload (a pointer, or raw
  bits for the scalar tags).
- tags: int 0, float 1, bool 2, str 3, none 4, list 5, class 6, dict 7,
  char 8, set 9, enum 10, exception 11, function 12, tuple 16, type 17;
  fixed-width numerics 25..34 (int kinds hold bits in word 2, float
  kinds the rounded double).
- str box: word 2 is the NUL-terminated UTF-8 text, word 3 its length.
- list: word 2 -> ListData { items (Slot*), len, cap, kind (byte) };
  a slot is 8 bytes: a box pointer for kind 'b', raw bits otherwise.
- dict: word 2 -> DictData { keys, values, len, cap, index, index_cap,
  ..., kkind/vkind bytes at word 8 }.
- class instance: word 2 -> ClassData { class_name, field_names (a
  comma-separated C string), nfields, values (Slot*), kinds, desc }.
"""

# the runtime's box tags (runtime/c/internal.h)
TAG_INT = 0
TAG_FLOAT = 1
TAG_BOOL = 2
TAG_STR = 3
TAG_NONE = 4
TAG_LIST = 5
TAG_CLASS = 6
TAG_DICT = 7
TAG_CHAR = 8
TAG_ENUM = 10
TAG_EXCEPTION = 11

extern "C":
    fn __c_pat_call_closure(closure: int, args: ptr[int], nargs: int) -> int
    fn __c_pat_retain(v: int) -> int
    fn __c_pat_class_new(class_name: str, field_names: str, nfields: int, kinds: str) -> int
    fn __c_strlen(s: ptr[uint8]) -> int

def value_tag(addr: int) -> int:
    """A box's tag (the word 0 of the Obj at `addr`).

    addr: the box's address.
    returns: the tag.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        return o[0]

def value_payload(addr: int) -> int:
    """A box's payload word (word 2).

    addr: the box's address.
    returns: the payload (a pointer, or raw bits for scalars).
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        return o[2]

def value_str(addr: int) -> str:
    """A str box's text.

    addr: the box's address.
    returns: the string.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var text: ptr[uint8] = ptr_at(o[2])
        return text.to_str(o[3])

def c_str(s: ptr[uint8]) -> str:
    """A C string (NUL-terminated) as a pat str.

    s: the bytes.
    returns: the string.
    """
    unsafe:
        return s.to_str(__c_strlen(s))

def value_list_len(addr: int) -> int:
    """A list box's element count.

    addr: the box's address.
    returns: the length.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var ld: ptr[int] = ptr_at(o[2])
        return ld[1]

def value_list_kind(addr: int) -> char:
    """A list box's storage kind ('b' boxed, else raw scalar).

    addr: the box's address.
    returns: the kind byte.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var ld: ptr[uint8] = ptr_at(o[2] + 24)
        return char(int(ld[0]))

def value_list_slot(addr: int, i: int) -> int:
    """A list box's slot i (a box pointer for kind 'b', raw bits else).

    addr: the box's address.
    i: the index.
    returns: the slot's 64-bit word.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var ld: ptr[int] = ptr_at(o[2])
        var items: ptr[int] = ptr_at(ld[0])
        return items[i]

def value_dict_len(addr: int) -> int:
    """A dict box's entry count.

    addr: the box's address.
    returns: the length.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var dd: ptr[int] = ptr_at(o[2])
        return dd[2]

def value_dict_kkind(addr: int) -> char:
    """A dict box's key storage kind.

    addr: the box's address.
    returns: the kind byte.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var dd: ptr[uint8] = ptr_at(o[2] + 64)
        return char(int(dd[0]))

def value_dict_vkind(addr: int) -> char:
    """A dict box's value storage kind.

    addr: the box's address.
    returns: the kind byte.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var dd: ptr[uint8] = ptr_at(o[2] + 64)
        return char(int(dd[1]))

def value_dict_key_slot(addr: int, i: int) -> int:
    """A dict box's key slot i.

    addr: the box's address.
    i: the index.
    returns: the slot's word.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var dd: ptr[int] = ptr_at(o[2])
        var keys: ptr[int] = ptr_at(dd[0])
        return keys[i]

def value_dict_val_slot(addr: int, i: int) -> int:
    """A dict box's value slot i.

    addr: the box's address.
    i: the index.
    returns: the slot's word.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var dd: ptr[int] = ptr_at(o[2])
        var values: ptr[int] = ptr_at(dd[1])
        return values[i]

def value_class_field_slot(addr: int, i: int) -> int:
    """A class instance's field slot i.

    addr: the box's address.
    i: the field index.
    returns: the slot's word.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        var vals: ptr[int] = ptr_at(cd[3])
        return vals[i]

def slot_addr(items: ptr[int], i: int) -> int:
    """The address of slot i in a slot array (for reading raw bits).

    items: the array.
    i: the index.
    returns: the slot's address.
    """
    unsafe:
        return items.addr() + i * 8

def value_list_slot_addr(addr: int, i: int) -> int:
    """The address of a list box's slot i.

    addr: the box's address.
    i: the index.
    returns: the slot's address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var ld: ptr[int] = ptr_at(o[2])
        return slot_addr(ptr_at(ld[0]), i)

def value_dict_key_slot_addr(addr: int, i: int) -> int:
    """The address of a dict box's key slot i.

    addr: the box's address.
    i: the index.
    returns: the slot's address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var dd: ptr[int] = ptr_at(o[2])
        return slot_addr(ptr_at(dd[0]), i)

def value_dict_val_slot_addr(addr: int, i: int) -> int:
    """The address of a dict box's value slot i.

    addr: the box's address.
    i: the index.
    returns: the slot's address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var dd: ptr[int] = ptr_at(o[2])
        return slot_addr(ptr_at(dd[1]), i)

def value_class_field_slot_addr(addr: int, i: int) -> int:
    """The address of a class instance's field slot i.

    addr: the box's address.
    i: the field index.
    returns: the slot's address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        return slot_addr(ptr_at(cd[3]), i)

def value_class_name(addr: int) -> str:
    """A class instance box's class name.

    addr: the box's address.
    returns: the name.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        return c_str(ptr_at(cd[0]))

def value_class_nfields(addr: int) -> int:
    """A class instance box's field count.

    addr: the box's address.
    returns: the count.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        return cd[2]

def value_class_field_name(addr: int, i: int) -> str:
    """A class instance's field i's name (field_names is comma-separated).

    addr: the box's address.
    i: the field index.
    returns: the name.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        var names = c_str(ptr_at(cd[1])).split(",")
        return names[i]

def value_class_field_kind(addr: int, i: int) -> char:
    """A class instance's field i's storage kind ('i','f','o','c','b').

    addr: the box's address.
    i: the field index.
    returns: the kind byte.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        var kinds: ptr[uint8] = ptr_at(cd[4])
        return char(int(kinds[i]))

def value_new_like(proto: int) -> int:
    """A fresh instance of proto's class (fields zeroed), as a box address.

    proto: an instance of the model class.
    returns: the new instance's box address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(proto)
        var cd: ptr[int] = ptr_at(o[2])
        var name = c_str(ptr_at(cd[0]))
        var fields = c_str(ptr_at(cd[1]))
        var kinds = c_str(ptr_at(cd[4]))
        return __c_pat_class_new(name, fields, cd[2], kinds)

def value_set_field(inst: int, i: int, v: int):
    """Set field i of a class instance box to v (raw scalar fields get
    v's payload bits; boxed fields the box pointer).

    inst: the instance's box address.
    i: the field index.
    v: the value's box address.
    """
    unsafe:
        var o: ptr[int] = ptr_at(inst)
        var cd: ptr[int] = ptr_at(o[2])
        var vals: ptr[int] = ptr_at(cd[3])
        var kinds: ptr[uint8] = ptr_at(cd[4])
        if char(int(kinds[i])) == 'b':
            vals[i] = v
        else:
            vals[i] = value_payload(v)

def call_fn_addr(faddr: int, args: list[int]) -> int:
    """Call the closure at address `faddr` with boxed arguments (the
    runtime's pat_call_closure). The trampoline returns a Result: this
    unwraps it — (true, payload) on Ok, (false, error) on Err (a raise in
    the callee lands there).

    faddr: the function's box address.
    args: the arguments' box addresses.
    returns: the Ok payload's address, or the Err enum box (a raise in
        the callee lands there) — the caller checks the tag.
    """
    unsafe:
        var n = len(args)
        var argv: ptr[int] = alloc(n if n > 0 else 1)
        for i in range(n):
            argv[i] = args[i]
        var r = __c_pat_call_closure(faddr, argv, n)
        argv.free()
        if value_tag(r) == TAG_ENUM and value_enum_name(r) == "Ok":
            var ed: ptr[int] = ptr_at(value_payload(r))
            var pl: ptr[int] = ptr_at(ed[2])
            return pl[0]
        return r

def jobj_new() -> list[(str, int)]:
    """A new empty JSON object (a list of (key, JVal) pairs).

    returns: it.
    """
    return []

def jobj_set(o: var list[(str, int)], k: str, v: int):
    """Set a key in a JSON object (replaces).

    o: the object.
    k: the key.
    v: the value's address.
    """
    var i = 0
    while i < len(o):
        if o[i][0] == k:
            o[i] = (k, v)
            return
        i += 1
    o.append((k, v))

def jobj_get(o: list[(str, int)], k: str) -> Option[int]:
    """Get a key from a JSON object.

    o: the object.
    k: the key.
    returns: the value's address, or None.
    """
    for p in o:
        if p[0] == k:
            return Some(p[1])
    return None

def dict_get_any(obj: int, key: str) -> Option[int]:
    """Look up a string key in a dict box.

    obj: the dict's box address (a dict[str, int] of JVals).
    key: the key.
    returns: the value's address, or None.
    """
    unsafe:
        var a = obj
        var n = value_dict_len(a)
        var i = 0
        while i < n:
            if value_str(value_dict_key_slot(a, i)) == key:
                return Some(value_dict_val_slot(a, i))
            i += 1
        return None

def cast[T](a: int) -> T:
    """Reinterpret a box address as T (the box is already a T; used where
    the checker cannot see it, e.g. values read out of a dynamic dict).
    The box is borrowed: the value takes a reference of its own, and the
    caller still releases its own.

    a: the box address (borrowed).
    returns: the value as T.
    """
    unsafe:
        return __from_addr(__c_pat_retain(a))

def fn_addr[H](f: H) -> int:
    """A function value's box address (for dynamic calls).

    f: the function.
    returns: its box address.
    """
    unsafe:
        return __box(f)

def fn_name(addr: int) -> str:
    """A function value's name (its definition's, without the module):
    the runtime's ClosureData word 3; "" for a lambda.

    addr: the function value's box address.
    returns: the name.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        if cd[3] == 0:
            return ""
        var n = c_str(ptr_at(cd[3]))
        var dot = n.find(".")
        while dot >= 0:
            n = n.byte_slice(dot + 1, n.byte_len())
            dot = n.find(".")
        return n

def fn_param_names(addr: int) -> list[str]:
    """A top-level function value's parameter names, in order (the
    runtime's ClosureData: after the nargs kind bytes of `kinds`, word 7,
    a NUL and the names joined with commas); [] when it has none.

    addr: the function value's box address.
    returns: the names.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        var nargs = cd[6]
        if cd[7] == 0 or nargs == 0:
            return []
        var kinds: ptr[uint8] = ptr_at(cd[7])
        for i in range(nargs):
            if int(kinds[i]) == 0:
                return []
        if int(kinds[nargs]) != 0:
            return []
        var names = c_str(kinds.offset(nargs + 1))
        if names == "":
            return []
        return names.split(",")

def fn_param_constraints(addr: int) -> str:
    """A top-level function value's parameters' constraints (pat's
    `int[ge=1]`): the JSON array the runtime keeps after its parameter
    names, "" when none has any.

    addr: the function value's box address.
    returns: the JSON text.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        var nargs = cd[6]
        if cd[7] == 0 or nargs == 0:
            return ""
        var kinds: ptr[uint8] = ptr_at(cd[7])
        for i in range(nargs):
            if int(kinds[i]) == 0:
                return ""
        if int(kinds[nargs]) != 0:
            return ""
        var at = nargs + 1
        while int(kinds[at]) != 0:
            at += 1
        return c_str(kinds.offset(at + 1))

def fn_param_defaults(addr: int) -> str:
    """A top-level function value's parameters' literal defaults: the
    JSON array the runtime keeps after their constraints (`[value]` or
    `[]` per parameter), "" when none has one.

    addr: the function value's box address.
    returns: the JSON text.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var cd: ptr[int] = ptr_at(o[2])
        var nargs = cd[6]
        if cd[7] == 0 or nargs == 0:
            return ""
        var kinds: ptr[uint8] = ptr_at(cd[7])
        for i in range(nargs):
            if int(kinds[i]) == 0:
                return ""
        if int(kinds[nargs]) != 0:
            return ""
        # past the names, then past the constraints
        var at = nargs + 1
        for section in range(2):
            while int(kinds[at]) != 0:
                at += 1
            at += 1
        return c_str(kinds.offset(at))

def jbox[T](x: T) -> int:
    """Box a value; its address is the JSON-layer value (JVal).

    x: the value.
    returns: the box address.
    """
    unsafe:
        return __box(x)

def junbox[T](a: int) -> T:
    """The value at a box address. The box is borrowed: the value takes a
    reference of its own, and the caller still releases its own.

    a: the address (borrowed).
    returns: the value.
    """
    unsafe:
        return __from_addr(__c_pat_retain(a))

def value_enum_name(addr: int) -> str:
    """An enum box's variant name.

    addr: the box's address.
    returns: the variant name.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var ed: ptr[int] = ptr_at(o[2])
        return c_str(ptr_at(ed[1]))

def as_jobj(a: int) -> list[(str, int)]:
    """Reinterpret a box address as a JSON object (a list of pairs).

    a: the box address.
    returns: the pairs.
    """
    unsafe:
        return __from_addr(a)

def exception_name(addr: int) -> str:
    """An exception box's error type name (ExceptionData word 0).

    addr: the exception box's address.
    returns: the type name ("ValueError", ...).
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var x: ptr[int] = ptr_at(o[2])
        return c_str(ptr_at(x[0]))

def exception_message(addr: int) -> str:
    """An exception box's message (ExceptionData word 1, a C string).

    addr: the exception box's address.
    returns: the message.
    """
    unsafe:
        var o: ptr[int] = ptr_at(addr)
        var x: ptr[int] = ptr_at(o[2])
        return c_str(ptr_at(x[1]))
