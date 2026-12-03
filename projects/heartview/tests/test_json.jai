// Tests for src/fhir/json.jai: parsing, writing, escapes, numbers, error
// positions, nesting limits, lookups and memory release.

#import "String";

tests_json :: () {
    test_primitives();
    test_pretty_and_compact_writer();
    test_round_trip();
    test_escapes();
    test_unicode();
    test_numbers();
    test_number_writing();
    test_error_positions();
    test_deep_nesting();
    test_lookup();
    test_building();
    test_memory();
}

#scope_file

// Parses with an arena-free heap tree; caller frees with json_free.
parse_ok :: (text: string, loc := #caller_location) -> *Json_Value {
    root, ok, err := json_parse(text);
    check(ok, tprint("parse should succeed: % (input %)", json_error_string(err), text), loc);
    return root;
}

expect_error :: (text: string, line: int, column: int, fragment := "", loc := #caller_location) {
    root, ok, err := json_parse(text);
    check(!ok && root == null, tprint("parse should fail: %", text), loc);
    if ok {
        json_free(root);
        return;
    }
    check(err.line == line && err.column == column,
          tprint("error position for % (got line %, column %; expected line %, column %; %)", text, err.line, err.column, line, column, err.message), loc);
    if fragment.count  check(contains(err.message, fragment), tprint("error message \"%\" should mention \"%\"", err.message, fragment), loc);
    full := json_error_string(err);
    check(begins_with(full, tprint("line %, column %: ", line, column)), tprint("json_error_string: %", full), loc);
}

compact :: (v: *Json_Value) -> string {
    text := json_write(v, pretty = false);
    result := copy_temporary_string(text);
    free(text);
    return result;
}

test_primitives :: () {
    v := parse_ok("null");
    check(v != null && v.type == .NULL, "null");
    json_free(v);

    v = parse_ok(" true ");
    check(v != null && v.type == .BOOL && v.boolean, "true with surrounding whitespace");
    json_free(v);

    v = parse_ok("\tfalse\r\n");
    check(v != null && v.type == .BOOL && !v.boolean, "false");
    json_free(v);

    v = parse_ok("\"hi\"");
    check(v != null && v.type == .STRING && v.str == "hi", "string");
    json_free(v);

    v = parse_ok("\"\"");
    check(v != null && v.type == .STRING && v.str == "", "empty string");
    json_free(v);

    v = parse_ok("[]");
    check(v != null && v.type == .ARRAY && v.array.count == 0, "empty array");
    json_free(v);

    v = parse_ok("{ }");
    check(v != null && v.type == .OBJECT && v.object.count == 0, "empty object");
    json_free(v);

    v = parse_ok("\xEF\xBB\xBF{\"a\": 1}");
    check(v != null && v.type == .OBJECT, "leading UTF-8 BOM is skipped");
    json_free(v);
}

PRETTY_EXPECTED :: #string END
{
  "name": "x",
  "list": [
    1,
    true,
    null
  ],
  "empty": {},
  "arr": [],
  "nested": {
    "k": -2.5
  }
}
END

COMPACT_EXPECTED :: "{\"name\":\"x\",\"list\":[1,true,null],\"empty\":{},\"arr\":[],\"nested\":{\"k\":-2.5}}";

test_pretty_and_compact_writer :: () {
    root := json_new_object();
    json_set(root, "name", json_new_string("x"));
    list := json_set(root, "list", json_new_array());
    json_append(list, json_new_number(1));
    json_append(list, json_new_bool(true));
    json_append(list, json_new_null());
    json_set(root, "empty", json_new_object());
    json_set(root, "arr", json_new_array());
    nested := json_set(root, "nested", json_new_object());
    json_set(nested, "k", json_new_number(-2.5));

    pretty := json_write(root);
    check(pretty == trim_right(PRETTY_EXPECTED, "\r\n"), tprint("pretty output:\n%", pretty));
    free(pretty);

    check(compact(root) == COMPACT_EXPECTED, tprint("compact output: %", compact(root)));
    json_free(root);
}

ROUND_TRIP_INPUT :: #string END
{"resourceType": "Bundle", "z": 1, "a": [1, 2.5, -3, {"deep": [true, false, null]}],
 "text": "line\nbreak \"quoted\" tab\t", "m": {"b": "B", "a": "A"}}
END

test_round_trip :: () {
    first := parse_ok(ROUND_TRIP_INPUT);
    if !first return;
    text1 := compact(first);

    // Key order is the insertion (document) order, not sorted.
    check(first.object[0].key == "resourceType" && first.object[1].key == "z" && first.object[2].key == "a", "keys keep document order");
    check(begins_with(text1, "{\"resourceType\":\"Bundle\",\"z\":1,\"a\":[1,2.5,-3,"), tprint("compact text %", text1));

    pretty := json_write(first);
    second := parse_ok(pretty);
    check(second != null && compact(second) == text1, "pretty -> parse -> compact is stable");
    pretty2 := json_write(second);
    check(pretty == pretty2, "writing twice gives identical text");

    free(pretty);
    free(pretty2);
    json_free(first);
    json_free(second);
}

