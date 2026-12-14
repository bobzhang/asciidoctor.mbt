///|
/// A compiled regular expression using Ruby (Onigmo) syntax and semantics,
/// operating on UTF-16 strings with absolute code-unit offsets.
///
/// Semantics follow Ruby: `^`/`$` are always line anchors, the `m` flag makes
/// `.` match newlines (dot-all), `\w`/`\d`/`\s` are ASCII-only while `\b` and
/// `\p{Word}` are Unicode-aware, and an unset group never matches a backreference.
/// Matching works on code points: a match never starts or ends inside a
/// surrogate pair, even though offsets are reported in UTF-16 code units.
///
/// Each search operation runs under a step budget (see `compile`); the `try_*`
/// methods raise `RegexTimeout` when it is exhausted, the other methods abort.
pub struct Regex {
  source : String
  priv prog : FixedArray[Inst]
  priv classes : FixedArray[CharClass]
  priv sub_starts : FixedArray[Int32]
  priv ncaps : Int32
  priv nregs : Int32
  priv names : Map[String, Int32]
  priv anchor : Anchor
  priv first : FirstSet?
  priv required : FixedArray[Int32]
  priv lead : (String, Int32, Int32)?
  priv lead_units : (FixedArray[Bool], Int32, Int32)? // when `lead` is None
  priv step_limit : Int32
  // idle matchers, reused by later search operations (see `acquire`)
  priv pool : Array[Vm]
}

///|
/// Raised when a search exceeds its backtracking step budget (the analogue of
/// Ruby's `Regexp::TimeoutError`). `limit` is the budget that was exhausted.
#derive(Debug)
pub suberror RegexTimeout {
  RegexTimeout(pattern~ : String, limit~ : Int32)
}

///|
pub extend RegexTimeout with Debug::{to_repr}

///|
/// Minimum step budget of one search operation.
const STEP_FLOOR = 10_000_000

///|
/// Budget cap (keeps the counter within 32 bits).
const STEP_CAP = 0x7FFF_0000

///|
/// The step budget of a search operation over `len` code units.
///
/// The default is `10M + (len + 1) * (len + 16 * program size)`: a scan costs
/// about `len * program size` steps and quadratic backtracking (which Ruby
/// completes, if slowly) about `len * len`, so both fit with ample headroom,
/// while exponential blowups exhaust it quickly. On the Asciidoctor corpus
/// the worst search used under 50 steps per code unit.
fn Regex::step_limit_for(self : Regex, len : Int32) -> Int32 {
  if self.step_limit > 0 {
    return self.step_limit
  }
  let n = len.to_int64() + 1L
  let limit = STEP_FLOOR.to_int64() +
    n * (n + 16L * self.prog.length().to_int64())
  if limit >= STEP_CAP.to_int64() {
    STEP_CAP
  } else {
    limit.to_int()
  }
}

///|
/// The pattern source in Ruby literal form, e.g. `/a+/`.
pub fn Regex::to_string(self : Regex) -> String {
  "/\{self.source}/"
}

///|
/// Compiles `pattern`. `flags` may contain Ruby's options: `m` (dot-all),
/// `i` (ignore case, using Unicode simple case folding; multi-character folds
/// such as `ß` = `ss` are not supported) and `x` (extended: whitespace and
/// `#` comments outside classes are ignored). Any other flag is an error.
/// The inline forms `(?imx-imx)` and `(?imx-imx:...)` are supported too.
///
/// `step_limit` bounds the backtracking work of each search operation (a
/// step is one branch or one sub-match); 0 selects the default, which is
/// generous (10M steps plus roughly the square of the input length, see
/// `step_limit_for`) so that it only trips on catastrophic backtracking.
///
/// Patterns that Onigmo rejects, or that would exceed internal limits
/// (group nesting beyond 256, programs beyond 1M instructions), raise
/// `RegexError`.
///
/// ```mbt check
/// test {
///   let re = @regex.compile("(\\w+)@(\\w+)")
///   guard re.find("mail: joe@example") is Some(m) else { fail("no match") }
///   debug_inspect(m.group(2), content="Some(\"example\")")
///   inspect(@regex.compile("HELLO", flags="i").matches("hello"), content="true")
/// }
/// ```
pub fn compile(
  pattern : String,
  flags~ : String = "",
  step_limit~ : Int32 = 0,
) -> Regex raise RegexError {
  compile_with(pattern, flags, step_limit, true)
}

