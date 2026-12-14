///|
/// Conservative first-code-unit set for a Rouge regex pattern, used to bucket
/// rules in a state by the next ASCII byte so `Lexer::step` skips non-matching
/// rules without entering the regex VM.
priv struct FirstChars {
  ascii : FixedArray[Bool]
  mut non_ascii : Bool
}

///|
fn FirstChars::empty() -> FirstChars {
  { ascii: FixedArray::make(128, false), non_ascii: false, }
}

///|
fn FirstChars::add_ascii(self : FirstChars, c : Int32, ci : Bool) -> Unit {
  if c >= 0 && c < 128 {
    self.ascii[c] = true
    if ci {
      if c >= 'a' && c <= 'z' {
        self.ascii[c - 32] = true
        self.non_ascii = true // e.g. U+212A Kelvin sign / U+017F long s
      } else if c >= 'A' && c <= 'Z' {
        self.ascii[c + 32] = true
        self.non_ascii = true
      }
    }
  } else {
    self.non_ascii = true
    if ci {
      // Only two non-ASCII code points fold into ASCII in Onigmo's table.
      if c == 0x212A {
        self.ascii['k'] = true
        self.ascii['K'] = true
      } else if c == 0x017F {
        self.ascii['s'] = true
        self.ascii['S'] = true
      }
    }
  }
}

///|
fn FirstChars::add_range(
  self : FirstChars,
  lo : Int32,
  hi : Int32,
  ci : Bool,
) -> Unit {
  if hi < lo {
    return
  }
  let ascii_hi = if hi < 128 { hi } else { 127 }
  if lo < 128 {
    let mut c = if lo < 0 { 0 } else { lo }
    while c <= ascii_hi {
      self.add_ascii(c, ci)
      c += 1
    }
  }
  if hi >= 128 {
    self.non_ascii = true
    if ci {
      if lo <= 0x017F && hi >= 0x017F {
        self.ascii['s'] = true
        self.ascii['S'] = true
      }
      if lo <= 0x212A && hi >= 0x212A {
        self.ascii['k'] = true
        self.ascii['K'] = true
      }
    }
  }
}

///|
fn FirstChars::union_in_place(self : FirstChars, other : FirstChars) -> Unit {
  for i in 0..<128 {
    if other.ascii[i] {
      self.ascii[i] = true
    }
  }
  if other.non_ascii {
    self.non_ascii = true
  }
}

///|
fn FirstChars::invert_in_place(self : FirstChars) -> Unit {
  for i in 0..<128 {
    self.ascii[i] = !self.ascii[i]
  }
  self.non_ascii = true
}

///|
fn FirstChars::is_all(self : FirstChars) -> Bool {
  if !self.non_ascii {
    return false
  }
  for i in 0..<128 {
    if !self.ascii[i] {
      return false
    }
  }
  true
}