test_escapes :: () {
    v := parse_ok("\"q\\\" bs\\\\ sl\\/ b\\b f\\f n\\n r\\r t\\t\"");
    if v {
        check(v.str == "q\" bs\\ sl/ b\x08 f\x0c n\n r\r t\t", tprint("decoded escapes: %", v.str));
        json_free(v);
    }

    s := json_new_string("q\" bs\\ sl/ b\x08 f\x0c n\n r\r t\t ctl\x01\x1f del\x7f");
    text := compact(s);
    check(text == "\"q\\\" bs\\\\ sl/ b\\b f\\f n\\n r\\r t\\t ctl\\u0001\\u001f del\x7f\"", tprint("written escapes: %", text));
    back := parse_ok(text);
    check(back != null && back.str == s.str, "escaped string round-trips");
    json_free(s);
    json_free(back);

    keyed := parse_ok("{\"we\\\"ird\\nkey\": 1}");
    check(keyed != null && json_object_get(keyed, "we\"ird\nkey") != null, "escaped object key");
    check(compact(keyed) == "{\"we\\\"ird\\nkey\":1}", "escaped key is re-escaped");
    json_free(keyed);

    expect_error("\"bad \\q escape\"", 1, 6, "invalid escape");
    expect_error("\"raw \x01 control\"", 1, 6, "control character");
    expect_error("\"raw\nnewline\"", 1, 5, "control character");
}

test_unicode :: () {
    v := parse_ok("\"\\u00e9\\u20AC\\u0041\"");
    check(v != null && v.str == "\xC3\xA9\xE2\x82\xAC\x41", "BMP \\u escapes decode to UTF-8");
    json_free(v);

    v = parse_ok("\"\\ud83d\\ude00\"");
    check(v != null && v.str == "\xF0\x9F\x98\x80", "surrogate pair decodes to one 4-byte code point");
    json_free(v);

    v = parse_ok("\"\\uD834\\uDD1E clef\"");
    check(v != null && v.str == "\xF0\x9D\x84\x9E clef", "uppercase surrogate pair");
    json_free(v);

    v = parse_ok("\"a\\u0000b\"");
    check(v != null && v.str.count == 3 && v.str[1] == 0, "\\u0000 keeps an embedded zero byte");
    if v check(compact(v) == "\"a\\u0000b\"", "zero byte is written back as \\u0000");
    json_free(v);

    // UTF-8 passes through untouched in both directions.
    raw := "\"h\xC3\xA9llo \xE6\x97\xA5\xE6\x9C\xAC \xF0\x9F\x98\x80\"";
    v = parse_ok(raw);
    check(v != null && v.str == "h\xC3\xA9llo \xE6\x97\xA5\xE6\x9C\xAC \xF0\x9F\x98\x80", "raw UTF-8 is kept");
    if v check(compact(v) == raw, "raw UTF-8 is written unescaped");
    json_free(v);

    expect_error("\"\\ud83d\"", 1, 2, "surrogate");
    expect_error("\"\\ud83dx\"", 1, 2, "surrogate");
    expect_error("\"\\ude00\"", 1, 2, "low surrogate");
    expect_error("\"\\ud83d\\u0041\"", 1, 8, "low surrogate");
    expect_error("\"\\u12\"", 1, 2, "4 hex digits");
    expect_error("\"\\u12", 1, 6, "end of input");
}

test_numbers :: () {
    v := parse_ok("[0, -0, 42, -17, 3.25, 1e3, 1E+2, -1.5e-3, 2.5E-1, 123456789012, 0.1, 9007199254740993, 1e-300]");
    if !v return;
    expected: [13] float64;
    expected[0]  = 0;
    expected[1]  = 0;
    expected[2]  = 42;
    expected[3]  = -17;
    expected[4]  = 3.25;
    expected[5]  = 1000;
    expected[6]  = 100;
    expected[7]  = -0.0015;
    expected[8]  = 0.25;
    expected[9]  = 123456789012;
    expected[10] = 0.1;
    expected[11] = 9007199254740992;   // nearest float64
    tiny, _ := string_to_float64("1e-300");
    expected[12] = tiny;
    check(v.array.count == expected.count, "number count");
    for expected {
        item := json_array_at(v, it_index);
        check(item != null && item.type == .NUMBER && item.number == it,
              tprint("number % (got %)", it_index, ifx item then item.number else -1));
    }
    json_free(v);

    expect_error("01", 1, 1, "leading zeros");
    expect_error("[-01]", 1, 2, "leading zeros");
    expect_error("-", 1, 2, "digit");
    expect_error("1.", 1, 3, "decimal point");
    expect_error("1.e5", 1, 3, "decimal point");
    expect_error(".5", 1, 1, "expected a value");
    expect_error("1e", 1, 3, "exponent");
    expect_error("1e+", 1, 4, "exponent");
    expect_error("+1", 1, 1, "expected a value");
    expect_error("NaN", 1, 1, "expected a value");
    expect_error("[Infinity]", 1, 2, "expected a value");
    expect_error("1e400", 1, 1, "out of range");
    expect_error("-x", 1, 2, "digit");
    expect_error("12 34", 1, 4, "after the end");
}