///|
/// `compile`; `loops` selects the `Star` instruction for one-character loops
/// (false only in tests, which check that both programs behave identically).
fn compile_with(
  pattern : String,
  flags : String,
  step_limit : Int32,
  loops : Bool,
) -> Regex raise RegexError {
  let mut dotall = false
  let mut icase = false
  let mut extended = false
  for ch in flags {
    match ch {
      'm' => dotall = true
      'i' => icase = true
      'x' => extended = true
      _ =>
        raise RegexError(
          pattern~,
          pos=0,
          message="unknown regexp option: \{ch}",
        )
    }
  }
  let (node, ncaps, names) = parse_pattern(pattern, dotall, icase, extended)
  let c : Compiler = {
    prog: [],
    classes: [],
    sub_nodes: [],
    sub_starts: [],
    nregs: 0,
    names,
    pattern,
    loops,
  }
  c.compile(node)
  c.emit(SubEnd) |> ignore
  // sub-programs may themselves register more sub-programs
  let mut i = 0
  while i < c.sub_nodes.length() {
    c.sub_starts.push(c.pc())
    c.compile(c.sub_nodes[i])
    c.emit(SubEnd) |> ignore
    i += 1
  }
  let (first, is_nullable) = first_info(node)
  let anchor = leading_anchor(node)
  let lead = if anchor == NoAnchor { lead_literal(node) } else { None }
  let req = required_units(node)
  let filtered_req = match lead {
    Some((needle, _, _)) =>
      req.filter(u => {
        for i in 0..<needle.length() {
          if needle.unsafe_get(i).to_int() == u {
            return false
          }
        }
        true
      })
    None => req
  }
  filtered_req.sort_by((a, b) => unit_rarity(b) - unit_rarity(a))
  {
    source: pattern,
    prog: FixedArray::from_array(c.prog),
    classes: FixedArray::from_array(c.classes),
    sub_starts: FixedArray::from_array(c.sub_starts),
    ncaps,
    nregs: c.nregs,
    names,
    anchor,
    first: if is_nullable {
      None
    } else {
      first
    },
    required: FixedArray::from_array(filtered_req),
    lead,
    lead_units: if anchor == NoAnchor && lead is None {
      lead_set(node)
    } else {
      None
    },
    step_limit: if step_limit > 0 {
      step_limit
    } else {
      0
    },
    pool: [],
  }
}

///|
/// Like `compile` but aborts on an invalid pattern. Intended for literal patterns.
pub fn re(
  pattern : String,
  flags~ : String = "",
  step_limit~ : Int32 = 0,
) -> Regex {
  compile(pattern, flags~, step_limit~) catch {
    RegexError(message~, pos~, ..) =>
      abort("invalid regex /\{pattern}/ at \{pos}: \{message}")
  }
}

///|
/// Number of capture groups.
pub fn Regex::group_count(self : Regex) -> Int32 {
  self.ncaps
}

///|
/// Result of a successful match.
pub struct MatchData {
  input : String
  priv offsets : FixedArray[Int32]
  priv names : Map[String, Int32]
}

///|
/// All groups (including group 0) as optional strings.
pub fn MatchData::groups(self : MatchData) -> Array[String?] {
  Array::makei(self.offsets.length() / 2, i => self.group(i))
}

///|
/// Captured text of group `i` (0 = whole match), or None if the group did not participate.
pub fn MatchData::group(self : MatchData, i : Int32) -> String? {
  if 2 * i + 1 >= self.offsets.length() {
    return None
  }
  let s = self.offsets[2 * i]
  let e = self.offsets[2 * i + 1]
  if s < 0 || e < 0 {
    None
  } else {
    Some(self.input.unsafe_substring(start=s, end=e))
  }
}

///|
/// Captured text of group `i`, or "" if it did not participate.
pub fn MatchData::at(self : MatchData, i : Int32) -> String {
  self.group(i).unwrap_or("")
}

///|
/// Whether group `i` participated in the match.
pub fn MatchData::has(self : MatchData, i : Int32) -> Bool {
  2 * i + 1 < self.offsets.length() && self.offsets[2 * i] >= 0
}