///|
fn add_posix_class(
  fc : FirstChars,
  name : String,
  negate : Bool,
  ci : Bool,
) -> Bool {
  let tmp = FirstChars::empty()
  match name {
    "alpha" => {
      tmp.add_range('a', 'z', ci)
      tmp.add_range('A', 'Z', ci)
      tmp.non_ascii = true
    }
    "alnum" => {
      tmp.add_range('a', 'z', ci)
      tmp.add_range('A', 'Z', ci)
      tmp.add_range('0', '9', false)
      tmp.non_ascii = true
    }
    "ascii" => tmp.add_range(0, 127, false)
    "blank" => {
      tmp.ascii[' '] = true
      tmp.ascii['\t'] = true
      tmp.non_ascii = true
    }
    "cntrl" => {
      tmp.add_range(0, 31, false)
      tmp.ascii[127] = true
      tmp.non_ascii = true // U+0080..U+009F C1 controls
    }
    "digit" => {
      tmp.add_range('0', '9', false)
      tmp.non_ascii = true
    }
    "graph" => {
      tmp.add_range(0x21, 0x7E, false)
      tmp.non_ascii = true
    }
    "lower" => {
      tmp.add_range('a', 'z', ci)
      tmp.non_ascii = true
    }
    "print" => {
      tmp.add_range(0x20, 0x7E, false)
      tmp.non_ascii = true
    }
    "punct" => {
      tmp.add_range(0x21, 0x2F, false)
      tmp.add_range(0x3A, 0x40, false)
      tmp.add_range(0x5B, 0x60, false)
      tmp.add_range(0x7B, 0x7E, false)
      tmp.non_ascii = true
    }
    "space" => {
      tmp.ascii[' '] = true
      tmp.add_range(0x09, 0x0D, false)
      tmp.non_ascii = true
    }
    "upper" => {
      tmp.add_range('A', 'Z', ci)
      tmp.non_ascii = true
    }
    "word" => {
      tmp.add_range('a', 'z', ci)
      tmp.add_range('A', 'Z', ci)
      tmp.add_range('0', '9', false)
      tmp.ascii['_'] = true
      tmp.non_ascii = true
    }
    "xdigit" => {
      tmp.add_range('0', '9', false)
      tmp.add_range('a', 'f', ci)
      tmp.add_range('A', 'F', ci)
    }
    _ => return false
  }
  if negate {
    tmp.invert_in_place()
  }
  fc.union_in_place(tmp)
  true
}

///|
fn add_unicode_property(
  fc : FirstChars,
  raw_name : String,
  negate : Bool,
  ci : Bool,
) -> Bool {
  let key = StringBuilder()
  let mut neg = negate
  let mut start = 0
  if raw_name.has_prefix("^") {
    neg = !neg
    start = 1
  }
  for idx in start..<raw_name.length() {
    let c = raw_name.unsafe_get(idx).to_int()
    if c != ' ' && c != '_' && c != '-' {
      if c >= 'A' && c <= 'Z' {
        key.write_char((c + 32).unsafe_to_char())
      } else {
        key.write_char(c.unsafe_to_char())
      }
    }
  }
  let name = key.to_string()
  let tmp = FirstChars::empty()
  match name {
    "l" | "letter" | "alpha" | "alphabetic" => {
      tmp.add_range('a', 'z', ci)
      tmp.add_range('A', 'Z', ci)
      tmp.non_ascii = true
    }
    "ll" | "lowercaseletter" | "lower" => {
      tmp.add_range('a', 'z', ci)
      tmp.non_ascii = true
    }
    "lu" | "uppercaseletter" | "upper" => {
      tmp.add_range('A', 'Z', ci)
      tmp.non_ascii = true
    }
    "n" | "number" | "nd" | "decimalnumber" | "digit" => {
      tmp.add_range('0', '9', false)
      tmp.non_ascii = true
    }
    "alnum" => {
      tmp.add_range('a', 'z', ci)
      tmp.add_range('A', 'Z', ci)
      tmp.add_range('0', '9', false)
      tmp.non_ascii = true
    }
    "word" => {
      tmp.add_range('a', 'z', ci)
      tmp.add_range('A', 'Z', ci)
      tmp.add_range('0', '9', false)
      tmp.ascii['_'] = true
      tmp.non_ascii = true
    }
    "space" | "whitespace" | "z" | "separator" => {
      tmp.ascii[' '] = true
      tmp.add_range(0x09, 0x0D, false)
      tmp.non_ascii = true
    }
    "blank" => {
      tmp.ascii[' '] = true
      tmp.ascii['\t'] = true
      tmp.non_ascii = true
    }
    "ascii" => tmp.add_range(0, 127, false)
    "xdigit" => {
      tmp.add_range('0', '9', false)
      tmp.add_range('a', 'f', ci)
      tmp.add_range('A', 'F', ci)
    }
    "punct" | "p" | "punctuation" => {
      // Unicode General Category P (excludes ASCII Symbol chars $ + < = > ^ ` | ~)
      for
        c in [
          '!', '"', '#', '%', '&', '\'', '(', ')', '*', ',', '-', '.', '/', ':',
          ';', '?', '@', '[', '\\', ']', '_', '{', '}',
        ] {
        tmp.ascii[c.to_int()] = true
      }
      tmp.non_ascii = true
    }
    "graph" => {
      tmp.add_range(0x21, 0x7E, false)
      tmp.non_ascii = true
    }
    "print" => {
      tmp.add_range(0x20, 0x7E, false)
      tmp.non_ascii = true
    }
    "cntrl" => {
      tmp.add_range(0, 31, false)
      tmp.ascii[127] = true
      tmp.non_ascii = true // U+0080..U+009F C1 controls
    }
    _ =>
      match property_ranges(raw_name) {
        Some(ranges) => {
          let mut i = 0
          while i < ranges.length() {
            tmp.add_range(ranges[i], ranges[i + 1], ci)
            i += 2
          }
        }
        None => return false
      }
  }
  if neg {
    tmp.invert_in_place()
  }
  fc.union_in_place(tmp)
  true
}