test_number_writing :: () {
    check(json_number_text(80) == "80", "integral numbers have no decimal point");
    check(json_number_text(-17) == "-17", "negative integer");
    check(json_number_text(0) == "0", "zero");
    negative_zero: float64 = -0.0;
    check(json_number_text(negative_zero) == "0", "negative zero is written as 0");
    point_one: float64 = 0.1;
    check(json_number_text(point_one) == "0.1", tprint("0.1 is short (got %)", json_number_text(point_one)));
    check(json_number_text(-2.5) == "-2.5", "-2.5");
    big: float64 = 100000000000000000000.0;
    check(json_number_text(big) == "1e+20", tprint("1e20 (got %)", json_number_text(big)));

    // Every written number reads back to exactly the same float64.
    values: [6] float64;
    values[0] = 1.0 / 3.0;
    values[1] = 2.0 / 3.0;
    values[2] = 123456.789;
    values[3] = -0.000123456789;
    values[4] = 1234567890123456789.0;
    values[5] = 0.1 + 0.2;
    for values {
        text := json_number_text(it);
        back, ok := string_to_float64(text);
        check(ok && back == it, tprint("% reads back exactly", text));
    }

    zero: float64 = 0;
    nan := zero / zero;
    check(json_number_text(nan) == "null", "NaN is written as null");
    check(json_number_text(1.0 / zero) == "null", "infinity is written as null");

    f: float32 = 0.3;
    check(json_number_text(json_number_from_float32(f)) == "0.3", "float32 0.3 is written as 0.3");
    g: float32 = 12.345678;
    widened := json_number_from_float32(g);
    check(cast(float32) widened == g, "float32 shortest form reads back as the same float32");
}

TRUNCATED_BUNDLE :: "{\n  \"resourceType\": \"Bundle\",\n";

test_error_positions :: () {
    expect_error("", 1, 1, "end of input");
    expect_error("   ", 1, 4, "end of input");
    expect_error("{\"a\": 1", 1, 8, "end of input");
    expect_error("{\"a\": ", 1, 7, "end of input");
    expect_error("[1, 2", 1, 6, "end of input");
    expect_error("\"abc", 1, 5, "unterminated");
    expect_error(TRUNCATED_BUNDLE, 3, 1, "object key");
    expect_error("{\n  \"a\": tru\n}", 2, 8, "invalid literal");
    expect_error("{\"a\": tru", 1, 10, "end of input");
    expect_error("[1, 2,]", 1, 7, "trailing comma");
    expect_error("{\"a\": 1,}", 1, 9, "trailing comma");
    expect_error("{\"a\" 1}", 1, 6, "':'");
    expect_error("{a: 1}", 1, 2, "string key");
    expect_error("[1 2]", 1, 4, "',' or ']'");
    expect_error("{\"a\": 1 \"b\": 2}", 1, 9, "',' or '}'");
    expect_error("{} x", 1, 4, "after the end");
    expect_error("[\"\xC3\xA9\", x]", 1, 7, "character 'x'");   // columns count code points
    expect_error("{\r\n\"a\":\r\n  @}", 3, 3, "character '@'");
}

test_deep_nesting :: () {
    builder: String_Builder;
    builder.allocator = temp;
    for 1..JSON_MAX_DEPTH append(*builder, "[");
    append(*builder, "7");
    for 1..JSON_MAX_DEPTH append(*builder, "]");
    deepest := builder_to_string(*builder,, temp);

    v := parse_ok(deepest);
    if v {
        cur := v;
        levels := 0;
        while cur && cur.type == .ARRAY {
            cur = json_array_at(cur, 0);
            levels += 1;
        }
        check(levels == JSON_MAX_DEPTH && cur != null && cur.type == .NUMBER && cur.number == 7, tprint("walked % levels", levels));
        check(json_get(v, 0, 0, 0) != null, "json_get through nested arrays");
        json_free(v);
    }

    too_deep := tprint("[%]", deepest);
    expect_error(too_deep, 1, JSON_MAX_DEPTH + 1, "nesting");

    // Far deeper than the limit (and truncated): still a clean error, no stack overflow.
    builder2: String_Builder;
    builder2.allocator = temp;
    for 1..100000 append(*builder2, "{\"a\":");
    huge := builder_to_string(*builder2,, temp);
    root, ok, err := json_parse(huge);
    check(!ok && root == null && contains(err.message, "nesting"), tprint("very deep input fails cleanly: %", err.message));
}