///|
/// Text of a named group.
pub fn MatchData::named(self : MatchData, name : String) -> String? {
  match self.names.get(name) {
    Some(i) => self.group(i)
    None => None
  }
}

///|
/// Whether the pattern has named groups.
pub fn MatchData::has_names(self : MatchData) -> Bool {
  !self.names.is_empty()
}

///|
/// Start offset of group `i` (-1 if unset).
pub fn MatchData::begin(self : MatchData, i~ : Int32 = 0) -> Int32 {
  self.offsets[2 * i]
}

///|
/// End offset of group `i` (-1 if unset).
pub fn MatchData::end(self : MatchData, i~ : Int32 = 0) -> Int32 {
  self.offsets[2 * i + 1]
}

///|
/// The whole matched text.
pub fn MatchData::matched(self : MatchData) -> String {
  self.input.unsafe_substring(start=self.offsets[0], end=self.offsets[1])
}

///|
/// Text before the match.
pub fn MatchData::pre_match(self : MatchData) -> String {
  self.input.unsafe_substring(start=0, end=self.offsets[0])
}

///|
/// Text after the match.
pub fn MatchData::post_match(self : MatchData) -> String {
  self.input.unsafe_substring(start=self.offsets[1], end=self.input.length())
}

///|
/// Number of groups including group 0.
pub fn MatchData::size(self : MatchData) -> Int32 {
  self.offsets.length() / 2
}

///|
fn Regex::timeout(self : Regex, vm : Vm) -> RegexTimeout {
  RegexTimeout(pattern=self.source, limit=vm.limit)
}

///|
/// Aborts on an exhausted step budget (for the non-raising API).
fn[T] timeout_abort(err : RegexTimeout) -> T {
  let RegexTimeout(pattern~, limit~) = err
  abort("regex /\{pattern}/ exceeded its step limit (\{limit} steps)")
}

///|
/// Tries a match starting exactly at `pos` (a code point boundary).
fn Regex::try_at(
  self : Regex,
  vm : Vm,
  pos : Int32,
) -> MatchData? raise RegexTimeout {
  // Invariant: `caps` and `regs` are all -1 between attempts (and in pooled
  // matchers). A failed run backtracks through every recorded change, so it
  // leaves them as it found them; a successful one is cleaned up here; a
  // matcher that timed out is not reused.
  let e = vm.run(0, pos, -1)
  if e >= 0 {
    let offsets = vm.caps.copy()
    vm.caps.fill(-1)
    if vm.regs.length() > 0 {
      vm.regs.fill(-1)
    }
    // group 0's start is only set in advance by \K
    if offsets[0] < 0 {
      offsets[0] = pos
    }
    offsets[1] = e
    Some({ input: vm.input, offsets, names: self.names, })
  } else if vm.timed_out {
    raise self.timeout(vm)
  } else {
    None
  }
}

///|
/// Matches only at `pos`, as if the text began there: what Ruby's
/// `StringScanner#scan` sees (without `fixed_anchor`), `s[pos:]` as the
/// whole string, so `\A` and `^` match at `pos`, `\b` sees no character
/// before it and lookbehind cannot look before it; without copying the
/// rest of the text. Offsets stay those of `s`. Raises `RegexTimeout` when
/// the step budget runs out.

///|
/// Whether a match can start at `pos` of `s` (bounds, surrogate boundary, and
/// first-unit prefilter).
fn Regex::can_start_at(self : Regex, s : String, pos : Int32) -> Bool {
  let len = s.length()
  if pos < 0 || pos > len {
    return false
  }
  match self.first {
    Some(first) => {
      if pos == len {
        return false
      }
      let c = s.unsafe_get(pos).to_int()
      if c < 128 {
        first.ascii.unsafe_get(c)
      } else {
        first.non_ascii && !splits_pair(s, pos)
      }
    }
    None => !splits_pair(s, pos)
  }
}

