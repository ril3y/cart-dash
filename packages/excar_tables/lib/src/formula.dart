/// Safe evaluator for vendor table expressions (Scale, MIN, MAX columns).
///
/// Port of `vartable.py` `eval_expr` / `eval_scale`, which walks Python's AST
/// and allows only numbers, names, `+ - * /` and unary minus. This is a small
/// recursive-descent parser with exactly that grammar - nothing is ever
/// evaluated as code:
///
/// ```text
/// expr   := term (('+' | '-') term)*
/// term   := unary (('*' | '/') unary)*
/// unary  := '-' unary | atom
/// atom   := number | name | '(' expr ')'
/// ```
///
/// Names (e.g. `U16VoltageScale`) are looked up in the scale map the driver
/// fills with the *raw* values of the table's SCALE variables.
library;

/// Any problem parsing or evaluating a formula.
class FormulaException implements Exception {
  FormulaException(this.message, [this.formula]);
  final String message;
  final String? formula;
  @override
  String toString() =>
      'FormulaException: $message${formula == null ? '' : ' in "$formula"'}';
}

/// A name in the formula has no value yet (Python `KeyError`).
class MissingScaleException extends FormulaException {
  MissingScaleException(this.name, String formula)
      : super('scale variable $name not read yet', formula);
  final String name;
}

sealed class _Node {
  double eval(Map<String, num> vars, String src);
  void names(Set<String> out);
}

class _Num extends _Node {
  _Num(this.v);
  final double v;
  @override
  double eval(Map<String, num> vars, String src) => v;
  @override
  void names(Set<String> out) {}
}

class _Name extends _Node {
  _Name(this.id);
  final String id;
  @override
  double eval(Map<String, num> vars, String src) {
    final v = vars[id];
    if (v == null) throw MissingScaleException(id, src);
    return v.toDouble();
  }

  @override
  void names(Set<String> out) => out.add(id);
}

class _Neg extends _Node {
  _Neg(this.a);
  final _Node a;
  @override
  double eval(Map<String, num> vars, String src) => -a.eval(vars, src);
  @override
  void names(Set<String> out) => a.names(out);
}

class _Bin extends _Node {
  _Bin(this.op, this.a, this.b);
  final String op;
  final _Node a, b;
  @override
  double eval(Map<String, num> vars, String src) {
    final x = a.eval(vars, src), y = b.eval(vars, src);
    switch (op) {
      case '+':
        return x + y;
      case '-':
        return x - y;
      case '*':
        return x * y;
      default:
        if (y == 0) throw FormulaException('division by zero', src);
        return x / y;
    }
  }

  @override
  void names(Set<String> out) {
    a.names(out);
    b.names(out);
  }
}

/// A parsed expression; parse once, evaluate many times.
class Formula {
  Formula._(this.source, this._root);

  /// Parses [source]. Throws [FormulaException] on anything outside the
  /// grammar (calls, attributes, `**`, `%`, strings, ...).
  factory Formula.parse(String source) {
    final p = _Parser(source);
    final root = p.parseExpr();
    p.expectEnd();
    return Formula._(source, root);
  }

  final String source;
  final _Node _root;

  /// Names the formula references (e.g. `{U16VoltageScale}`).
  Set<String> get names {
    final s = <String>{};
    _root.names(s);
    return s;
  }

  double evaluate([Map<String, num> vars = const {}]) =>
      _root.eval(vars, source);

  @override
  String toString() => 'Formula($source)';
}

final _cache = <String, Formula>{};

/// Python `eval_expr`: null for an empty cell (`null`, `''`, `'-'`), the
/// number itself for numeric cells, else the evaluated formula.
double? evalExpr(Object? cell, Map<String, num> vars) {
  if (cell == null) return null;
  if (cell is num) return cell.toDouble();
  final s = cell.toString().trim();
  if (s.isEmpty || s == '-') return null;
  final f = _cache.putIfAbsent(s, () => Formula.parse(s));
  return f.evaluate(vars);
}

/// Python `eval_scale`: like [evalExpr] but an empty cell means 1.0.
double evalScale(Object? cell, Map<String, num> vars) =>
    evalExpr(cell, vars) ?? 1.0;

class _Parser {
  _Parser(this.src) : toks = _tokenize(src);
  final String src;
  final List<String> toks;
  int i = 0;

  String? get peek => i < toks.length ? toks[i] : null;

  void expectEnd() {
    if (i != toks.length) {
      throw FormulaException('unexpected "${toks[i]}"', src);
    }
  }

  _Node parseExpr() {
    var left = parseTerm();
    while (peek == '+' || peek == '-') {
      final op = toks[i++];
      left = _Bin(op, left, parseTerm());
    }
    return left;
  }

  _Node parseTerm() {
    var left = parseUnary();
    while (peek == '*' || peek == '/') {
      final op = toks[i++];
      left = _Bin(op, left, parseUnary());
    }
    return left;
  }

  _Node parseUnary() {
    if (peek == '-') {
      i++;
      return _Neg(parseUnary());
    }
    return parseAtom();
  }

  _Node parseAtom() {
    final t = peek;
    if (t == null) throw FormulaException('unexpected end', src);
    i++;
    if (t == '(') {
      final e = parseExpr();
      if (peek != ')') throw FormulaException('missing ")"', src);
      i++;
      return e;
    }
    if (_isNumStart(t.codeUnitAt(0))) {
      final v = double.tryParse(t);
      if (v == null) throw FormulaException('bad number "$t"', src);
      return _Num(v);
    }
    if (_isIdentStart(t.codeUnitAt(0))) return _Name(t);
    throw FormulaException('unexpected "$t"', src);
  }
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
bool _isNumStart(int c) => _isDigit(c) || c == 0x2E;
bool _isIdentStart(int c) =>
    (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F;
bool _isIdent(int c) => _isIdentStart(c) || _isDigit(c);

final _numRe = RegExp(r'(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?');

List<String> _tokenize(String s) {
  final out = <String>[];
  var i = 0;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == 0x20 || c == 0x09) {
      i++;
    } else if ('+-*/()'.contains(s[i])) {
      // Reject '**' (power) explicitly; Python's AST walker refuses it too.
      if (s[i] == '*' && i + 1 < s.length && s[i + 1] == '*') {
        throw FormulaException('operator ** not allowed', s);
      }
      out.add(s[i]);
      i++;
    } else if (_isNumStart(c)) {
      final m = _numRe.matchAsPrefix(s, i);
      if (m == null) throw FormulaException('bad number', s);
      out.add(m.group(0)!);
      i = m.end;
      if (i < s.length && _isIdentStart(s.codeUnitAt(i))) {
        throw FormulaException('bad token at $i', s);
      }
    } else if (_isIdentStart(c)) {
      final start = i;
      while (i < s.length && _isIdent(s.codeUnitAt(i))) {
        i++;
      }
      out.add(s.substring(start, i));
    } else {
      throw FormulaException('character "${s[i]}" not allowed', s);
    }
  }
  if (out.isEmpty) throw FormulaException('empty expression', s);
  return out;
}
