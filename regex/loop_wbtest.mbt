///|
/// Result of one search in the differential loop test: the offsets (or "none"
/// or "timeout") and the steps it used.
fn loop_probe(re : Regex, input : String, start : Int32) -> String {
  let vm = re.acquire(input)
  defer re.release(vm)
  let before = vm.fuel
  let result = re.find_with(vm, start) catch {
    RegexTimeout(_) => return "timeout steps=\{before - vm.fuel}"
  }
  // the matcher is left clean for the next attempt (see `Regex::try_at`)
  if vm.caps.iter().any(c => c != -1) || vm.regs.iter().any(r => r != -1) {
    return "dirty matcher state"
  }
  let result = match result {
    Some(m) => {
      let sb = StringBuilder()
      for o in m.offsets {
        sb.write_string("\{o} ")
      }
      sb.to_string()
    }
    None => "none"
  }
  "\{result} steps=\{before - vm.fuel}"
}

///|
test "Star loops behave exactly like their Split expansion" {
  let patterns = [
    ("a*", ""),
    ("a*?", ""),
    ("(.*)$", ""),
    ("(.*)(.)", ""),
    ("([^a]*)(.)b", ""),
    ("(.*?)(.)$", ""),
    (".*?b", ""),
    ("(.*?)(b+)", ""),
    ("^[ \\t]*(-|\\*\\**|\\u2022)[ \\t]+(.*)$", ""),
    ("(\\S|\\S.*?\\S)_", ""),
    ("x[^x]*x", ""),
    ("[\\p{Alpha}]*\\d", ""),
    ("(a).*\\1", ""),
    ("(?<=a.)b", ""),
    ("(?=.*c)a", ""),
    ("(?!.*?z).+", ""),
    ("(?>.*)b", ""),
    (".*", "m"),
    ("[ab]*?c", "i"),
    ("😀*b", ""),
    ("(?:😀)*b", ""),
    ("[😀a]*b", ""),
    ("x\\s*", ""),
    ("[^😀]*b", ""),
    (".*.*.*=", ""),
    ("(a|b.*)*c", ""),
  ]
  let lead = "😀".unsafe_substring(start=0, end=1)
  let trail = "😀".unsafe_substring(start=1, end=2)
  let inputs = [
    "",
    "a",
    "aaab",
    "b",
    "- item text",
    "  * nested item\nnext",
    "x_y_ foo_",
    "xax xbx",
    "abc123",
    "aaa",
    "ab\nab",
    "cab",
    "a😀😀b",
    "😀b" + lead,
    trail + "a" + lead + "b",
    "a" + trail + "😀" + lead + lead + "b",
    "zzz",
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "ABcC",
  ]
  for p in patterns {
    let (src, flags) = p
    for limit in [0, 40] {
      let with_star = compile_with(src, flags, limit, true) catch {
        RegexError(message~, ..) => fail("/\{src}/: \{message}")
      }
      let without = compile_with(src, flags, limit, false)
      assert_true(with_star.prog.length() == without.prog.length())
      for input in inputs {
        for start in 0..<=input.length() {
          let a = loop_probe(with_star, input, start)
          let b = loop_probe(without, input, start)
          if a != b {
            fail(
              "/\{src}/\{flags} (limit \{limit}) on \{input.escape()} from \{start}: \{a} vs \{b}",
            )
          }
        }
      }
    }
  }
}

///|
test "lead unit sets only skip starts that cannot match" {
  let patterns = [
    "(^|[^\\p{Word};:}])(?:\\[([^\\[\\]]+)\\])?\\*(\\S|\\S.*?\\S)\\*(?!\\p{Word})",
    "(^|[^\\p{Word};:\"'`}])(?:\\[([^\\[\\]]+)\\])?`(\\S|\\S.*?\\S)`(?![\\p{Word}\"'`])",
    "\\\\?(?:\\[([^\\[\\]]+)\\])?\\*\\*(.+?)\\*\\*", "(?:x|yz)?[ab]c", ".?.?(?:[ab]|c)d",
    "(?<=\\w)(?:[#_])x", "\\K?[\\[#](.)", "😀?[ab]",
  ]
  let lead = "😀".unsafe_substring(start=0, end=1)
  let inputs = [
    "",
    "*a*",
    "x *strong* y",
    "[role]*b* and **c**",
    "a`b` `c`d `[x]`e`",
    "ya\\**z**",
    "xac ybc yzbc zac",
    "abcd cd ...d",
    "a#x _x b_x",
    "[1#2",
    "😀a😀b",
    "*" + lead + "*",
    "*" + lead + "a*",
  ]
  for p in patterns {
    let re = compile_with(p, "m", 0, true) catch {
      RegexError(message~, ..) => fail("/\{p}/: \{message}")
    }
    let plain = { ..re, lead_units: None, pool: [], }
    for input in inputs {
      for start in 0..<=input.length() {
        // step counts differ (fewer attempts); the outcome must not
        let a = loop_probe(re, input, start)
        let b = loop_probe(plain, input, start)
        let a = a[:a.find(" steps=").unwrap_or(a.length())].to_owned()
        let b = b[:b.find(" steps=").unwrap_or(b.length())].to_owned()
        if a != b {
          fail("/\{p}/ on \{input.escape()} from \{start}: \{a} vs \{b}")
        }
      }
    }
  }
  // the quote patterns do get a lead set
  let q = compile_with(patterns[0], "m", 0, true)
  assert_true(q.lead_units is Some(_))
}

///|
test "multi-char and supplementary lead literals match plain search" {
  let patterns = [
    "a{3,}b", ".aa", ".😀b", "😀b", "\\\\?(&)amp;([a-z]+)", "(?:https?|ftp)(://)\\S+",
    "(?:x|yz)?[ab]cd", "(?>foo)bar", "\\K(?:--)(.+)",
  ]
  let lead_surr = "😀".unsafe_substring(start=0, end=1)
  let inputs = [
    "",
    "aaaab",
    "aab aaab aaaaab",
    "😀aa",
    "x😀aa😀b",
    "😀a😀b",
    lead_surr + "😀b",
    "&amp;lt \\&amp;gt",
    "see https://example.com and ftp://a",
    "xacd ybcd yzbcd",
    "foobar",
    "a--b --c",
  ]
  for p in patterns {
    let re = compile_with(p, "m", 0, true) catch {
      RegexError(message~, ..) => fail("/\{p}/: \{message}")
    }
    assert_true(re.lead is Some(_))
    let plain = { ..re, lead: None, lead_units: None, pool: [], }
    for input in inputs {
      for start in 0..<=input.length() {
        let a = loop_probe(re, input, start)
        let b = loop_probe(plain, input, start)
        let a = a[:a.find(" steps=").unwrap_or(a.length())].to_owned()
        let b = b[:b.find(" steps=").unwrap_or(b.length())].to_owned()
        if a != b {
          fail("/\{p}/ on \{input.escape()} from \{start}: \{a} vs \{b}")
        }
      }
    }
  }
}
