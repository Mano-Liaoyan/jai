// Small JSON module (RFC 8259): a tagged-union value tree, a strict parser with
// line:column errors, a pretty/compact writer and path-lookup helpers.
// See docs/design.md §8.
//
// Memory strategy
// ---------------
// Every node, child array and string of a tree is allocated from
// context.allocator *at the time it is created* (json_parse, json_new_*,
// json_set, json_append). Two ways to free a tree:
//
//   1. Heap: call json_free(root). It frees the whole tree recursively.
//   2. Arena (what the FHIR importer/exporter do): build or parse the tree
//      with a Json_Arena pushed, then release the arena in one go and never
//      call json_free:
//
//          arena: Json_Arena;
//          defer json_arena_release(*arena);
//          root: *Json_Value;
//          {
//              push_allocator(json_arena_allocator(*arena));
//              root, ok, err = json_parse(text);
//          }
//          ... read root (lookups do not allocate) ...
//
//      Anything that must outlive the arena (e.g. strings copied into a Case)
//      has to be copied with the arena *not* pushed.
//
// Json_Error.message lives in temporary storage (valid until the next
// reset_temporary_storage), so it survives an arena release.
//
// Object keys keep their insertion order; the writer emits them in that
// order, so output is stable. Lookups return the last member with a key
// (like JavaScript's JSON.parse) when a document has duplicate keys.

#import "String";

Json_Type :: enum u8 { NULL; BOOL; NUMBER; STRING; ARRAY; OBJECT; }

Json_Member :: struct {
    key:   string;
    value: *Json_Value;
}

Json_Value :: struct {
    type: Json_Type;
    union {
        boolean: bool;
        number:  float64;
        str:     string;
        array:   [..] *Json_Value;
        object:  [..] Json_Member;
    }
}

Json_Error :: struct {
    line:    int;      // 1-based
    column:  int;      // 1-based, in code points (UTF-8 continuation bytes don't count)
    offset:  int;      // 0-based byte offset into the input
    message: string;   // bare description, without the position; temporary storage
}

JSON_MAX_DEPTH :: 128;   // deeper documents fail cleanly instead of overflowing the stack (~2 KB per level in debug builds; FHIR needs ~10)

// "line 3, column 7: expected ':' after an object key" (temporary storage).
json_error_string :: (e: Json_Error) -> string {
    return tprint("line %, column %: %", e.line, e.column, e.message);
}

// Parses a whole document. On failure root is null, ok is false and nothing
// is leaked. A leading UTF-8 byte-order mark is skipped.
json_parse :: (text: string) -> root: *Json_Value, ok: bool, error: Json_Error {
    p: Json_Parser;
    p.text = text;
    if begins_with(text, "\xEF\xBB\xBF") p.pos = 3;

    skip_whitespace(*p);
    root := parse_value(*p);
    if root {
        skip_whitespace(*p);
        if p.pos < p.text.count {
            fail(*p, tprint("unexpected %1 after the end of the document", describe_char(*p)));
            json_free(root);
            root = null;
        }
    }
    if !root {
        e := position_of(text, p.error_pos);
        e.message = p.error_message;
        return null, false, e;
    }
    return root, true, .{};
}

// Frees a tree built with the heap (see the memory strategy above). Null-safe.
json_free :: (v: *Json_Value) {
    if !v return;
    if v.type == {
        case .STRING;
            free_if_owned(v.str);
        case .ARRAY;
            for v.array json_free(it);
            array_reset(*v.array);
        case .OBJECT;
            for v.object {
                free_if_owned(it.key);
                json_free(it.value);
            }
            array_reset(*v.object);
    }
    free(v);
}

// ---- Arena ----

Json_Arena :: struct {
    pool:        Pool_Module.Pool;
    initialized: bool;
}

// Returns an allocator that allocates from the arena. Push it with push_allocator.
json_arena_allocator :: (a: *Json_Arena) -> Allocator {
    if !a.initialized {
        Pool_Module.set_allocators(*a.pool);   // blocks come from the current context.allocator
        a.initialized = true;
    }
    return .{Pool_Module.pool_allocator_proc, *a.pool};
}

