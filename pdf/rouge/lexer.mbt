///|
// A port of Rouge 3.30's lexer core (lib/rouge/lexer.rb and
// regex_lexer.rb): stateful regex lexers that turn source text into
// `(token, text)` pairs, token for token as Rouge does.
//
// A Rouge lexer class becomes a function that builds a `Lexer`: its states
// are defined with `Lexer::state` and `StateBuilder` (Rouge's `state`,
// `rule`, `mixin`), its `start` blocks with `Lexer::start`, and the Ruby
// blocks of its rules become callbacks that receive the lexer and the match
// and use `token`, `groups`, `push`, `pop`, `goto`, `delegate`... as the
// blocks do. Instance variables of the Ruby lexer are variables the
// building function captures.
//
// Rules are matched as Ruby's StringScanner does without `fixed_anchor`:
// against the rest of the input as if it were the whole string, so `\A`,
// `\b` and lookbehind do not see what precedes the scan position, and a
// rule whose pattern starts with `^` is only tried at the beginning of a
// line (Rouge's workaround).

///|
/// What a rule does when its pattern matches.
priv enum Action {
  /// yield the match as a token
  Emit(String)
  /// yield the match, then push the named state (`#push`: the current
  /// state again, `#pop`: pop the stack instead)
  EmitThen(String, String)
  /// run a block
  Call((Lexer, @regex.MatchData) -> Unit)
}

///|
/// A flattened rule's pre-resolved action (no per-token state map lookup).
priv enum FlatAction {
  Emit(String)
  EmitPop(String)
  EmitPushSelf(String)
  EmitPush(String, State)
  EmitPushNamed(String, String)
  Call((Lexer, @regex.MatchData) -> Unit)
}

///|
/// A rule flattened from mixins with its conservative leading-character set.
priv struct FlatRule {
  re : @regex.Regex
  at_bol : Bool
  action : FlatAction
  can_match : ((String, Int32) -> Bool)?
  first : FirstChars?
}

///|
/// A rule of a state: a pattern and its action, or the rules of another
/// state mixed in (by name, flattened lazily on first use).
priv enum Rule {
  /// the pattern, whether it starts with `^`, the action, an optional
  /// pre-check, and its conservative leading-character set
  Match(@regex.Regex, Bool, Action, ((String, Int32) -> Bool)?, FirstChars?)
  Mixin(String)
}

///|
/// A named set of rules (Rouge's `RegexLexer::State`).
struct State {
  name : String
  rules : Array[Rule]
  mut prepared : Bool
  mut use_ascii_table : Bool
  mut ascii_rules : FixedArray[Array[FlatRule]]
  mut non_ascii_rules : Array[FlatRule]
}

///|
fn State::make(name : String, rules : Array[Rule]) -> State {
  {
    name,
    rules,
    prepared: false,
    use_ascii_table: false,
    ascii_rules: FixedArray::make(0, []),
    non_ascii_rules: [],
  }
}

///|
/// Rules being defined for a state (Rouge's `StateDSL`).
pub struct StateBuilder {
  priv rules : Array[Rule]
}

///|
/// A lexer: Rouge's `Lexer` instance, a `RegexLexer` unless it was built
/// with a custom `stream` function (as `PlainText` and `ConsoleLexer` are).
pub struct Lexer {
  /// the lexer's tag (`ruby`, `java`...)
  tag : String
  /// the options given (Rouge's `@options`, string keys); `list_option`
  /// and the other `*_option` readers that delete remove theirs
  options : Map[String, String]
  priv states : Map[String, State]
  priv starts : Array[(Lexer) -> Unit]
  priv mut stack : Array[State]
  /// whether `stack` was made since the last reset (Rouge's `@stack`, nil
  /// until the `stack` accessor makes it `[:root]`; an emptied stack stays
  /// empty)
  priv mut stack_ready : Bool
  /// the current match (Rouge's `@current_stream`)
  priv mut current : @regex.MatchData?
  /// where tokens go (Rouge's `@output_stream`)
  priv mut output : (String, String) -> Unit
  priv mut null_steps : Int32
  priv mut custom : ((Lexer, String, (String, String) -> Unit) -> Unit)?
  /// builds a fresh lexer of the same kind with no options (`self.class`)
  priv mut fresh : (() -> Lexer)?
}

///|
/// The number of successive scans permitted without consuming input.
const MAX_NULL_SCANS = 5

