/// The vendor UI's display condition for a variable (`is_display`), e.g.
/// `((U16MotorControllerNo = 0) or (U16MotorControllerNo = 1)) and
/// (U16ThroType <> 0)`, `(U16MotType =1)`, `(False)`.
///
/// Identifiers are `U16<VarName>` (the variable's RAW value); `True` /
/// `False` are literals. Operators: `=` `==` `<>` `!=` `<` `>` `<=` `>=`,
/// `and`, `or`, `not`, parentheses.
class ShowCondition {
  ShowCondition._(this.source, this._root);

  /// Parses [text]; throws [FormatException] on anything else.
  factory ShowCondition.parse(String text) {
    final p = _Parser(_tokens(text));
    final root = p.expr();
    if (!p.done) throw FormatException('trailing input in "$text"');
    return ShowCondition._(text, root);
  }

  final String source;
  final _Node _root;

  /// Variable names this condition reads (without the `U16` prefix).
  Set<String> get variables => _root.vars();

  /// True / false, or null when a variable it needs is missing from [raw]
  /// (raw values by variable name).
  bool? eval(Map<String, int> raw) {
    final v = _root.eval(raw);
    return v is bool ? v : null;
  }

  @override
  String toString() => 'ShowCondition($source)';
}

List<String> _tokens(String s) {
  final out = <String>[];
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (c.trim().isEmpty) {
      i++;
      continue;
    }
    if ('()'.contains(c)) {
      out.add(c);
      i++;
      continue;
    }
    const two = ['<>', '!=', '<=', '>=', '=='];
    final pair = i + 1 < s.length ? s.substring(i, i + 2) : '';
    if (two.contains(pair)) {
      out.add(pair);
      i += 2;
      continue;
    }
    if ('=<>'.contains(c)) {
      out.add(c);
      i++;
      continue;
    }
    final m = RegExp(r'[A-Za-z0-9_.]+').matchAsPrefix(s, i);
    if (m == null) throw FormatException('unexpected "$c" in "$s"');
    out.add(m.group(0)!);
    i = m.end;
  }
  return out;
}

abstract class _Node {
  Object? eval(Map<String, int> raw);
  Set<String> vars();
}

class _Lit extends _Node {
  _Lit(this.v);
  final Object v;
  @override
  Object? eval(Map<String, int> raw) => v;
  @override
  Set<String> vars() => {};
}

class _Var extends _Node {
  _Var(this.name);
  final String name;
  @override
  Object? eval(Map<String, int> raw) => raw[name];
  @override
  Set<String> vars() => {name};
}

class _Not extends _Node {
  _Not(this.a);
  final _Node a;
  @override
  Object? eval(Map<String, int> raw) {
    final v = a.eval(raw);
    return v is bool ? !v : null;
  }

  @override
  Set<String> vars() => a.vars();
}

class _Bin extends _Node {
  _Bin(this.op, this.a, this.b);
  final String op;
  final _Node a, b;

  @override
  Object? eval(Map<String, int> raw) {
    final x = a.eval(raw), y = b.eval(raw);
    switch (op) {
      case 'and':
        if (x == false || y == false) return false;
        return x is bool && y is bool ? true : null;
      case 'or':
        if (x == true || y == true) return true;
        return x is bool && y is bool ? false : null;
    }
    if (x is! num || y is! num) return null;
    return switch (op) {
      '=' || '==' => x == y,
      '<>' || '!=' => x != y,
      '<' => x < y,
      '>' => x > y,
      '<=' => x <= y,
      '>=' => x >= y,
      _ => null,
    };
  }

  @override
  Set<String> vars() => {...a.vars(), ...b.vars()};
}

class _Parser {
  _Parser(this.t);
  final List<String> t;
  int i = 0;

  bool get done => i >= t.length;
  String? get peek => done ? null : t[i];
  String next() {
    if (done) throw const FormatException('unexpected end');
    return t[i++];
  }

  bool _kw(String w) => peek?.toLowerCase() == w;

  _Node expr() {
    var n = term();
    while (_kw('or')) {
      i++;
      n = _Bin('or', n, term());
    }
    return n;
  }

  _Node term() {
    var n = factor();
    while (_kw('and')) {
      i++;
      n = _Bin('and', n, factor());
    }
    return n;
  }

  static const _cmp = {'=', '==', '<>', '!=', '<', '>', '<=', '>='};

  _Node factor() {
    if (_kw('not')) {
      i++;
      return _Not(factor());
    }
    final left = atom();
    final op = peek;
    if (op != null && _cmp.contains(op)) {
      i++;
      return _Bin(op, left, atom());
    }
    return left;
  }

  _Node atom() {
    final tok = next();
    if (tok == '(') {
      final n = expr();
      if (next() != ')') throw const FormatException('missing )');
      return n;
    }
    final low = tok.toLowerCase();
    if (low == 'true') return _Lit(true);
    if (low == 'false') return _Lit(false);
    final n = num.tryParse(tok);
    if (n != null) return _Lit(n);
    if (tok.startsWith('U16') && tok.length > 3) return _Var(tok.substring(3));
    return _Var(tok);
  }
}
