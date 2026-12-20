# Changelog

## 0.1.0 (2026-12-20)

First release.

- `SuperJSON.stringify`, `parse`, `serialize`, `deserialize` and a
  `SuperJSON::Serializer` class with the `dedupe:` option, matching superjson
  2.2.7.
- Time / Date / DateTime, `undefined`, NaN / Infinity / -0, bigints, Maps,
  Sets, regular expressions, URLs, errors (with `cause`), typed arrays, and
  shared or circular references, in both directions.
- `register_class`, `register_custom`, `register_symbol`, `allow_error_props`.
- `stringify` writes the same bytes superjson writes. Checked against
  superjson on thousands of random values, both ways.
