// The font file check that guards ImGui against corrupt --font / HEARTVIEW_FONT files.

#import "File";

tests_fonts :: () {
    check(font_data_problem("") != "", "an empty file is rejected");
    check(font_data_problem("this is not a font at all, just some text") == "it is not a TrueType or OpenType font", "text is rejected");
    check(font_file_problem(tprint("%samples/patient_3vd.json", TEST_PROJECT_DIR)) != "", "a JSON file is rejected");
    check(font_file_problem(tprint("%samples/no_such_font.ttf", TEST_PROJECT_DIR)) == "it can't be read", "a missing file is reported");

    windir := "C:/Windows";
    segoe := tprint("%/Fonts/segoeui.ttf", windir);
    data, ok := read_entire_file(segoe, log_errors = false);
    if !ok return;   // no Segoe UI on this machine: the synthetic checks above still ran
    defer free(data);
    check(font_data_problem(data) == "", "Segoe UI passes");
    check(font_data_problem(slice(data, 0, 200)) != "", "a truncated font is rejected");
    check(font_data_problem(slice(data, 0, data.count / 2)) != "", "a font cut in half is rejected");
    broken := copy_string(data,, temp);
    broken[0] = #char "X";
    check(font_data_problem(broken) == "it is not a TrueType or OpenType font", "a damaged header is rejected");

    // The type scale is in em; ImGui sizes by line height (hhea ascender - descender).
    per_em := font_data_line_height_per_em(data);
    check(abs(per_em - (2210.0 + 514.0) / 2048.0) < 0.001, tprint("Segoe UI's line height is 1.33 em (got %)", per_em));
    check(font_data_line_height_per_em(broken) == 0, "a damaged font has no line height");
    check(font_data_line_height_per_em("") == 0, "an empty file has no line height");
}