///|
let regex_cache : Map[String, (@regex.Regex, FirstChars?)] = Map([])

///|
/// Compile a Ruby regex (`flags` among `i`, `m`, `x`) and its conservative
/// leading-character set, once per pattern. Unicode properties the regex
/// engine lacks are expanded first (see `expand_properties`). A pattern that
/// does not compile is a porting error.
fn compile_rule(
  pattern : String,
  flags : String,
) -> (@regex.Regex, FirstChars?) {
  let key = flags + "/" + pattern
  match regex_cache.get(key) {
    Some(entry) => entry
    None => {
      let re = @regex.compile(expand_properties(pattern), flags~) catch {
        _ => abort("rouge: cannot compile /\{pattern}/\{flags}")
      }
      let first = compute_first_chars(pattern, flags)
      let entry = (re, first)
      regex_cache[key] = entry
      entry
    }
  }
}

///|
fn compile(pattern : String, flags : String) -> @regex.Regex {
  compile_rule(pattern, flags).0
}

///|
pub fn Lexer::new(
  tag : String,
  options~ : Map[String, String] = Map([]),
) -> Lexer {
  {
    tag,
    // Rouge copies the options it is given (its readers delete from them)
    options: options.copy(),
    states: Map([]),
    starts: [],
    stack: [],
    stack_ready: false,
    current: None,
    output: fn(_, _) {  },
    null_steps: 0,
    custom: None,
    fresh: None,
  }
}

///|
fn Lexer::invalidate_states(self : Lexer) -> Unit {
  for _, st in self.states {
    st.prepared = false
  }
}

///|
/// Define the state `name` (Rouge's `state :name do ... end`).
pub fn Lexer::state(
  self : Lexer,
  name : String,
  defn : (StateBuilder) -> Unit,
) -> Unit {
  let b = { rules: [], }
  defn(b)
  self.states[name] = State::make(name, b.rules)
  self.invalidate_states()
}

///|
/// Add rules in front of the state `name` (Rouge's `prepend`).
pub fn Lexer::prepend(
  self : Lexer,
  name : String,
  defn : (StateBuilder) -> Unit,
) -> Unit {
  let b = { rules: [], }
  defn(b)
  match self.states.get(name) {
    Some(state) => {
      self.states[name] = State::make(name, [..b.rules, ..state.rules])
      self.invalidate_states()
    }
    None => abort("rouge: no such state \{name}")
  }
}

///|
/// Add rules after the ones of the state `name` (Rouge's `append`).
pub fn Lexer::append(
  self : Lexer,
  name : String,
  defn : (StateBuilder) -> Unit,
) -> Unit {
  let b = { rules: [], }
  defn(b)
  match self.states.get(name) {
    Some(state) => {
      self.states[name] = State::make(name, [..state.rules, ..b.rules])
      self.invalidate_states()
    }
    None => abort("rouge: no such state \{name}")
  }
}

///|
/// Run `f` at the start of every fresh lex (Rouge's `start do ... end`).
pub fn Lexer::start(self : Lexer, f : (Lexer) -> Unit) -> Unit {
  self.starts.push(f)
}

///|
/// Make this a lexer that streams its tokens itself (a Rouge `Lexer` that
/// is not a `RegexLexer`).
pub fn Lexer::set_stream(
  self : Lexer,
  f : (Lexer, String, (String, String) -> Unit) -> Unit,
) -> Unit {
  self.custom = Some(f)
}

///|
/// How `recurse` and `delegate_new(self)` build a fresh lexer of this kind.
pub fn Lexer::set_fresh(self : Lexer, f : () -> Lexer) -> Unit {
  self.fresh = Some(f)
}

///|
/// `rule re, tok` / `rule re, tok, :next_state` (`next` is a state name,
/// `#push` or `#pop`).
pub fn StateBuilder::rule(
  self : StateBuilder,
  pattern : String,
  tok : String,
  flags~ : String = "",
  next? : String,
) -> Unit {
  let action = match next {
    Some(state) => EmitThen(tok, state)
    None => Emit(tok)
  }
  let (re, first) = compile_rule(pattern, flags)
  self.rules.push(Match(re, pattern.has_prefix("^"), action, None, first))
}