///|
pub fn Regex::try_scan_at(
  self : Regex,
  s : String,
  pos : Int32,
) -> MatchData? raise RegexTimeout {
  if !self.can_start_at(s, pos) {
    return None
  }
  let vm = self.acquire(s, use_req=false)
  vm.base = pos
  vm.search_start = pos
  let m = self.try_at(vm, pos) catch {
    RegexTimeout(pattern~, limit~) => {
      self.release(vm)
      raise RegexTimeout(pattern~, limit~)
    }
  }
  self.release(vm)
  m
}

///|
/// Like `match_at`, but raises `RegexTimeout` when the step budget runs out.
pub fn Regex::try_match_at(
  self : Regex,
  s : String,
  pos : Int32,
) -> MatchData? raise RegexTimeout {
  if (self.anchor == TextStart && pos != 0) || !self.can_start_at(s, pos) {
    return None
  }
  let vm = self.acquire(s, use_req=false)
  vm.search_start = pos
  let m = self.try_at(vm, pos) catch {
    RegexTimeout(pattern~, limit~) => {
      self.release(vm)
      raise RegexTimeout(pattern~, limit~)
    }
  }
  self.release(vm)
  m
}

///|
/// Matches only at position `pos` (like Ruby's `\G`-anchored match). There is
/// no match at an offset inside a surrogate pair.
pub fn Regex::match_at(self : Regex, s : String, pos : Int32) -> MatchData? {
  self.try_match_at(s, pos) catch {
    e => timeout_abort(e)
  }
}

///|
/// Whether a match can start at `pos` according to the first-unit prefilter.
fn FirstSet::admits(self : FirstSet, s : String, pos : Int32) -> Bool {
  let c = s.unsafe_get(pos).to_int()
  if c < 128 {
    self.ascii.unsafe_get(c)
  } else {
    self.non_ascii && !splits_pair(s, pos)
  }
}

///|
/// One-unit strings for the ASCII range (needles for `find_unit`).
let ascii_units : FixedArray[String] = FixedArray::makei(128, i => {
  Int32::unsafe_to_char(i).to_string()
})

///|
/// Offset of the first code unit `u` at or after `from`, or `s.length()` if
/// there is none (`from` itself when `from >= s.length()`). ASCII units use the
/// core library's vectorized search.
fn find_unit(s : String, from : Int32, u : Int32) -> Int32 {
  let len = s.length()
  if from >= len {
    return from
  }
  if u < 128 {
    match raw_view(s, from, s.length()).find(ascii_units[u]) {
      Some(i) => from + i
      None => len
    }
  } else {
    let mut i = from
    while i < len && s.unsafe_get(i).to_int() != u {
      i += 1
    }
    i
  }
}

///|
/// Offset of the first occurrence of `needle` at or after `from`, or
/// `s.length()` if there is none. Uses the core library's vectorized search
/// for both ASCII, non-ASCII, and multi-unit literals.
fn find_str(s : String, from : Int32, needle : String) -> Int32 {
  let len = s.length()
  if from >= len || from + needle.length() > len {
    return len
  }
  match raw_view(s, from, len).find(needle) {
    Some(i) => from + i
    None => len
  }
}

