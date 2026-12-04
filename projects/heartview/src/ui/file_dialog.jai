// Native Windows file dialogs (comdlg32 GetOpenFileNameW / GetSaveFileNameW through
// the Windows module) for Open... and Export FHIR. They are modal: the frame loop
// waits while one is open.

FHIR_FILE_FILTER :: "FHIR JSON Bundle (*.json)\0*.json\0All files (*.*)\0*.*\0\0";

OFN_OVERWRITEPROMPT :: 0x00000002;
OFN_HIDEREADONLY    :: 0x00000004;
OFN_PATHMUSTEXIST   :: 0x00000800;
OFN_FILEMUSTEXIST   :: 0x00001000;
OFN_EXPLORER        :: 0x00080000;

// Returns the chosen path (heap) or "" when cancelled. initial_path: a file whose
// folder (and, for Save, name) the dialog starts with.
file_dialog_open :: (owner: HWND, title: string, initial_path: string) -> string {
    return run_file_dialog(owner, title, initial_path, save = false);
}

file_dialog_save :: (owner: HWND, title: string, initial_path: string) -> string {
    return run_file_dialog(owner, title, initial_path, save = true);
}

#scope_file

MAX_DIALOG_PATH :: 4096;

run_file_dialog :: (owner: HWND, title: string, initial_path: string, save: bool) -> string {
    buffer: [MAX_DIALOG_PATH] u16;
    absolute := absolute_windows_path(initial_path);
    slash := find_index_from_right(absolute, #char "\\");
    dir  := ifx slash >= 0 then slice(absolute, 0, slash) else "";
    name := ifx save && slash >= 0 then slice(absolute, slash + 1, absolute.count - slash - 1) else "";
    if name.count {
        wide, ok, bytes := utf8_to_wide(name,, temp);
        n := min(bytes / 2, MAX_DIALOG_PATH - 1);
        if ok  memcpy(buffer.data, wide, n * 2);
    }
    // The filter has embedded zeros: convert it piece by piece.
    filter: [..] u16;
    filter.allocator = temp;
    for split(FHIR_FILE_FILTER, "\0",, temp) {
        if !it.count continue;
        wide, ok, bytes := utf8_to_wide(it,, temp);
        if !ok continue;
        for i: 0..bytes / 2 - 1  array_add(*filter, wide[i]);
        array_add(*filter, 0);
    }
    array_add(*filter, 0);

    ofn: OPENFILENAMEW;
    ofn.lStructSize     = size_of(OPENFILENAMEW);
    ofn.hwndOwner       = owner;
    ofn.lpstrFilter     = filter.data;
    ofn.nFilterIndex    = 1;
    ofn.lpstrFile       = buffer.data;
    ofn.nMaxFile        = MAX_DIALOG_PATH;
    ofn.lpstrInitialDir = ifx dir.count then utf8_to_wide(dir,, temp) else null;
    ofn.lpstrTitle      = utf8_to_wide(title,, temp);
    ofn.lpstrDefExt     = utf8_to_wide("json",, temp);
    ofn.Flags = OFN_EXPLORER | OFN_NOCHANGEDIR | OFN_HIDEREADONLY | OFN_PATHMUSTEXIST;
    if save  ofn.Flags |= OFN_OVERWRITEPROMPT;
    else     ofn.Flags |= OFN_FILEMUSTEXIST;

    ok := ifx save then GetSaveFileNameW(*ofn) else GetOpenFileNameW(*ofn);
    if !ok return "";
    path := wide_to_utf8(buffer.data);
    return path;
}

// Backslashes, and relative paths made absolute against the working directory.
absolute_windows_path :: (path: string) -> string {
    if !path.count return "";
    p := copy_string(path,, temp);
    for i: 0..p.count - 1  if p[i] == #char "/"  p[i] = #char "\\";
    if p.count >= 2 && (p[1] == #char ":" || (p[0] == #char "\\" && p[1] == #char "\\")) return p;
    cwd := get_working_directory();
    for i: 0..cwd.count - 1  if cwd[i] == #char "/"  cwd[i] = #char "\\";
    return tprint("%\\%", trim_right(cwd, "\\"), p);
}