///|
/// `rule re do |m| ... end`. `can_match`, when given, tells before the
/// pattern is tried that it cannot match at a position of the text (to spare
/// an attempt that would scan far); it must not say so where it matches.
pub fn StateBuilder::call(
  self : StateBuilder,
  pattern : String,
  f : (Lexer, @regex.MatchData) -> Unit,
  flags~ : String = "",
  can_match? : (String, Int32) -> Bool,
) -> Unit {
  let (re, first) = compile_rule(pattern, flags)
  self.rules.push(Match(re, pattern.has_prefix("^"), Call(f), can_match, first))
}

///|
/// `mixin :name`.
pub fn StateBuilder::mix_in(self : StateBuilder, name : String) -> Unit {
  self.rules.push(Mixin(name))
}

///|
fn Lexer::get_state(self : Lexer, name : String) -> State {
  match self.states.get(name) {
    Some(state) => state
    None => abort("rouge: \{self.tag}: unknown state \{name}")
  }
}

///|
/// Reset the lexer for a fresh lex (Rouge's `reset!`): the stack back to
/// `[:root]`, then the start blocks.
pub fn Lexer::reset(self : Lexer) -> Unit {
  self.stack = []
  self.stack_ready = false
  self.current = None
  for f in self.starts {
    f(self)
  }
}

///|
/// Rouge's `stack` accessor: `[:root]` the first time after a reset.
fn Lexer::ensure_stack(self : Lexer) -> Unit {
  if !self.stack_ready && self.custom is None {
    self.stack = [self.get_state("root")]
    self.stack_ready = true
  }
}

///|
/// Lex `text` from a fresh state (Rouge's `Lexer#lex`): consecutive tokens
/// of the same type are merged, empty ones dropped.
pub fn Lexer::lex(
  self : Lexer,
  text : String,
  emit : (String, String) -> Unit,
) -> Unit {
  self.reset()
  self.continue_lex(text, emit)
}

///|
/// Lex `text` and collect the tokens.
pub fn Lexer::tokens(self : Lexer, text : String) -> Array[(String, String)] {
  let out = []
  self.lex(text, fn(tok, val) { out.push((tok, val)) })
  out
}

///|
/// Lex `text` in the current state (Rouge's `continue_lex`).
pub fn Lexer::continue_lex(
  self : Lexer,
  text : String,
  emit : (String, String) -> Unit,
) -> Unit {
  let mut last_tok : String? = None
  let mut last_str = ""
  let mut merging = false
  let last_val = StringBuilder()
  self.stream_tokens(text, fn(tok, val) {
    if val == "" {
      return
    }
    match last_tok {
      Some(t) if t == tok => {
        if !merging {
          last_val.reset()
          last_val.write_string(last_str)
          merging = true
        }
        last_val.write_string(val)
        return
      }
      Some(t) =>
        if merging {
          emit(t, last_val.to_string())
          merging = false
        } else {
          emit(t, last_str)
        }
      None => ()
    }
    last_tok = Some(tok)
    last_str = val
  })
  if last_tok is Some(t) {
    if merging {
      emit(t, last_val.to_string())
    } else {
      emit(t, last_str)
    }
  }
}

///|
/// Rouge's `stream_tokens`: step through `text`, one rule match at a time;
/// where no rule matches, one character is an `Error` token.
fn Lexer::stream_tokens(
  self : Lexer,
  text : String,
  emit : (String, String) -> Unit,
) -> Unit {
  if self.custom is Some(f) {
    f(self, text, emit)
    return
  }
  self.ensure_stack()
  self.output = emit
  self.null_steps = 0
  let mut pos = 0
  let len = text.length()
  while pos < len {
    let bol = pos == 0 || text.unsafe_get(pos - 1) == '\n'
    match self.step(self.top_state(), text, pos, bol) {
      Some(size) => pos += size
      None => {
        let size = if text.unsafe_get(pos).is_leading_surrogate() &&
          pos + 1 < len {
          2
        } else {
          1
        }
        emit("Error", text.unsafe_substring(start=pos, end=pos + size))
        pos += size
      }
    }
  }
}

///|
/// The state on top of the stack.
fn Lexer::top_state(self : Lexer) -> State {
  self.ensure_stack()
  match self.stack.last() {
    Some(state) => state
    None => abort("rouge: \{self.tag}: empty stack!")
  }
}