// Frees everything allocated from the arena. The arena can be reused afterwards.
json_arena_release :: (a: *Json_Arena) {
    if a.initialized Pool_Module.release(*a.pool);
    a.* = .{};
}

// ---- Building ----

json_new_null   :: () -> *Json_Value { v := New(Json_Value); v.type = .NULL; return v; }
json_new_bool   :: (b: bool) -> *Json_Value { v := New(Json_Value); v.type = .BOOL; v.boolean = b; return v; }
json_new_number :: (n: float64) -> *Json_Value { v := New(Json_Value); v.type = .NUMBER; v.number = n; return v; }
json_new_string :: (s: string) -> *Json_Value {   // copies s
    v := New(Json_Value);
    v.type = .STRING;
    v.str  = copy_string(s);
    return v;
}
json_new_array  :: () -> *Json_Value { v := New(Json_Value); v.type = .ARRAY;  return v; }
json_new_object :: () -> *Json_Value { v := New(Json_Value); v.type = .OBJECT; return v; }

// Appends a member (the key is copied) and returns value. If the key already
// exists its value is freed with json_free and replaced in place, keeping the
// original position. Does nothing (and returns null) when obj is not an object.
json_set :: (obj: *Json_Value, key: string, value: *Json_Value) -> *Json_Value {
    if !obj || obj.type != .OBJECT return null;
    for * obj.object {
        if it.key != key continue;
        json_free(it.value);
        it.value = value;
        return value;
    }
    member: Json_Member;
    member.key   = copy_string(key);
    member.value = value;
    array_add(*obj.object, member);
    return value;
}

// Appends to an array and returns value. Returns null when arr is not an array.
json_append :: (arr: *Json_Value, value: *Json_Value) -> *Json_Value {
    if !arr || arr.type != .ARRAY return null;
    array_add(*arr.array, value);
    return value;
}

// Shortest decimal that reads back as the same float32 (so 0.3 is written as
// 0.3, not 0.30000001192092896), widened to float64 for the tree.
json_number_from_float32 :: (f: float32) -> float64 {
    if !is_finite_64(f) return f;
    for digits: 6..9 {
        text := tprint("%", FormatFloat.{value = cast(float64) f, mode = .SHORTEST, trailing_width = digits});
        back, ok := string_to_float64(text);
        if ok && cast(float32) back == f return back;
    }
    return f;
}

// ---- Lookup ----

// Path lookup: json_get(root, "entry", 0, "resource", "id"). Strings index
// objects, integers index arrays. Returns null as soon as a step does not
// match (missing key, index out of range, wrong type, null root).
json_get :: (v: *Json_Value, path: .. Any) -> *Json_Value {
    cur := v;
    for step: path {
        if !cur return null;
        info := step.type;
        if info.type == .STRING {
            cur = json_object_get(cur, (cast(*string) step.value_pointer).*);
        } else if info.type == .INTEGER {
            index, ok := any_to_int(step);
            if !ok return null;
            cur = json_array_at(cur, index);
        } else {
            return null;
        }
    }
    return cur;
}

json_object_get :: (obj: *Json_Value, key: string) -> *Json_Value {
    if !obj || obj.type != .OBJECT return null;
    for < obj.object  if it.key == key  return it.value;
    return null;
}

json_array_at :: (arr: *Json_Value, index: int) -> *Json_Value {
    if !arr || arr.type != .ARRAY return null;
    if index < 0 || index >= arr.array.count return null;
    return arr.array[index];
}

// 0 for anything that is not an array.
json_array_count :: (arr: *Json_Value) -> int {
    if !arr || arr.type != .ARRAY return 0;
    return arr.array.count;
}

// The string at path; ok is false if it is missing or not a string.
json_get_string :: (v: *Json_Value, path: .. Any) -> string, ok: bool {
    target := json_get(v, ..path);
    if !target || target.type != .STRING return "", false;
    return target.str, true;
}

// The number at path; ok is false if it is missing or not a number.
json_get_number :: (v: *Json_Value, path: .. Any) -> float64, ok: bool {
    target := json_get(v, ..path);
    if !target || target.type != .NUMBER return 0, false;
    return target.number, true;
}

// ---- Writing ----