///|
fn hex_val(c : Int32) -> Int32 {
  if c >= '0' && c <= '9' {
    c - '0'
  } else if c >= 'a' && c <= 'f' {
    c - 'a' + 10
  } else if c >= 'A' && c <= 'F' {
    c - 'A' + 10
  } else {
    -1
  }
}

///|
/// Parse a single-char escape starting AFTER the backslash (`i` points at the
/// escaped code unit). Returns `Some((cp, next_i))` for a single code point,
/// or `None` for shorthand classes/assertions/unknown escapes.
fn parse_char_escape(p : String, i : Int32) -> (Int32, Int32)? {
  let n = p.length()
  if i >= n {
    return None
  }
  let c = p.unsafe_get(i).to_int()
  match c {
    'n' => Some(('\n', i + 1))
    'r' => Some(('\r', i + 1))
    't' => Some(('\t', i + 1))
    'f' => Some((0x0C, i + 1))
    'v' => Some((0x0B, i + 1))
    'a' => Some((0x07, i + 1))
    'e' => Some((0x1B, i + 1))
    'x' =>
      if i + 2 < n {
        let h1 = hex_val(p.unsafe_get(i + 1).to_int())
        let h2 = hex_val(p.unsafe_get(i + 2).to_int())
        if h1 >= 0 && h2 >= 0 {
          Some((h1 * 16 + h2, i + 3))
        } else if h1 >= 0 {
          Some((h1, i + 2))
        } else {
          None
        }
      } else if i + 1 < n {
        let h1 = hex_val(p.unsafe_get(i + 1).to_int())
        if h1 >= 0 {
          Some((h1, i + 2))
        } else {
          None
        }
      } else {
        None
      }
    'u' =>
      if i + 1 < n && p.unsafe_get(i + 1) == '{' {
        let mut j = i + 2
        let mut val = 0
        let mut digits = 0
        while j < n && p.unsafe_get(j) != '}' {
          let h = hex_val(p.unsafe_get(j).to_int())
          if h < 0 {
            return None
          }
          val = val * 16 + h
          digits += 1
          j += 1
        }
        if j < n && digits > 0 {
          Some((val, j + 1))
        } else {
          None
        }
      } else if i + 4 < n {
        let h1 = hex_val(p.unsafe_get(i + 1).to_int())
        let h2 = hex_val(p.unsafe_get(i + 2).to_int())
        let h3 = hex_val(p.unsafe_get(i + 3).to_int())
        let h4 = hex_val(p.unsafe_get(i + 4).to_int())
        if h1 >= 0 && h2 >= 0 && h3 >= 0 && h4 >= 0 {
          Some((((h1 * 16 + h2) * 16 + h3) * 16 + h4, i + 5))
        } else {
          None
        }
      } else {
        None
      }
    _ =>
      // ASCII punctuation and whitespace are always literal when escaped.
      if c < 128 &&
        !((c >= 'a' && c <= 'z') ||
        (c >= 'A' && c <= 'Z') ||
        (c >= '0' && c <= '9')) {
        Some((c, i + 1))
      } else {
        None
      }
  }
}