///|
/// Finds the first match starting at a code point boundary at or after `start`.
fn Regex::find_with(
  self : Regex,
  vm : Vm,
  start : Int32,
) -> MatchData? raise RegexTimeout {
  let s = vm.input
  let len = s.length()
  // an offset inside a surrogate pair means the next code point boundary
  let start = if splits_pair(s, start) { start + 1 } else { start }
  vm.search_start = start
  // prefilter: every required code unit must occur at or after `start`.
  // Successive searches of one operation start at increasing offsets, so a
  // previous scan that started at or before `start` and found the unit at or
  // after it still gives the first occurrence (or its absence).
  let required = self.required
  for k in 0..<required.length() {
    let from = vm.req_from[k]
    let at = if from >= 0 && from <= start && vm.req_at[k] >= start {
      vm.req_at[k]
    } else {
      let i = find_unit(s, start, required[k])
      vm.req_from[k] = start
      vm.req_at[k] = i
      i
    }
    if at >= len {
      return None
    }
  }
  match self.anchor {
    TextStart =>
      return if start == 0 && self.can_start_at(s, 0) {
        self.try_at(vm, 0)
      } else {
        None
      }
    LineStart => {
      let mut pos = start
      while pos <= len {
        if pos == 0 || s.unsafe_get(pos - 1) == '\n' {
          let possible = match self.first {
            Some(first) => pos < len && first.admits(s, pos)
            None => true
          }
          if possible {
            match self.try_at(vm, pos) {
              Some(m) => return Some(m)
              None => ()
            }
          }
        }
        // advance to next line start
        pos = find_unit(s, pos, '\n') + 1
      }
      return None
    }
    NoAnchor => ()
  }
  let mut pos = start
  match self.lead {
    Some((needle, min_off, max_off)) => {
      // jump from one occurrence of the literal substring to the next; only
      // starts within [q - max_off, q - min_off] can place the literal at q.
      while true {
        let q = find_str(s, pos + min_off, needle)
        if q >= len {
          return None
        }
        let from = if q - max_off > pos { q - max_off } else { pos }
        let to = q - min_off
        let mut st = from
        while st <= to {
          let possible = match self.first {
            Some(first) => first.admits(s, st)
            None => !splits_pair(s, st)
          }
          if possible {
            match self.try_at(vm, st) {
              Some(m) => return Some(m)
              None => ()
            }
          }
          st += 1
        }
        pos = to + 1
      }
      return None
    }
    None => ()
  }
  match self.lead_units {
    Some((units, min_off, max_off)) => {
      // as above, jumping between occurrences of any of the (ASCII) units
      while true {
        let mut q = pos + min_off
        while q < len {
          let c = s.unsafe_get(q).to_int()
          if c < 128 && units[c] {
            break
          }
          q += 1
        }
        if q >= len {
          return None
        }
        let from = if q - max_off > pos { q - max_off } else { pos }
        let to = q - min_off
        let mut st = from
        while st <= to {
          let possible = match self.first {
            Some(first) => first.admits(s, st)
            None => !splits_pair(s, st)
          }
          if possible {
            match self.try_at(vm, st) {
              Some(m) => return Some(m)
              None => ()
            }
          }
          st += 1
        }
        pos = to + 1
      }
      return None
    }
    None => ()
  }
  match self.first {
    Some(first) => {
      // (the hottest loop of every search: `admits`, inlined)
      let ascii = first.ascii
      let non_ascii = first.non_ascii
      while pos < len {
        let c = s.unsafe_get(pos).to_int()
        if (if c < 128 { ascii[c] } else { non_ascii && !splits_pair(s, pos) }) {
          match self.try_at(vm, pos) {
            Some(m) => return Some(m)
            None => ()
          }
        }
        pos += 1
      }
    }
    None =>
      while pos <= len {
        if !splits_pair(s, pos) {
          match self.try_at(vm, pos) {
            Some(m) => return Some(m)
            None => ()
          }
        }
        pos += 1
      }
  }
  None
}

///|
/// Like `find`, but raises `RegexTimeout` when the step budget runs out.
pub fn Regex::try_find(
  self : Regex,
  s : String,
  start~ : Int32 = 0,
) -> MatchData? raise RegexTimeout {
  if start < 0 || start > s.length() {
    return None
  }
  if self.anchor == TextStart && (start != 0 || !self.can_start_at(s, 0)) {
    return None
  }
  let vm = self.acquire(s)
  let m = self.find_with(vm, start) catch {
    RegexTimeout(pattern~, limit~) => {
      self.release(vm)
      raise RegexTimeout(pattern~, limit~)
    }
  }
  self.release(vm)
  m
}

///|
/// Finds the first match at or after `start` (Ruby's `String#match(re, start)`).
/// A `start` inside a surrogate pair is rounded up to the next code point.
pub fn Regex::find(self : Regex, s : String, start~ : Int32 = 0) -> MatchData? {
  self.try_find(s, start~) catch {
    e => timeout_abort(e)
  }
}

///|
/// Whether the pattern matches anywhere in `s` (Ruby's `match?`).
pub fn Regex::matches(self : Regex, s : String) -> Bool {
  self.find(s) is Some(_)
}

///|
/// Width of the code point at `pos` (1 or 2).
fn cp_width(s : String, pos : Int32) -> Int32 {
  let c = s[pos].to_int()
  if c >= 0xD800 && c <= 0xDBFF && pos + 1 < s.length() {
    let d = s[pos + 1].to_int()
    if d >= 0xDC00 && d <= 0xDFFF {
      return 2
    }
  }
  1
}