// Serializes v. Pretty output uses 2-space indentation, one member or element
// per line, and "key": value; compact output has no whitespace at all. Keys
// are written in insertion order. NaN and infinities become null. The result
// is allocated with context.allocator and has no trailing newline.
json_write :: (v: *Json_Value, pretty := true) -> string {
    builder: String_Builder;
    write_value(*builder, v, 0, pretty);
    return builder_to_string(*builder);
}

// The text the writer uses for a number: an integer when the value is integral
// and small enough, otherwise the shortest of %.15g/%.16g/%.17g that reads back
// exactly. Temporary storage.
json_number_text :: (n: float64) -> string {
    if !is_finite_64(n) return "null";
    if n == 0 return "0";   // also turns -0 into 0
    if n == floor(n) && abs(n) < 1000000000000000.0  return tprint("%", cast(s64) n);
    for digits: 15..17 {
        text := tprint("%", FormatFloat.{value = n, mode = .SHORTEST, trailing_width = digits});
        back, ok := string_to_float64(text);
        if ok && back == n return text;
    }
    return tprint("%", FormatFloat.{value = n, mode = .SHORTEST, trailing_width = 17});
}

#scope_file

Pool_Module :: #import "Pool";

Json_Parser :: struct {
    text:          string;
    pos:           int;
    depth:         int;
    failed:        bool;
    error_pos:     int;
    error_message: string;
}

fail :: (p: *Json_Parser, message: string) {
    fail_at(p, p.pos, message);
}

fail_at :: (p: *Json_Parser, pos: int, message: string) {
    if p.failed return;   // keep the first (innermost) error
    p.failed        = true;
    p.error_pos     = pos;
    p.error_message = message;
}

// "unexpected character 'x', expected ...". Kept out of the recursive procs so their
// stack frames stay small.
fail_unexpected :: (p: *Json_Parser, expected: string) {
    fail(p, tprint("unexpected %, %", describe_char(p), expected));
}

at_end :: inline (p: *Json_Parser) -> bool { return p.pos >= p.text.count; }
peek   :: inline (p: *Json_Parser) -> u8 { return p.text[p.pos]; }

describe_char :: (p: *Json_Parser) -> string {
    if at_end(p) return "end of input";
    c := peek(p);
    if c >= 0x20 && c < 0x7f return tprint("character '%'", string.{1, *p.text[p.pos]});
    return tprint("byte 0x%", formatInt(c, base = 16, minimum_digits = 2));
}

skip_whitespace :: (p: *Json_Parser) {
    while !at_end(p) {
        c := peek(p);
        if c != #char " " && c != #char "\t" && c != #char "\n" && c != #char "\r" break;
        p.pos += 1;
    }
}

parse_value :: (p: *Json_Parser) -> *Json_Value {
    if at_end(p) {
        fail(p, "unexpected end of input, expected a value");
        return null;
    }
    c := peek(p);
    if c == {
        case #char "{"; return parse_object(p);
        case #char "["; return parse_array(p);
        case #char "\"";
            s, ok := parse_string(p);
            if !ok return null;
            v := New(Json_Value);
            v.type = .STRING;
            v.str  = s;
            return v;
        case #char "t"; if expect_word(p, "true")  return json_new_bool(true);
                        return null;
        case #char "f"; if expect_word(p, "false") return json_new_bool(false);
                        return null;
        case #char "n"; if expect_word(p, "null")  return json_new_null();
                        return null;
    }
    if c == #char "-" || (c >= #char "0" && c <= #char "9") return parse_number(p);
    fail_unexpected(p, "expected a value");
    return null;
}

expect_word :: (p: *Json_Parser, word: string) -> bool {
    start := p.pos;
    for 0..word.count - 1 {
        if p.pos >= p.text.count {
            fail(p, tprint("unexpected end of input inside '%'", word));
            return false;
        }
        if p.text[p.pos] != word[it] {
            fail_at(p, start, "invalid literal (expected a value)");
            return false;
        }
        p.pos += 1;
    }
    return true;
}

enter :: (p: *Json_Parser) -> bool {
    p.depth += 1;
    if p.depth > JSON_MAX_DEPTH {
        fail(p, tprint("nesting deeper than % levels", JSON_MAX_DEPTH));
        return false;
    }
    return true;
}

