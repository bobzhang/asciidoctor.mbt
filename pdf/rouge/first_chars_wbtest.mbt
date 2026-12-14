///|
test "compute_first_chars basic literals and case folding" {
  let fc = compute_first_chars("foo|bar", "").unwrap()
  assert_true(fc.ascii['f'])
  assert_true(fc.ascii['b'])
  assert_false(fc.ascii['F'])
  assert_false(fc.ascii['x'])
  assert_false(fc.non_ascii)

  let fc_ci = compute_first_chars("foo", "i").unwrap()
  assert_true(fc_ci.ascii['f'])
  assert_true(fc_ci.ascii['F'])
  assert_false(fc_ci.ascii['g'])
  assert_true(fc_ci.non_ascii)
}

///|
test "compute_first_chars zero-width assertions and scoped flags" {
  // Leading lookbehind + rx() scoped flags
  let fc = compute_first_chars("(?<!\\.)(?-mix:def|end)\\b", "").unwrap()
  assert_true(fc.ascii['d'])
  assert_true(fc.ascii['e'])
  assert_false(fc.ascii['.'])
  assert_false(fc.ascii['a'])

  // Scoped case-insensitive group inside case-sensitive pattern
  let fc_scoped = compute_first_chars("(?i-mx:if|else)", "").unwrap()
  assert_true(fc_scoped.ascii['i'])
  assert_true(fc_scoped.ascii['I'])
  assert_true(fc_scoped.ascii['e'])
  assert_true(fc_scoped.ascii['E'])
  assert_false(fc_scoped.ascii['f'])

  // Extended mode with comments and whitespace
  let fc_x = compute_first_chars(" # comment\n  foo | bar", "x").unwrap()
  assert_true(fc_x.ascii['f'])
  assert_true(fc_x.ascii['b'])
  assert_false(fc_x.ascii[' '])
  assert_false(fc_x.ascii['#'])
}

///|
test "compute_first_chars negated classes and optional prefixes" {
  // Python horizontal whitespace: [^\S\n]+
  let fc = compute_first_chars("[^\\S\\n]+", "").unwrap()
  assert_true(fc.ascii[' '])
  assert_true(fc.ascii['\t'])
  assert_false(fc.ascii['\n'])
  assert_false(fc.ascii['a'])
  assert_true(fc.non_ascii)

  // Optional prefix unions with next atom
  let fc_opt = compute_first_chars("[+-]?[0-9]+", "").unwrap()
  assert_true(fc_opt.ascii['+'])
  assert_true(fc_opt.ascii['-'])
  assert_true(fc_opt.ascii['0'])
  assert_true(fc_opt.ascii['9'])
  assert_false(fc_opt.ascii['a'])

  // Nullable pattern returns None
  assert_true(compute_first_chars("a*", "") is None)
  assert_true(compute_first_chars("", "") is None)
  assert_true(compute_first_chars("\\b", "") is None)
  // Dotall wildcard returns None
  assert_true(compute_first_chars(".", "m") is None)
  // Non-dotall dot excludes newline
  let fc_dot = compute_first_chars(".", "").unwrap()
  assert_false(fc_dot.ascii['\n'])
  assert_true(fc_dot.ascii['a'])
}

///|
test "compute_first_chars posix and unicode properties" {
  let fc = compute_first_chars("[[:alpha:]_][[:alnum:]_]*", "").unwrap()
  assert_true(fc.ascii['a'])
  assert_true(fc.ascii['Z'])
  assert_true(fc.ascii['_'])
  assert_false(fc.ascii['0'])
  assert_false(fc.ascii['+'])
  assert_true(fc.non_ascii)

  // Negated \p{P} must NOT exclude ASCII symbols like `$` or `+`
  let fc_np = compute_first_chars("[^\\p{P}]", "").unwrap()
  assert_true(fc_np.ascii['$'])
  assert_true(fc_np.ascii['+'])
  assert_false(fc_np.ascii['.'])
  assert_true(fc_np.non_ascii)
}

///|
test "compute_first_chars inline flags across alternations and stacked quantifiers" {
  // Inline (?i) carries into later | branches
  let fc_alt_i = compute_first_chars("(?i)foo|bar", "").unwrap()
  assert_true(fc_alt_i.ascii['f'])
  assert_true(fc_alt_i.ascii['F'])
  assert_true(fc_alt_i.ascii['b'])
  assert_true(fc_alt_i.ascii['B'])

  // Inline (?x) carries into later | branches
  let fc_alt_x = compute_first_chars("(?x)a| b", "").unwrap()
  assert_true(fc_alt_x.ascii['a'])
  assert_true(fc_alt_x.ascii['b'])
  assert_false(fc_alt_x.ascii[' '])

  // Ruby stacked quantifiers: a{2}?b -> (?:a{2})?b, a{2}*b, a+*b
  for pat in ["a{2}?b", "a{2}*b", "a+*b"] {
    let fc = compute_first_chars(pat, "").unwrap()
    assert_true(fc.ascii['a'])
    assert_true(fc.ascii['b'])
    assert_false(fc.ascii['c'])
  }

  // Extended-mode whitespace before quantifier
  let fc_x_q = compute_first_chars("a ?b", "x").unwrap()
  assert_true(fc_x_q.ascii['a'])
  assert_true(fc_x_q.ascii['b'])

  // Quantified comment group
  let fc_cmt = compute_first_chars("(?#c)?a", "").unwrap()
  assert_true(fc_cmt.ascii['a'])
  assert_false(fc_cmt.ascii['?'])
}

///|
test "compute_first_chars non-ascii case folding, linebreak, cntrl, and range-end \\b" {
  // U+212A Kelvin sign folds to k/K; U+017F long s folds to s/S
  let fc_k = compute_first_chars("\\u212A", "i").unwrap()
  assert_true(fc_k.ascii['k'])
  assert_true(fc_k.ascii['K'])
  assert_true(fc_k.non_ascii)

  let fc_s = compute_first_chars("[\\u0100-\\u017F]", "i").unwrap()
  assert_true(fc_s.ascii['s'])
  assert_true(fc_s.ascii['S'])
  assert_true(fc_s.non_ascii)

  // \R includes \v (0x0B) and \f (0x0C) in addition to \r and \n
  let fc_r = compute_first_chars("\\R", "").unwrap()
  assert_true(fc_r.ascii['\n'])
  assert_true(fc_r.ascii['\r'])
  assert_true(fc_r.ascii[0x0B])
  assert_true(fc_r.ascii[0x0C])
  assert_true(fc_r.non_ascii)

  // cntrl includes C1 controls (non_ascii = true)
  let fc_cntrl = compute_first_chars("[[:cntrl:]]", "").unwrap()
  assert_true(fc_cntrl.non_ascii)
  let fc_pcntrl = compute_first_chars("\\p{Cntrl}", "").unwrap()
  assert_true(fc_pcntrl.non_ascii)

  // Range-end \b matches engine's literal 'b'
  let fc_rb = compute_first_chars("[\\t-\\b]", "").unwrap()
  assert_true(fc_rb.ascii['\t'])
  assert_true(fc_rb.ascii['a'])
  assert_true(fc_rb.ascii['b'])
}