///|
/// Like `find_all`, but raises `RegexTimeout` when the step budget (shared by
/// the whole scan) runs out.
pub fn Regex::try_find_all(
  self : Regex,
  s : String,
) -> Array[MatchData] raise RegexTimeout {
  let vm = self.acquire(s)
  let out = self.find_all_with(vm) catch {
    RegexTimeout(pattern~, limit~) => {
      self.release(vm)
      raise RegexTimeout(pattern~, limit~)
    }
  }
  self.release(vm)
  out
}

///|
/// (Matchers are released explicitly rather than with `defer`, which would
/// allocate a closure environment per operation.)
fn Regex::find_all_with(
  self : Regex,
  vm : Vm,
) -> Array[MatchData] raise RegexTimeout {
  let s = vm.input
  let out = []
  let len = s.length()
  let mut pos = 0
  while pos <= len {
    match self.find_with(vm, pos) {
      None => break
      Some(m) => {
        out.push(m)
        let e = m.end()
        pos = if e == m.begin() {
          if e >= len {
            break
          }
          e + cp_width(s, e)
        } else {
          e
        }
      }
    }
  }
  out
}

///|
/// All successive non-overlapping matches (Ruby's `scan`).
pub fn Regex::find_all(self : Regex, s : String) -> Array[MatchData] {
  self.try_find_all(s) catch {
    e => timeout_abort(e)
  }
}

///|
/// Like `replace` (or `replace_first` when `once` is true), but raises
/// `RegexTimeout` when the step budget (shared by the whole operation) runs out.
pub fn Regex::try_replace(
  self : Regex,
  s : String,
  f : (MatchData) -> String,
  once~ : Bool = false,
) -> String raise RegexTimeout {
  let vm = self.acquire(s)
  let out = self.replace_with(vm, f, once) catch {
    RegexTimeout(pattern~, limit~) => {
      self.release(vm)
      raise RegexTimeout(pattern~, limit~)
    }
  }
  self.release(vm)
  out
}

///|
fn Regex::replace_with(
  self : Regex,
  vm : Vm,
  f : (MatchData) -> String,
  once : Bool,
) -> String raise RegexTimeout {
  let s = vm.input
  let len = s.length()
  let mut pos = 0
  let mut last = 0
  // the pieces of the result, joined once at the end (sized exactly); an
  // input without a match is returned as is
  let parts : Array[StringView] = []
  while pos <= len {
    match self.find_with(vm, pos) {
      None => break
      Some(m) => {
        let b = m.begin()
        let e = m.end()
        parts.push(raw_view(s, last, b))
        parts.push(f(m))
        if once {
          last = e
          break
        }
        if e == b {
          if e >= len {
            last = e
            break
          }
          let w = cp_width(s, e)
          pos = e + w
          // the skipped character stays with the text that follows
          last = e
        } else {
          pos = e
          last = e
        }
      }
    }
  }
  if parts.is_empty() {
    s
  } else {
    parts.push(raw_view(s, last, len))
    parts.join("")
  }
}

///|
/// Replaces every match with the result of `f` (Ruby's `gsub` with a block).
pub fn Regex::replace(
  self : Regex,
  s : String,
  f : (MatchData) -> String,
) -> String {
  self.try_replace(s, f) catch {
    e => timeout_abort(e)
  }
}

///|
/// Replaces the first match with the result of `f` (Ruby's `sub` with a block).
pub fn Regex::replace_first(
  self : Regex,
  s : String,
  f : (MatchData) -> String,
) -> String {
  self.try_replace(s, f, once=true) catch {
    e => timeout_abort(e)
  }
}

