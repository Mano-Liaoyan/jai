# Repo rules

- **Remove what is no longer needed, completely.** When a design, format, option,
  code path or doc section is replaced, delete the old one everywhere: code, comments,
  tests, docs, specs and samples. Don't leave notes about it, such as "do not use X",
  "X is no longer supported", "replaces/supersedes X", "formerly", "legacy" or
  deprecation comments. Write docs and specs as the current truth only; git history
  is the only record of the past.
- **No versions, no backward compatibility.** These projects are pre-production. Don't
  label work, files, sections, identifiers or docs as "v1"/"v2"/"new"/"old", and don't
  keep compatibility paths, migrations or format readers for earlier states. Change
  things in place.