///|
fn add_shorthand_escape(
  fc : FirstChars,
  p : String,
  i : Int32,
  ci : Bool,
  in_class : Bool,
) -> Int32? {
  let n = p.length()
  if i >= n {
    return None
  }
  let c = p.unsafe_get(i).to_int()
  match c {
    'd' => {
      fc.add_range('0', '9', false)
      fc.non_ascii = true
      Some(i + 1)
    }
    'D' => {
      let tmp = FirstChars::empty()
      tmp.add_range('0', '9', false)
      tmp.invert_in_place()
      fc.union_in_place(tmp)
      Some(i + 1)
    }
    's' => {
      fc.ascii[' '] = true
      fc.add_range(0x09, 0x0D, false)
      fc.non_ascii = true
      Some(i + 1)
    }
    'S' => {
      let tmp = FirstChars::empty()
      tmp.ascii[' '] = true
      tmp.add_range(0x09, 0x0D, false)
      tmp.invert_in_place()
      fc.union_in_place(tmp)
      Some(i + 1)
    }
    'w' => {
      fc.add_range('a', 'z', false)
      fc.add_range('A', 'Z', false)
      fc.add_range('0', '9', false)
      fc.ascii['_'] = true
      fc.non_ascii = true
      Some(i + 1)
    }
    'W' => {
      let tmp = FirstChars::empty()
      tmp.add_range('a', 'z', false)
      tmp.add_range('A', 'Z', false)
      tmp.add_range('0', '9', false)
      tmp.ascii['_'] = true
      tmp.invert_in_place()
      fc.union_in_place(tmp)
      Some(i + 1)
    }
    'h' => {
      fc.add_range('0', '9', false)
      fc.add_range('a', 'f', false)
      fc.add_range('A', 'F', false)
      Some(i + 1)
    }
    'H' => {
      let tmp = FirstChars::empty()
      tmp.add_range('0', '9', false)
      tmp.add_range('a', 'f', false)
      tmp.add_range('A', 'F', false)
      tmp.invert_in_place()
      fc.union_in_place(tmp)
      Some(i + 1)
    }
    'R' =>
      if in_class {
        None
      } else {
        fc.ascii['\n'] = true
        fc.ascii[0x0B] = true
        fc.ascii[0x0C] = true
        fc.ascii['\r'] = true
        fc.non_ascii = true
        Some(i + 1)
      }
    'p' | 'P' =>
      if i + 1 < n && p.unsafe_get(i + 1) == '{' {
        let mut j = i + 2
        while j < n && p.unsafe_get(j) != '}' {
          j += 1
        }
        if j < n {
          let name = p.unsafe_substring(start=i + 2, end=j)
          if add_unicode_property(fc, name, c == 'P', ci) {
            Some(j + 1)
          } else {
            None
          }
        } else {
          None
        }
      } else {
        None
      }
    _ => None
  }
}