///|
/// Expands a Ruby replacement template: `\0`/`\&`, `\1`..`\9`, `\k<name>`,
/// `` \` ``, `\'`, `\\`.
pub fn MatchData::expand(self : MatchData, template : String) -> String {
  if !template.contains("\\") {
    return template
  }
  let sb = StringBuilder()
  let n = template.length()
  let mut i = 0
  while i < n {
    let c = template[i]
    if c == '\\' && i + 1 < n {
      let d = template[i + 1]
      match d {
        '0'..<='9' => {
          sb.write_string(self.at(d.to_int() - '0'))
          i += 2
        }
        '&' => {
          sb.write_string(self.at(0))
          i += 2
        }
        '`' => {
          sb.write_string(self.pre_match())
          i += 2
        }
        '\'' => {
          sb.write_string(self.post_match())
          i += 2
        }
        '\\' => {
          sb.write_char('\\')
          i += 2
        }
        'k' if i + 2 < n && template[i + 2] == '<' => {
          let close = index_from(template, ">", i + 3)
          match close {
            Some(j) => {
              let name = template.unsafe_substring(start=i + 3, end=j)
              sb.write_string(self.named(name).unwrap_or(""))
              i = j + 1
            }
            None => {
              sb.write_char('\\')
              i += 1
            }
          }
        }
        _ => {
          sb.write_char('\\')
          i += 1
        }
      }
    } else {
      sb.write_substring(template, i, 1)
      i += 1
    }
  }
  sb.to_string()
}

///|
fn index_from(s : String, needle : String, from : Int32) -> Int32? {
  match s.unsafe_substring(start=from, end=s.length()).find(needle) {
    Some(k) => Some(from + k)
    None => None
  }
}

///|
/// Ruby's `gsub(re, template)`.
pub fn Regex::gsub(self : Regex, s : String, template : String) -> String {
  self.replace(s, m => m.expand(template))
}

///|
/// Ruby's `sub(re, template)`.
pub fn Regex::sub(self : Regex, s : String, template : String) -> String {
  self.replace_first(s, m => m.expand(template))
}

///|
/// Like `split`, but raises `RegexTimeout` when the step budget (shared by the
/// whole operation) runs out.
pub fn Regex::try_split(
  self : Regex,
  s : String,
  limit~ : Int32 = 0,
) -> Array[String] raise RegexTimeout {
  let out : Array[String] = []
  let len = s.length()
  if len == 0 {
    return out
  }
  let vm = self.acquire(s)
  self.split_with(vm, limit, out) catch {
    RegexTimeout(pattern~, limit~) => {
      self.release(vm)
      raise RegexTimeout(pattern~, limit~)
    }
  }
  self.release(vm)
  out
}

///|
fn Regex::split_with(
  self : Regex,
  vm : Vm,
  limit : Int32,
  out : Array[String],
) -> Unit raise RegexTimeout {
  let s = vm.input
  let len = s.length()
  let mut beg = 0
  let mut start = 0
  let mut last_null = false
  let mut count = 1
  while limit <= 0 || count < limit {
    guard self.find_with(vm, start) is Some(m) else { break }
    let mb = m.begin()
    let me = m.end()
    if start == mb && mb == me {
      if last_null {
        let w = if beg < len { cp_width(s, beg) } else { 0 }
        out.push(s.unsafe_substring(start=beg, end=beg + w))
        beg = start
      } else {
        start += if start < len { cp_width(s, start) } else { 1 }
        last_null = true
        if start > len {
          break
        }
        continue
      }
    } else {
      out.push(s.unsafe_substring(start=beg, end=mb))
      beg = me
      start = me
    }
    last_null = false
    for g in 1..<m.size() {
      match m.group(g) {
        Some(t) => out.push(t)
        None => ()
      }
    }
    count += 1
  }
  if len > 0 && (limit != 0 || len > beg || limit < 0) {
    out.push(s.unsafe_substring(start=beg, end=len))
  }
  if limit == 0 {
    while out.length() > 0 && out[out.length() - 1] == "" {
      out.pop() |> ignore
    }
  }
}

///|
/// Ruby's `String#split(re, limit)`. With `limit == 0` (default) trailing
/// empty strings are removed; captured groups are included in the result.
pub fn Regex::split(
  self : Regex,
  s : String,
  limit~ : Int32 = 0,
) -> Array[String] {
  self.try_split(s, limit~) catch {
    e => timeout_abort(e)
  }
}

///|
// Regex offsets are raw UTF-16 positions. In particular, find_unit may start
// inside a surrogate pair, so clamping would shift its relative search result.
fn raw_view(s : String, start : Int32, end : Int32) -> StringView {
  guard start >= 0 && start <= end && end <= s.length() else {
    abort("Invalid index for View")
  }
  s.unsafe_view(start~, end~)
}