parse_array :: (p: *Json_Parser) -> *Json_Value {
    if !enter(p) return null;
    p.pos += 1;   // '['
    arr := json_new_array();
    skip_whitespace(p);
    if !at_end(p) && peek(p) == #char "]" {
        p.pos += 1;
        p.depth -= 1;
        return arr;
    }
    while true {
        skip_whitespace(p);
        if !at_end(p) && peek(p) == #char "]" {
            fail(p, "trailing comma in array");
            break;
        }
        element := parse_value(p);
        if !element break;
        array_add(*arr.array, element);

        skip_whitespace(p);
        if at_end(p) {
            fail(p, "unexpected end of input, expected ',' or ']'");
            break;
        }
        c := peek(p);
        p.pos += 1;
        if c == #char "]" {
            p.depth -= 1;
            return arr;
        }
        if c != #char "," {
            p.pos -= 1;
            fail_unexpected(p, "expected ',' or ']'");
            break;
        }
    }
    json_free(arr);
    return null;
}

parse_object :: (p: *Json_Parser) -> *Json_Value {
    if !enter(p) return null;
    p.pos += 1;   // '{'
    obj := json_new_object();
    skip_whitespace(p);
    if !at_end(p) && peek(p) == #char "}" {
        p.pos += 1;
        p.depth -= 1;
        return obj;
    }
    while true {
        skip_whitespace(p);
        if at_end(p) {
            fail(p, "unexpected end of input, expected an object key");
            break;
        }
        if peek(p) != #char "\"" {
            if peek(p) == #char "}" fail(p, "trailing comma in object");
            else                    fail_unexpected(p, "expected a string key");
            break;
        }
        key, key_ok := parse_string(p);
        if !key_ok break;

        skip_whitespace(p);
        if at_end(p) || peek(p) != #char ":" {
            if at_end(p) fail(p, "unexpected end of input, expected ':'");
            else         fail_unexpected(p, "expected ':' after an object key");
            free_if_owned(key);
            break;
        }
        p.pos += 1;
        skip_whitespace(p);
        value := parse_value(p);
        if !value {
            free_if_owned(key);
            break;
        }
        array_add(*obj.object, .{key, value});

        skip_whitespace(p);
        if at_end(p) {
            fail(p, "unexpected end of input, expected ',' or '}'");
            break;
        }
        c := peek(p);
        p.pos += 1;
        if c == #char "}" {
            p.depth -= 1;
            return obj;
        }
        if c != #char "," {
            p.pos -= 1;
            fail_unexpected(p, "expected ',' or '}'");
            break;
        }
    }
    json_free(obj);
    return null;
}

// p.pos is at the opening quote. Returns a string allocated with
// context.allocator ("" literal for the empty string).
parse_string :: (p: *Json_Parser) -> string, bool {
    p.pos += 1;
    builder: String_Builder;
    builder.allocator = temp;
    while true {
        if at_end(p) {
            fail_at(p, p.pos, "unterminated string");
            return "", false;
        }
        c := peek(p);
        if c == #char "\"" {
            p.pos += 1;
            break;
        }
        if c < 0x20 {
            fail(p, "control character in string (must be escaped)");
            return "", false;
        }
        if c != #char "\\" {
            // Copy a run of plain bytes (UTF-8 passes through untouched).
            run_start := p.pos;
            while !at_end(p) {
                d := peek(p);
                if d == #char "\"" || d == #char "\\" || d < 0x20 break;
                p.pos += 1;
            }
            append(*builder, string.{p.pos - run_start, p.text.data + run_start});
            continue;
        }

        escape_pos := p.pos;
        p.pos += 1;
        if at_end(p) {
            fail(p, "unterminated string");
            return "", false;
        }
        e := peek(p);
        p.pos += 1;
        if e == {
            case #char "\""; append(*builder, #char "\"");
            case #char "\\"; append(*builder, #char "\\");
            case #char "/";  append(*builder, #char "/");
            case #char "b";  append(*builder, 0x08);
            case #char "f";  append(*builder, 0x0c);
            case #char "n";  append(*builder, #char "\n");
            case #char "r";  append(*builder, #char "\r");
            case #char "t";  append(*builder, #char "\t");
            case #char "u";
                code, ok := parse_hex4(p, escape_pos);
                if !ok return "", false;
                if code >= 0xDC00 && code <= 0xDFFF {
                    fail_at(p, escape_pos, "unpaired low surrogate in \\u escape");
                    return "", false;
                }
                if code >= 0xD800 && code <= 0xDBFF {
                    low_pos := p.pos;
                    if p.pos + 1 >= p.text.count || p.text[p.pos] != #char "\\" || p.text[p.pos + 1] != #char "u" {
                        fail_at(p, escape_pos, "high surrogate not followed by a \\u low surrogate");
                        return "", false;
                    }
                    p.pos += 2;
                    low, low_ok := parse_hex4(p, low_pos);
                    if !low_ok return "", false;
                    if low < 0xDC00 || low > 0xDFFF {
                        fail_at(p, low_pos, "invalid low surrogate in \\u escape");
                        return "", false;
                    }
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
                }
                append_utf8(*builder, code);
            case;
                p.pos -= 1;
                fail_at(p, escape_pos, tprint("invalid escape '\\%'", describe_char(p)));
                return "", false;
        }
    }
    return builder_to_string(*builder), true;   // context.allocator
}