///|
/// Parse a bracket character class starting at `i` (which points at `[`).
/// Returns `(FirstChars?, next_i)` where `None` means bail out safely to
/// wildcard, and `next_i < 0` means malformed/unterminated (abort whole parse).
fn parse_char_class(
  p : String,
  start : Int32,
  ci : Bool,
) -> (FirstChars?, Int32) {
  let n = p.length()
  let mut i = start + 1
  if i >= n {
    return (None, -1)
  }
  let mut negate = false
  if p.unsafe_get(i) == '^' {
    negate = true
    i += 1
  }
  let fc = FirstChars::empty()
  let mut unknown = false
  let mut first = true
  let mut prev_cp : Int32? = None
  while i < n {
    let c = p.unsafe_get(i).to_int()
    if c == ']' && !first {
      if unknown {
        return (None, i + 1)
      }
      if negate {
        fc.invert_in_place()
      }
      return (Some(fc), i + 1)
    }
    first = false
    // Character class intersection `&&` — skip to matching `]` and bail safely.
    if c == '&' && i + 1 < n && p.unsafe_get(i + 1) == '&' {
      unknown = true
      prev_cp = None
      i += 2
      continue
    }
    // Nested `[...]` or POSIX class `[:...:]`
    if c == '[' {
      if i + 1 < n && p.unsafe_get(i + 1) == ':' {
        let mut j = i + 2
        while j + 1 < n &&
              !(p.unsafe_get(j) == ':' && p.unsafe_get(j + 1) == ']') {
          j += 1
        }
        if j + 1 < n {
          let mut name = p.unsafe_substring(start=i + 2, end=j)
          let mut pneg = false
          if name.has_prefix("^") {
            pneg = true
            name = name.unsafe_substring(start=1, end=name.length())
          }
          if !add_posix_class(fc, name, pneg, ci) {
            unknown = true
          }
          prev_cp = None
          i = j + 2
          continue
        }
      }
      // Nested bracket expression: parse recursively to consume balanced `]`
      let (_, next_i) = parse_char_class(p, i, ci)
      if next_i < 0 {
        return (None, -1)
      }
      unknown = true
      prev_cp = None
      i = next_i
      continue
    }
    // Range `a-z`
    if c == '-' &&
      prev_cp is Some(lo) &&
      i + 1 < n &&
      p.unsafe_get(i + 1) != ']' {
      let mut hi_cp : Int32? = None
      let mut next_i = i + 1
      let next_c = p.unsafe_get(next_i).to_int()
      if next_c == '\\' {
        match parse_char_escape(p, next_i + 1) {
          Some((cp, ni)) => {
            hi_cp = Some(cp)
            next_i = ni
          }
          None =>
            if next_i + 1 < n && p.unsafe_get(next_i + 1) == 'b' {
              // Matches regex/ast.mbt range-end escape behavior (literal 'b').
              hi_cp = Some('b')
              next_i = next_i + 2
            } else {
              unknown = true
              next_i = next_i + 1
            }
        }
      } else if next_c >= 0xD800 && next_c <= 0xDBFF && next_i + 1 < n {
        hi_cp = Some(0x10000)
        next_i = next_i + 2
      } else {
        hi_cp = Some(next_c)
        next_i = next_i + 1
      }
      match hi_cp {
        Some(hi) => fc.add_range(lo, hi, ci)
        None => ()
      }
      prev_cp = None
      i = next_i
      continue
    }
    if c == '\\' {
      if i + 1 < n && p.unsafe_get(i + 1) == 'b' {
        fc.add_ascii(0x08, false)
        prev_cp = Some(0x08)
        i += 2
        continue
      }
      match parse_char_escape(p, i + 1) {
        Some((cp, ni)) => {
          fc.add_ascii(cp, ci)
          prev_cp = Some(cp)
          i = ni
          continue
        }
        None => ()
      }
      match add_shorthand_escape(fc, p, i + 1, ci, true) {
        Some(ni) => {
          prev_cp = None
          i = ni
          continue
        }
        None => {
          // Unknown escape inside class (e.g. octal \012 or \cX)
          unknown = true
          prev_cp = None
          i += 2
          continue
        }
      }
    }
    if c >= 0xD800 && c <= 0xDBFF && i + 1 < n {
      fc.non_ascii = true
      prev_cp = Some(0x10000)
      i += 2
    } else {
      fc.add_ascii(c, ci)
      prev_cp = Some(c)
      i += 1
    }
  }
  (None, -1)
}

///|
fn skip_ext_ws(p : String, start : Int32, ext : Bool) -> Int32 {
  if !ext {
    return start
  }
  let n = p.length()
  let mut i = start
  while i < n {
    let c = p.unsafe_get(i).to_int()
    if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == 0x0C || c == 0x0B {
      i += 1
    } else if c == '#' {
      while i < n && p.unsafe_get(i) != '\n' {
        i += 1
      }
    } else {
      break
    }
  }
  i
}

