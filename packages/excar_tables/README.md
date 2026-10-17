# excar_tables

Slim EXCAR variable and fault tables for firmware TFW-P0300..P0304, generated
from the vendor tables recovered in `bintelli-excar/protocol/vartables_excarlive`
(ICONLive copies in `protocol/vartables` supply fault-label fallbacks).

- `assets/tables/TFW-P030x.json`: per variable name, byte address, type,
  size, scale formula, unit, MIN/MAX, decimals, display name, enum labels,
  allowed values, special (SCALE/POINTER/FIXADR). P0301: 945 KB -> 179 KB.
- `assets/faults/TFW-P030x.json`: English fault/alarm rows (code, name,
  status-bit indices, effect, remedy, set/clear conditions).
- `assets/dash_map.json`: semantic dash keys -> variable names.
- `assets/manifest.json`: source path + sha256 of every input and output.

Regenerate (reads only; never touches hardware):

```sh
dart run tool/generate.dart --excar-root ../../../bintelli-excar
```

`Formula` is a recursive-descent port of `vartable.py`'s AST-walking
`eval_expr`: numbers, `U16<Name>`, `+ - * /`, unary minus and parentheses.
Nothing is ever evaluated as code. `VarDef.scaled` matches Python's
`decode.scaled` (incl. `round()` semantics); the test suite checks every one
of the 1651 variables of the owner's full dump against the Python output.