parse_hex4 :: (p: *Json_Parser, escape_pos: int) -> u32, bool {
    result: u32;
    for 0..3 {
        if at_end(p) {
            fail(p, "unexpected end of input in \\u escape");
            return 0, false;
        }
        c := peek(p);
        digit: u32;
        if      c >= #char "0" && c <= #char "9" digit = c - #char "0";
        else if c >= #char "a" && c <= #char "f" digit = c - #char "a" + 10;
        else if c >= #char "A" && c <= #char "F" digit = c - #char "A" + 10;
        else {
            fail_at(p, escape_pos, "\\u escape needs 4 hex digits");
            return 0, false;
        }
        result = (result << 4) | digit;
        p.pos += 1;
    }
    return result, true;
}

append_utf8 :: (builder: *String_Builder, code: u32) {
    if code < 0x80 {
        append(builder, cast(u8) code);
    } else if code < 0x800 {
        append(builder, cast(u8) (0xC0 | (code >> 6)));
        append(builder, cast(u8) (0x80 | (code & 0x3F)));
    } else if code < 0x10000 {
        append(builder, cast(u8) (0xE0 | (code >> 12)));
        append(builder, cast(u8) (0x80 | ((code >> 6) & 0x3F)));
        append(builder, cast(u8) (0x80 | (code & 0x3F)));
    } else {
        append(builder, cast(u8) (0xF0 | (code >> 18)));
        append(builder, cast(u8) (0x80 | ((code >> 12) & 0x3F)));
        append(builder, cast(u8) (0x80 | ((code >> 6) & 0x3F)));
        append(builder, cast(u8) (0x80 | (code & 0x3F)));
    }
}

// Validates the RFC 8259 number grammar, then converts the exact span.
parse_number :: (p: *Json_Parser) -> *Json_Value {
    start := p.pos;
    is_digit_at :: (p: *Json_Parser) -> bool #expand {
        return !at_end(p) && peek(p) >= #char "0" && peek(p) <= #char "9";
    }

    if peek(p) == #char "-" p.pos += 1;
    if !is_digit_at(p) {
        fail(p, "expected a digit in number");
        return null;
    }
    if peek(p) == #char "0" {
        p.pos += 1;
        if is_digit_at(p) {
            fail_at(p, start, "leading zeros are not allowed in numbers");
            return null;
        }
    } else {
        while is_digit_at(p) p.pos += 1;
    }
    if !at_end(p) && peek(p) == #char "." {
        p.pos += 1;
        if !is_digit_at(p) {
            fail(p, "expected a digit after the decimal point");
            return null;
        }
        while is_digit_at(p) p.pos += 1;
    }
    if !at_end(p) && (peek(p) == #char "e" || peek(p) == #char "E") {
        p.pos += 1;
        if !at_end(p) && (peek(p) == #char "+" || peek(p) == #char "-") p.pos += 1;
        if !is_digit_at(p) {
            fail(p, "expected a digit in the exponent");
            return null;
        }
        while is_digit_at(p) p.pos += 1;
    }

    span := string.{p.pos - start, p.text.data + start};
    value, ok, remainder := string_to_float64(span);
    if !ok || remainder.count || !is_finite_64(value) {
        fail_at(p, start, "number out of range");
        return null;
    }
    return json_new_number(value);
}

