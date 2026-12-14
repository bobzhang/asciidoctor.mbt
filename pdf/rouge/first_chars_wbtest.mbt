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