LOOKUP_DOC :: #string END
{
  "a": {"b": [{"c": "found"}, {"c": 2}]},
  "dup": 1,
  "dup": 2,
  "n": 4.5,
  "s": "text"
}
END

test_lookup :: () {
    root := parse_ok(LOOKUP_DOC);
    if !root return;

    c := json_get(root, "a", "b", 0, "c");
    check(c != null && c.type == .STRING && c.str == "found", "json_get(root, \"a\", \"b\", 0, \"c\")");
    check(json_get(root) == root, "empty path returns the value itself");

    index: u8 = 1;
    second := json_get(root, "a", "b", index, "c");
    check(second != null && second.type == .NUMBER && second.number == 2, "unsigned index type works");

    check(json_get(root, "a", "b", 2) == null, "index out of range");
    check(json_get(root, "a", "b", -1) == null, "negative index");
    check(json_get(root, "a", "missing") == null, "missing key");
    check(json_get(root, "a", 0) == null, "integer step on an object");
    check(json_get(root, "n", "x") == null, "string step on a number");
    check(json_get(root, "a", 1.5) == null, "float step is rejected");
    check(json_get(null, "a") == null, "null root");

    dup := json_get(root, "dup");
    check(dup != null && dup.number == 2, "duplicate keys: the last one wins");

    s, s_ok := json_get_string(root, "s");
    check(s_ok && s == "text", "json_get_string");
    _, wrong_ok := json_get_string(root, "n");
    check(!wrong_ok, "json_get_string on a number fails");
    n, n_ok := json_get_number(root, "n");
    check(n_ok && n == 4.5, "json_get_number");
    _, missing_ok := json_get_number(root, "nope");
    check(!missing_ok, "json_get_number on a missing key fails");

    check(json_array_count(json_get(root, "a", "b")) == 2, "json_array_count");
    check(json_array_count(root) == 0, "json_array_count of an object is 0");
    json_free(root);
}

test_building :: () {
    obj := json_new_object();
    json_set(obj, "x", json_new_number(1));
    json_set(obj, "y", json_new_number(2));
    json_set(obj, "x", json_new_string("replaced"));
    check(obj.object.count == 2, "json_set replaces an existing key");
    check(compact(obj) == "{\"x\":\"replaced\",\"y\":2}", "replacement keeps the key position");
    check(json_append(obj, json_new_null()) == null, "json_append on an object is refused");

    arr := json_new_array();
    check(json_set(arr, "k", json_new_null()) == null, "json_set on an array is refused");
    json_append(arr, json_new_string("a"));
    check(compact(arr) == "[\"a\"]", "json_append");

    // Strings are copied, so the source buffer can change afterwards.
    source := copy_string("mutable");
    copied := json_new_string(source);
    source[0] = #char "M";
    check(copied.str == "mutable", "json_new_string copies");
    free(source);

    json_free(obj);
    json_free(arr);
    json_free(copied);
    json_free(null);   // null-safe
}

test_memory :: () {
    // Arena: parse with the arena pushed, release it all at once.
    arena: Json_Arena;
    root: *Json_Value;
    ok: bool;
    {
        push_allocator(json_arena_allocator(*arena));
        root, ok = json_parse(ROUND_TRIP_INPUT);
    }
    check(ok && json_get_string(root, "resourceType") == "Bundle", "parse into an arena");
    json_arena_release(*arena);
    check(!arena.initialized, "arena is reset after release");

    // The arena is reusable, and error messages outlive it (temporary storage).
    err: Json_Error;
    {
        push_allocator(json_arena_allocator(*arena));
        root, ok, err = json_parse("[1, }");
    }
    json_arena_release(*arena);
    check(!ok && contains(err.message, "expected a value"), tprint("error message survives the arena: %", err.message));

    // Heap: a failed parse frees its partial tree itself; many cycles stay stable.
    for 1..200 {
        v, parsed := json_parse(ROUND_TRIP_INPUT);
        if parsed json_free(v);
        bad, bad_ok := json_parse("{\"a\": [1, 2, {\"b\": \"c\"}, ");
        check(!bad_ok && bad == null, "failed parse returns null");
    }
}