position_of :: (text: string, offset: int) -> Json_Error {
    e: Json_Error;
    e.offset = offset;
    e.line   = 1;
    e.column = 1;
    limit := min(offset, text.count);
    for i: 0..limit - 1 {
        c := text[i];
        if c == #char "\n" {
            e.line  += 1;
            e.column = 1;
        } else if (c & 0xC0) != 0x80 && c != #char "\r" {
            e.column += 1;
        }
    }
    return e;
}

any_to_int :: (a: Any) -> int, bool {
    info := cast(*Type_Info_Integer) a.type;
    if info.signed {
        if info.runtime_size == {
            case 1; return (cast(*s8)  a.value_pointer).*, true;
            case 2; return (cast(*s16) a.value_pointer).*, true;
            case 4; return (cast(*s32) a.value_pointer).*, true;
            case 8; return (cast(*s64) a.value_pointer).*, true;
        }
    } else {
        if info.runtime_size == {
            case 1; return (cast(*u8)  a.value_pointer).*, true;
            case 2; return (cast(*u16) a.value_pointer).*, true;
            case 4; return (cast(*u32) a.value_pointer).*, true;
            case 8;
                u := (cast(*u64) a.value_pointer).*;
                if u > 0x7fff_ffff_ffff_ffff return 0, false;
                return cast(int) u, true;
        }
    }
    return 0, false;
}

is_finite_64 :: (x: float64) -> bool {
    return x == x && x - x == 0;   // false for NaN and +-inf
}

free_if_owned :: (s: string) {
    if s.count free(s.data);
}

write_indent :: (builder: *String_Builder, level: int) {
    for 1..level append(builder, "  ");
}

write_value :: (builder: *String_Builder, v: *Json_Value, level: int, pretty: bool) {
    if !v {
        append(builder, "null");
        return;
    }
    if v.type == {
        case .NULL;   append(builder, "null");
        case .BOOL;   append(builder, ifx v.boolean then "true" else "false");
        case .NUMBER; append(builder, json_number_text(v.number));
        case .STRING; write_string(builder, v.str);
        case .ARRAY;
            if !v.array.count {
                append(builder, "[]");
                return;
            }
            append(builder, "[");
            for v.array {
                if it_index append(builder, ",");
                if pretty {
                    append(builder, "\n");
                    write_indent(builder, level + 1);
                }
                write_value(builder, it, level + 1, pretty);
            }
            if pretty {
                append(builder, "\n");
                write_indent(builder, level);
            }
            append(builder, "]");
        case .OBJECT;
            if !v.object.count {
                append(builder, "{}");
                return;
            }
            append(builder, "{");
            for v.object {
                if it_index append(builder, ",");
                if pretty {
                    append(builder, "\n");
                    write_indent(builder, level + 1);
                }
                write_string(builder, it.key);
                append(builder, ifx pretty then ": " else ":");
                write_value(builder, it.value, level + 1, pretty);
            }
            if pretty {
                append(builder, "\n");
                write_indent(builder, level);
            }
            append(builder, "}");
    }
}

write_string :: (builder: *String_Builder, s: string) {
    HEX :: "0123456789abcdef";
    append(builder, "\"");
    run_start := 0;
    for i: 0..s.count - 1 {
        c := s[i];
        escape: string;
        if c == {
            case #char "\""; escape = "\\\"";
            case #char "\\"; escape = "\\\\";
            case #char "\n"; escape = "\\n";
            case #char "\r"; escape = "\\r";
            case #char "\t"; escape = "\\t";
            case 0x08;       escape = "\\b";
            case 0x0c;       escape = "\\f";
        }
        if !escape.count && c >= 0x20 continue;   // plain byte (including UTF-8)

        append(builder, string.{i - run_start, s.data + run_start});
        run_start = i + 1;
        if escape.count {
            append(builder, escape);
        } else {
            append(builder, "\\u00");
            append(builder, HEX[c >> 4]);
            append(builder, HEX[c & 0xF]);
        }
    }
    append(builder, string.{s.count - run_start, s.data + run_start});
    append(builder, "\"");
}