///|
/// Skip zero or more stacked quantifiers following an atom (matching
/// `regex/ast.mbt`'s `parse_quantifiers`, including Ruby's `{n}?` -> `(?:x{n})?`
/// and extended-mode whitespace/comments before quantifiers).
/// Returns `(nullable_by_quant, next_i)`.
fn parse_quantifiers(p : String, start : Int32, ext : Bool) -> (Bool, Int32) {
  let n = p.length()
  let mut i = start
  let mut any_zero = false
  while true {
    let q_pos = skip_ext_ws(p, i, ext)
    if q_pos >= n {
      break
    }
    let c = p.unsafe_get(q_pos).to_int()
    let (is_zero, fixed, after_q) = match c {
      '*' | '?' => (true, false, q_pos + 1)
      '+' => (false, false, q_pos + 1)
      '{' => {
        let mut j = q_pos + 1
        let mut min_val = 0
        let mut has_min = false
        while j < n {
          let d = p.unsafe_get(j).to_int()
          if d >= '0' && d <= '9' {
            min_val = min_val * 10 + (d - '0')
            has_min = true
            j += 1
          } else {
            break
          }
        }
        if j < n && p.unsafe_get(j) == '}' && has_min {
          (min_val == 0, true, j + 1)
        } else if j < n && p.unsafe_get(j) == ',' {
          j += 1
          let mut has_max = false
          while j < n {
            let d = p.unsafe_get(j).to_int()
            if d >= '0' && d <= '9' {
              has_max = true
              j += 1
            } else {
              break
            }
          }
          if j < n && p.unsafe_get(j) == '}' && (has_min || has_max) {
            (!has_min || min_val == 0, false, j + 1)
          } else {
            break
          }
        } else {
          break
        }
      }
      _ => break
    }
    if is_zero {
      any_zero = true
    }
    let mut next_i = after_q
    if next_i < n {
      let mod_c = p.unsafe_get(next_i)
      if mod_c == '?' && !fixed {
        next_i += 1
      } else if mod_c == '+' && c != '{' {
        next_i += 1
      }
    }
    i = next_i
  }
  (any_zero, i)
}

///|
/// Parse an alternation `seq1 | seq2 | ...` up to `)` (when `in_group` is true)
/// or end of string. Inline flag groups (`(?i)`, `(?x)`, `(?m)`) propagate into
/// subsequent `|` branches of the same enclosing group, matching `regex/ast.mbt`.
/// Returns `(FirstChars?, nullable, next_i)` with `next_i < 0` indicating bailout.
fn parse_alt(
  p : String,
  start : Int32,
  init_ci : Bool,
  init_dotall : Bool,
  init_ext : Bool,
  in_group : Bool,
) -> (FirstChars?, Bool, Int32) {
  let n = p.length()
  let mut acc : FirstChars? = Some(FirstChars::empty())
  let mut any_null = false
  let mut i = start
  let mut ci = init_ci
  let mut dotall = init_dotall
  let mut ext = init_ext
  while true {
    let (seq_fc, seq_null, next_i, next_ci, next_dot, next_ext) = parse_seq(
      p, i, ci, dotall, ext,
    )
    if next_i < 0 {
      return (None, true, -1)
    }
    ci = next_ci
    dotall = next_dot
    ext = next_ext
    any_null = any_null || seq_null
    acc = match (acc, seq_fc) {
      (Some(a), Some(b)) => {
        a.union_in_place(b)
        Some(a)
      }
      _ => None
    }
    i = next_i
    if i < n && p.unsafe_get(i) == '|' {
      i += 1
      continue
    }
    if in_group {
      if i < n && p.unsafe_get(i) == ')' {
        return (acc, any_null, i + 1)
      }
      return (None, true, -1)
    }
    return (acc, any_null, i)
  }
  (None, true, -1)
}