///|
fn Lexer::flatten_rules(
  self : Lexer,
  rules : Array[Rule],
  out : Array[FlatRule],
  visiting : Set[String],
) -> Unit {
  for rule in rules {
    match rule {
      Mixin(name) =>
        if !visiting.contains(name) {
          visiting.insert(name)
          self.flatten_rules(self.get_state(name).rules, out, visiting)
          visiting.remove(name)
        }
      Match(re, at_bol, action, can_match, first) => {
        let flat_action = match action {
          Emit(tok) => FlatAction::Emit(tok)
          EmitThen(tok, "#pop") => FlatAction::EmitPop(tok)
          EmitThen(tok, "#push") => FlatAction::EmitPushSelf(tok)
          EmitThen(tok, name) =>
            match self.states.get(name) {
              Some(st) => FlatAction::EmitPush(tok, st)
              None => FlatAction::EmitPushNamed(tok, name)
            }
          Call(f) => FlatAction::Call(f)
        }
        out.push({ re, at_bol, action: flat_action, can_match, first, })
      }
    }
  }
}

///|
fn Lexer::prepare_state(self : Lexer, state : State) -> Unit {
  let flat : Array[FlatRule] = []
  let visiting : Set[String] = Set([])
  if state.name != "#anonymous" {
    visiting.insert(state.name)
  }
  self.flatten_rules(state.rules, flat, visiting)
  // Avoid allocating 128 bucket arrays for tiny or anonymous (`push_rules`) states;
  // `step` still filters each rule in O(1) using `r.first`.
  if flat.length() <= 4 || state.name == "#anonymous" {
    state.use_ascii_table = false
    state.ascii_rules = FixedArray::make(0, [])
    state.non_ascii_rules = flat
    state.prepared = true
    return
  }
  let buckets : FixedArray[Array[FlatRule]] = FixedArray::makei(128, fn(_) {
    []
  })
  let non_ascii : Array[FlatRule] = []
  for r in flat {
    match r.first {
      None => {
        for c in 0..<128 {
          buckets[c].push(r)
        }
        non_ascii.push(r)
      }
      Some(fc) => {
        for c in 0..<128 {
          if fc.ascii[c] {
            buckets[c].push(r)
          }
        }
        if fc.non_ascii {
          non_ascii.push(r)
        }
      }
    }
  }
  state.use_ascii_table = true
  state.ascii_rules = buckets
  state.non_ascii_rules = non_ascii
  state.prepared = true
}

///|
/// Rouge's `step`: try the rules of `state` in order at `pos` of `text` (as
/// StringScanner does: the text as if it began there, `try_scan_at`); the
/// number of characters consumed by the first that matches.
fn Lexer::step(
  self : Lexer,
  state : State,
  text : String,
  pos : Int32,
  bol : Bool,
) -> Int32? {
  if !state.prepared {
    self.prepare_state(state)
  }
  let c = text.unsafe_get(pos).to_int()
  let (rules, check_first) = if state.use_ascii_table {
    if c < 128 {
      (state.ascii_rules.unsafe_get(c), false)
    } else {
      (state.non_ascii_rules, false)
    }
  } else {
    (state.non_ascii_rules, true)
  }
  for r in rules {
    if r.at_bol && !bol {
      continue
    }
    if check_first {
      match r.first {
        Some(fc) =>
          if c < 128 {
            if !fc.ascii.unsafe_get(c) {
              continue
            }
          } else if !fc.non_ascii {
            continue
          }
        None => ()
      }
    }
    if r.can_match is Some(possible) && !possible(text, pos) {
      continue
    }
    let m = r.re.try_scan_at(text, pos) catch { _ => None }
    guard m is Some(m) else { continue }
    self.current = Some(m)
    let size = m.end() - pos
    match r.action {
      Emit(tok) => (self.output)(tok, m.matched())
      EmitPop(tok) => {
        (self.output)(tok, m.matched())
        ignore(self.stack.pop())
      }
      EmitPushSelf(tok) => {
        (self.output)(tok, m.matched())
        self.stack.push(self.top_state())
      }
      EmitPush(tok, next) => {
        (self.output)(tok, m.matched())
        self.stack.push(next)
      }
      EmitPushNamed(tok, name) => {
        (self.output)(tok, m.matched())
        self.stack.push(self.get_state(name))
      }
      Call(f) => f(self, m)
    }
    if size == 0 {
      self.null_steps += 1
      if self.null_steps > MAX_NULL_SCANS {
        return None
      }
    } else {
      self.null_steps = 0
    }
    return Some(size)
  }
  None
}

