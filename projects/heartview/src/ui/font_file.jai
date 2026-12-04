// Font file check before a file goes to ImGui. ImGui asserts (and so crashes) on data
// that is not a font, and its stb_truetype reads table offsets without bounds checks,
// so a corrupt --font / HEARTVIEW_FONT file is rejected here and the UI falls back.
// Also the font's line height per em, to size fonts by em (the type scale) while ImGui
// sizes them by line height. Headless: compiled into the tests.

#import "File";

// "" when the file looks like a TrueType / OpenType font stb_truetype can load,
// otherwise the reason ("it is not a TrueType or OpenType font", ...).
font_file_problem :: (path: string) -> string {
    data, ok := read_entire_file(path, log_errors = false);
    if !ok return "it can't be read";
    defer free(data);
    return font_data_problem(data);
}

font_data_problem :: (data: string) -> string {
    be16 :: (at: int) -> int #expand { return ((cast(int) data[at]) << 8) | (cast(int) data[at + 1]); }
    be32 :: (at: int) -> int #expand { return (be16(at) << 16) | be16(at + 2); }

    TAG_TRUETYPE :: 0x00010000;
    TAG_TRUE     :: 0x74727565;   // "true" (Apple)
    TAG_OTTO     :: 0x4F54544F;   // "OTTO" (CFF outlines)
    TAG_TYP1     :: 0x74797031;   // "typ1"
    TAG_ONE      :: 0x31000000;   // "1\0\0\0"
    TAG_TTCF     :: 0x74746366;   // "ttcf" (collection; ImGui loads font 0)

    if data.count < 12 return "it is too short to be a font";
    offset := 0;
    if be32(0) == TAG_TTCF {
        if data.count < 16 || be32(8) < 1 return "it is an empty font collection";
        offset = be32(12);
        if offset + 12 > data.count return "its font collection points past the end of the file";
    }
    tag := be32(offset);
    if tag != TAG_TRUETYPE && tag != TAG_TRUE && tag != TAG_OTTO && tag != TAG_TYP1 && tag != TAG_ONE {
        return "it is not a TrueType or OpenType font";
    }

    table_count := be16(offset + 4);
    if table_count == 0 || offset + 12 + 16 * table_count > data.count return "its table directory is truncated";
    REQUIRED   :: string.["cmap", "head", "hhea", "hmtx"];
    MIN_LENGTH :: int.[4, 54, 36, 4];   // the header fields stb_truetype reads
    found: [REQUIRED.count] bool;
    has_glyf, has_loca, has_cff := false, false, false;
    for 0..table_count - 1 {
        record := offset + 12 + 16 * it;
        name   := slice(data, record, 4);
        start  := be32(record + 8);
        length := be32(record + 12);
        if start + length > data.count return tprint("its % table runs past the end of the file", name);
        for REQUIRED {
            if name != it continue;
            if length < MIN_LENGTH[it_index] return tprint("its % table is truncated", name);
            found[it_index] = true;
        }
        if name == "glyf"  has_glyf = true;
        if name == "loca"  has_loca = true;
        if name == "CFF "  has_cff  = true;
    }
    for REQUIRED  if !found[it_index]  return tprint("it has no % table", it);
    if !(has_glyf && has_loca) && !has_cff return "it has no glyph outlines (glyf / CFF table)";
    return "";
}

// The line height (hhea ascender - descender, what ImGui's size in pixels measures) per
// em of the font file; 0 when it can't be read. Segoe UI: about 1.33.
font_file_line_height_per_em :: (path: string) -> float {
    data, ok := read_entire_file(path, log_errors = false);
    if !ok return 0;
    defer free(data);
    return font_data_line_height_per_em(data);
}

font_data_line_height_per_em :: (data: string) -> float {
    if font_data_problem(data) return 0;
    be16 :: (at: int) -> int #expand { return ((cast(int) data[at]) << 8) | (cast(int) data[at + 1]); }
    be32 :: (at: int) -> int #expand { return (be16(at) << 16) | be16(at + 2); }
    signed16 :: (v: int) -> int { return ifx v >= 0x8000 then v - 0x10000 else v; }

    offset := ifx be32(0) == 0x74746366 then be32(12) else 0;   // "ttcf": font 0
    units_per_em, ascender, descender := 0, 0, 0;
    for 0..be16(offset + 4) - 1 {
        record := offset + 12 + 16 * it;
        name   := slice(data, record, 4);
        start  := be32(record + 8);
        if name == "head"  units_per_em = be16(start + 18);
        if name == "hhea" {
            ascender  = signed16(be16(start + 4));
            descender = signed16(be16(start + 6));
        }
    }
    if units_per_em <= 0 || ascender - descender <= 0 return 0;
    return cast(float) (ascender - descender) / cast(float) units_per_em;
}