///|
fn parse_seq(
  p : String,
  start : Int32,
  init_ci : Bool,
  init_dotall : Bool,
  init_ext : Bool,
) -> (FirstChars?, Bool, Int32, Bool, Bool, Bool) {
  let n = p.length()
  let mut i = start
  let mut ci = init_ci
  let mut dotall = init_dotall
  let mut ext = init_ext
  let mut acc : FirstChars? = Some(FirstChars::empty())
  let mut all_null = true
  while i < n {
    let c = p.unsafe_get(i).to_int()
    if ext {
      if c == ' ' ||
        c == '\t' ||
        c == '\n' ||
        c == '\r' ||
        c == 0x0C ||
        c == 0x0B {
        i += 1
        continue
      }
      if c == '#' {
        while i < n && p.unsafe_get(i) != '\n' {
          i += 1
        }
        continue
      }
    }
    if c == '|' || c == ')' {
      break
    }
    let mut atom_fc : FirstChars? = None
    let mut atom_null = false
    let mut can_quant = true
    if c == '(' {
      if i + 1 < n && p.unsafe_get(i + 1) == '?' {
        if i + 2 >= n {
          return (None, true, -1, ci, dotall, ext)
        }
        let k = p.unsafe_get(i + 2).to_int()
        if k == ':' || k == '>' {
          let (g_fc, g_null, ni) = parse_alt(p, i + 3, ci, dotall, ext, true)
          if ni < 0 {
            return (None, true, -1, ci, dotall, ext)
          }
          atom_fc = g_fc
          atom_null = g_null
          i = ni
        } else if k == '=' || k == '!' {
          let (_, _, ni) = parse_alt(p, i + 3, ci, dotall, ext, true)
          if ni < 0 {
            return (None, true, -1, ci, dotall, ext)
          }
          atom_fc = Some(FirstChars::empty())
          atom_null = true
          i = ni
        } else if k == '#' {
          let mut j = i + 3
          while j < n {
            let ch = p.unsafe_get(j)
            if ch == '\\' && j + 1 < n {
              j += 2
            } else if ch == ')' {
              break
            } else {
              j += 1
            }
          }
          if j >= n {
            return (None, true, -1, ci, dotall, ext)
          }
          atom_fc = Some(FirstChars::empty())
          atom_null = true
          i = j + 1
        } else if k == '<' && i + 3 < n {
          let k2 = p.unsafe_get(i + 3).to_int()
          if k2 == '=' || k2 == '!' {
            let (_, _, ni) = parse_alt(p, i + 4, ci, dotall, ext, true)
            if ni < 0 {
              return (None, true, -1, ci, dotall, ext)
            }
            atom_fc = Some(FirstChars::empty())
            atom_null = true
            i = ni
          } else {
            let mut j = i + 3
            while j < n && p.unsafe_get(j) != '>' {
              j += 1
            }
            if j >= n {
              return (None, true, -1, ci, dotall, ext)
            }
            let (g_fc, g_null, ni) = parse_alt(p, j + 1, ci, dotall, ext, true)
            if ni < 0 {
              return (None, true, -1, ci, dotall, ext)
            }
            atom_fc = g_fc
            atom_null = g_null
            i = ni
          }
        } else if k == '\'' {
          let mut j = i + 3
          while j < n && p.unsafe_get(j) != '\'' {
            j += 1
          }
          if j >= n {
            return (None, true, -1, ci, dotall, ext)
          }
          let (g_fc, g_null, ni) = parse_alt(p, j + 1, ci, dotall, ext, true)
          if ni < 0 {
            return (None, true, -1, ci, dotall, ext)
          }
          atom_fc = g_fc
          atom_null = g_null
          i = ni
        } else if k == 'i' || k == 'm' || k == 'x' || k == '-' {
          let mut j = i + 2
          let mut n_ci = ci
          let mut n_dot = dotall
          let mut n_ext = ext
          let mut on = true
          let mut valid = true
          while j < n {
            let fc = p.unsafe_get(j).to_int()
            if fc == ':' || fc == ')' {
              break
            } else if fc == '-' {
              on = false
            } else if fc == 'i' {
              n_ci = on
            } else if fc == 'm' {
              n_dot = on
            } else if fc == 'x' {
              n_ext = on
            } else {
              valid = false
              break
            }
            j += 1
          }
          if !valid || j >= n {
            return (None, true, -1, ci, dotall, ext)
          }
          if p.unsafe_get(j) == ')' {
            ci = n_ci
            dotall = n_dot
            ext = n_ext
            atom_fc = Some(FirstChars::empty())
            atom_null = true
            can_quant = false
            i = j + 1
          } else {
            let (g_fc, g_null, ni) = parse_alt(
              p,
              j + 1,
              n_ci,
              n_dot,
              n_ext,
              true,
            )
            if ni < 0 {
              return (None, true, -1, ci, dotall, ext)
            }
            atom_fc = g_fc
            atom_null = g_null
            i = ni
          }
        } else {
          return (None, true, -1, ci, dotall, ext)
        }
      } else {
        let (g_fc, g_null, ni) = parse_alt(p, i + 1, ci, dotall, ext, true)
        if ni < 0 {
          return (None, true, -1, ci, dotall, ext)
        }
        atom_fc = g_fc
        atom_null = g_null
        i = ni
      }
    } else if c == '[' {
      let (cls_fc, ni) = parse_char_class(p, i, ci)
      if ni < 0 {
        return (None, true, -1, ci, dotall, ext)
      }
      atom_fc = cls_fc
      atom_null = false
      i = ni
    } else if c == '.' {
      if dotall {
        atom_fc = None
      } else {
        let fc = FirstChars::empty()
        fc.invert_in_place()
        fc.ascii['\n'] = false
        atom_fc = Some(fc)
      }
      atom_null = false
      i += 1
    } else if c == '^' || c == '$' {
      atom_fc = Some(FirstChars::empty())
      atom_null = true
      i += 1
    } else if c == '\\' {
      if i + 1 >= n {
        return (None, true, -1, ci, dotall, ext)
      }
      let e = p.unsafe_get(i + 1).to_int()
      match e {
        'A' | 'z' | 'Z' | 'b' | 'B' | 'G' | 'K' => {
          atom_fc = Some(FirstChars::empty())
          atom_null = true
          i += 2
        }
        '1' | '2' | '3' | '4' | '5' | '6' | '7' | '8' | '9' => {
          atom_fc = None
          atom_null = true
          i += 2
        }
        'k' => return (None, true, -1, ci, dotall, ext)
        _ =>
          match parse_char_escape(p, i + 1) {
            Some((cp, ni)) => {
              let fc = FirstChars::empty()
              fc.add_ascii(cp, ci)
              atom_fc = Some(fc)
              atom_null = false
              i = ni
            }
            None => {
              let fc = FirstChars::empty()
              match add_shorthand_escape(fc, p, i + 1, ci, false) {
                Some(ni) => {
                  atom_fc = Some(fc)
                  atom_null = false
                  i = ni
                }
                None => return (None, true, -1, ci, dotall, ext)
              }
            }
          }
      }
    } else if c >= 0xD800 && c <= 0xDBFF && i + 1 < n {
      let fc = FirstChars::empty()
      fc.non_ascii = true
      atom_fc = Some(fc)
      atom_null = false
      i += 2
    } else {
      let fc = FirstChars::empty()
      fc.add_ascii(c, ci)
      atom_fc = Some(fc)
      atom_null = false
      i += 1
    }
    if can_quant {
      let (q_null, ni) = parse_quantifiers(p, i, ext)
      if q_null {
        atom_null = true
      }
      i = ni
    }
    if all_null {
      acc = match (acc, atom_fc) {
        (Some(a), Some(b)) => {
          a.union_in_place(b)
          Some(a)
        }
        _ => None
      }
      if !atom_null {
        all_null = false
      }
    }
  }
  (acc, all_null, i, ci, dotall, ext)
}

///|
/// Compute a conservative `FirstChars` set for `pattern` under Ruby `flags`
/// (`i`, `m`, `x`). Returns `None` if the pattern is nullable, can match any
/// character, or uses a syntax construct we choose not to analyze.
fn compute_first_chars(pattern : String, flags : String) -> FirstChars? {
  let ci = flags.contains_char('i')
  let dotall = flags.contains_char('m')
  let ext = flags.contains_char('x')
  let (fc, nullable, next_i) = parse_alt(pattern, 0, ci, dotall, ext, false)
  if next_i != pattern.length() || nullable {
    return None
  }
  match fc {
    Some(s) if !s.is_all() => Some(s)
    _ => None
  }
}