///|
/// Yield a token (Rouge's `token`): `val`, else the whole current match.
pub fn Lexer::token(self : Lexer, tok : String, val? : String) -> Unit {
  let val = match val {
    Some(v) => v
    None =>
      match self.current {
        Some(m) => m.matched()
        None => ""
      }
  }
  if val != "" {
    (self.output)(tok, val)
  }
}

///|
/// Yield the groups of the current match as `toks` (Rouge's `groups`);
/// groups that did not participate yield nothing.
pub fn Lexer::groups(self : Lexer, toks : Array[String]) -> Unit {
  guard self.current is Some(m) else { return }
  for i, tok in toks {
    match m.group(i + 1) {
      Some(v) if v != "" => (self.output)(tok, v)
      _ => ()
    }
  }
}

///|
/// Delegate `text` (default: the current match) to `lexer` in its current
/// state (Rouge's `delegate` with a lexer instance).
pub fn Lexer::delegate(self : Lexer, lexer : Lexer, text? : String) -> Unit {
  let text = match text {
    Some(t) => t
    None =>
      match self.current {
        Some(m) => m.matched()
        None => ""
      }
  }
  let out = self.output
  lexer.continue_lex(text, fn(tok, val) { if val != "" { out(tok, val) } })
}

///|
/// Delegate to a fresh lexer (Rouge's `delegate` with a lexer class: the
/// class lexes `text` from scratch).
pub fn Lexer::delegate_new(
  self : Lexer,
  make : () -> Lexer,
  text? : String,
) -> Unit {
  let lexer = make()
  lexer.reset()
  self.delegate(lexer, text?)
}

///|
/// Lex `text` with a fresh lexer of this kind (Rouge's `recurse`).
pub fn Lexer::recurse(self : Lexer, text? : String) -> Unit {
  match self.fresh {
    Some(make) => self.delegate_new(make, text?)
    None => abort("rouge: \{self.tag}: recurse without set_fresh")
  }
}

///|
/// Push the state `name` (Rouge's `push :name`).
pub fn Lexer::push(self : Lexer, name : String) -> Unit {
  self.ensure_stack()
  self.stack.push(self.get_state(name))
}

///|
/// Push the current state again (Rouge's bare `push`).
pub fn Lexer::push_self(self : Lexer) -> Unit {
  self.ensure_stack()
  self.stack.push(self.top_state())
}

///|
/// Push an anonymous state (Rouge's `push do ... end`).
pub fn Lexer::push_rules(self : Lexer, defn : (StateBuilder) -> Unit) -> Unit {
  self.ensure_stack()
  let b = { rules: [], }
  defn(b)
  self.stack.push(State::make("#anonymous", b.rules))
}

///|
/// Pop `times` states (Rouge's `pop!`).
pub fn Lexer::pop(self : Lexer, times~ : Int32 = 1) -> Unit {
  self.ensure_stack()
  if self.stack.is_empty() {
    abort("rouge: \{self.tag}: empty stack!")
  }
  for _ in 0..<times {
    ignore(self.stack.pop())
  }
}

///|
/// Replace the top of the stack with `name` (Rouge's `goto`).
pub fn Lexer::goto(self : Lexer, name : String) -> Unit {
  self.ensure_stack()
  if self.stack.is_empty() {
    abort("rouge: \{self.tag}: empty stack!")
  }
  self.stack[self.stack.length() - 1] = self.get_state(name)
}

///|
/// Back to `[:root]` (Rouge's `reset_stack`).
pub fn Lexer::reset_stack(self : Lexer) -> Unit {
  self.stack = [self.get_state("root")]
  self.stack_ready = true
}

///|
/// Whether `name` is on the stack (Rouge's `in_state?`).
pub fn Lexer::in_state(self : Lexer, name : String) -> Bool {
  self.ensure_stack()
  self.stack.iter().any(s => s.name == name)
}

///|
/// Whether `name` is on top of the stack (Rouge's `state?`).
pub fn Lexer::state_is(self : Lexer, name : String) -> Bool {
  self.ensure_stack()
  self.stack.last() is Some(s) && s.name == name
}

///|
/// The depth of the state stack.
pub fn Lexer::stack_size(self : Lexer) -> Int32 {
  self.ensure_stack()
  self.stack.length()
}

///|
/// The text of group `i` of `m`, empty when it did not participate (where
/// Ruby code tests `m[i]` for nil, use `MatchData::group`).
pub fn group_text(m : @regex.MatchData, i : Int32) -> String {
  m.group(i).unwrap_or("")
}
