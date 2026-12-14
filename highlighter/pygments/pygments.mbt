// Server-side syntax highlighting with Pygments: a port of Ruby Asciidoctor's
// lib/asciidoctor/syntax_highlighter/pygments.rb on top of bobzhang/pygments
// (the MoonBit port of Python Pygments), in place of pygments.rb, which runs
// Python Pygments in a subprocess.
//
// The adapter is optional: `register()` installs it for the `pygments` name
// in the core highlighter registry, replacing the "pygments.rb is not
// available" fallback.

///|
let default_style : String = "default"

///|
let base_selector : String = "pre.pygments"

///|
let token_class_prefix : String = "tok-"

///|
let base_style_rx : @regex.Regex = @regex.re("^pre\\.pygments +\\{([^}]+?)\\}")

///|
let code_cell_start_tag_cs : String = "<td class=\"code\">"

///|
let legacy_lineno_span_start_tag_cs : String = "<span class=\"lineno\">"

///|
let legacy_lineno_span_tag_rx : @regex.Regex = @regex.re(
  "<span class=\"lineno\">( *\\d+) ?</span>",
)

///|
let lineno_column_start_tags_cs : String = "<td class=\"linenos\"><div class=\"linenodiv\"><pre>"

///|
let lineno_span_tag_cs : String = "<span class=\"linenos\">\\1</span>"

///|
let pre_tag_cs : String = "<pre>\\1</pre>"

///|
let styled_lineno_column_start_tags_rx : @regex.Regex = @regex.re(
  "<td><div class=\"linenodiv\" style=\"[^\"]+?\"><pre style=\"[^\"]+?\">",
)

///|
let styled_lineno_span_tag_rx : @regex.Regex = @regex.re(
  "(?<=^|<span></span>)<span style=\"[^\"]+\">( *\\d+) ?</span>",
)

///|
/// Doesn't appear in the output; Pygments appends "table" to this value to
/// make the class of the nested table.
let wrapper_class : String = "lineno"

///|
/// NOTE `<pre>` has a style attribute when pygments-css=style; `<div>` has a
/// trailing newline when pygments-linenums-mode=table; the initial
/// `<span></span>` preserves leading blank lines.
let wrapper_tag_rx : @regex.Regex = @regex.re(
  "<div class=\"\{wrapper_class}\"><pre\\b[^>]*?>(.*)</pre></div>\\n*",
  flags="m",
)

///|
/// The Pygments syntax highlighter adapter (Ruby `PygmentsAdapter`). One
/// instance is created per document.
priv struct PygmentsAdapter {
  name : String
  mut requires_stylesheet : Bool
  mut style : String?
}

///|
/// Creates a Pygments adapter registered under `name` (the `<pre>` class and
/// the prefix of the `<name>-css`, `<name>-style` and `<name>-linenums-mode`
/// attributes).
pub fn adapter(name~ : String = "pygments") -> &@core.SyntaxHighlighter {
  ({ name, requires_stylesheet: false, style: None, } : PygmentsAdapter)
}

///|
/// Registers the adapter for the `pygments` source highlighter (Ruby
/// `register_for 'pygments'`), replacing the core's "library not available"
/// fallback.
pub fn register() -> Unit {
  @core.register_syntax_highlighter(["pygments"], (name, _backend, _doc) => {
    Some(adapter(name~))
  })
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn name(self) {
  self.name
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn handles_highlighting(
  _self,
) {
  true
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn highlight(
  self,
  node,
  source,
  lang,
  opts,
) {
  let (lexer_name, lexer_ctor) = match lang.bind(find_lexer_by_alias) {
    Some(l) => l
    None => find_lexer_by_mimetype("text/plain")
  }
  let noclasses = opts.css_mode != "class"
  if !noclasses {
    self.requires_stylesheet = true
  }
  let style = match self.style {
    Some(s) => s
    None => {
      let s = available_style(opts.style)
      self.style = Some(s)
      s
    }
  }
  let startinline = lexer_name == "PHP" && !node.has_option("mixed")
  let hl_lines = opts.highlight_lines.map(lines => {
    lines.map(l => l.to_string()).join(" ")
  })
  let linenos = opts.number_lines
  let (linenos_mode, linenostart) = match (linenos, opts.start_line_number) {
    (Some(mode), Some(start)) => (mode, start)
    _ => ("", 1)
  }
  if linenos_mode == "table" {
    guard pygments_highlight(
        source, lexer_ctor, style, noclasses, startinline, linenos_mode, linenostart,
        hl_lines,
      )
      is Some(raw_html) else {
      // handles a failure of Pygments like a nil response from pygments.rb
      return (node.sub_source(source, false), None)
    }
    let highlighted = @rb.rstrip(raw_html)
    let highlighted = if noclasses {
      styled_lineno_column_start_tags_rx.sub(
        highlighted, lineno_column_start_tags_cs,
      )
    } else {
      highlighted
    }
    let highlighted = if highlighted.has_prefix(wrapper_open_prefix) {
      wrapper_tag_rx.sub(highlighted, pre_tag_cs)
    } else {
      highlighted
    }
    if opts.callouts is Some(_) {
      (
        highlighted,
        highlighted
        .find(code_cell_start_tag_cs)
        .map(idx => idx + code_cell_start_tag_cs.length()),
      )
    } else {
      (highlighted, None)
    }
  } else {
    guard pygments_highlight(
        source, lexer_ctor, style, noclasses, startinline, linenos_mode, linenostart,
        hl_lines,
      )
      is Some(raw_html) else {
      return (node.sub_source(source, false), None)
    }
    let highlighted = if linenos is Some(_) {
      let trimmed = @rb.rstrip(raw_html)
      let processed = if noclasses {
        styled_lineno_span_tag_rx.gsub(trimmed, lineno_span_tag_cs)
      } else if trimmed.contains(legacy_lineno_span_start_tag_cs) {
        legacy_lineno_span_tag_rx.gsub(trimmed, lineno_span_tag_cs)
      } else {
        trimmed
      }
      unwrap_pre_div(processed)
    } else {
      unwrap_pre_div(raw_html)
    }
    (highlighted, None)
  }
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn format(
  self,
  node,
  lang,
  opts,
) {
  let pre_style = if opts.css_mode != Some("class") {
    let style = available_style(opts.style)
    self.style = Some(style)
    base_style(style)
  } else {
    None
  }
  @core.format_source(self.name, node, lang, opts.nowrap, pre_style?)
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn has_docinfo(
  self,
  location,
) {
  self.requires_stylesheet && location == "head"
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn docinfo(
  self,
  _location,
  doc,
  opts,
) {
  if opts.linkcss {
    let href = doc.normalize_web_path(
      stylesheet_basename(self.style),
      start?=doc.attr("stylesdir"),
      preserve_uri_target=false,
    )
    "<link rel=\"stylesheet\" href=\"\{href}\"\{opts.self_closing_tag_slash}>"
  } else {
    "<style>\n\{read_stylesheet(self.style)}\n</style>"
  }
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn writes_stylesheet(
  self,
  _doc,
) {
  self.requires_stylesheet
}

///|
impl @core.SyntaxHighlighter for PygmentsAdapter with fn write_stylesheet(
  self,
  _doc,
) {
  [(stylesheet_basename(self.style), read_stylesheet(self.style))]
}

///|
fn py_bool(b : Bool) -> String {
  if b {
    "True"
  } else {
    "False"
  }
}

///|
let wrapper_open_prefix : String = "<div class=\"\{wrapper_class}\"><pre"

///|
let wrapper_close_suffix : String = "</pre></div>"

///|
fn matches_at(s : String, offset : Int32, needle : String) -> Bool {
  let m = needle.length()
  if offset < 0 || offset + m > s.length() {
    return false
  }
  for j in 0..<m {
    if s.unsafe_get(offset + j) != needle.unsafe_get(j) {
      return false
    }
  }
  true
}

///|
/// Strips trailing whitespace/NUL and the outer
/// `<div class="lineno"><pre...>...</pre></div>` wrapper in O(1) without
/// invoking the backtracking regex VM.
fn unwrap_pre_div(html : String) -> String {
  let mut end = html.length()
  while end > 0 &&
        (
          @rb.is_space(html.unsafe_get(end - 1)) ||
          html.unsafe_get(end - 1) == 0
        ) {
    end -= 1
  }
  let pre_len = wrapper_open_prefix.length()
  let suf_len = wrapper_close_suffix.length()
  if end >= pre_len + 1 + suf_len &&
    html.has_prefix(wrapper_open_prefix) &&
    matches_at(html, end - suf_len, wrapper_close_suffix) {
    let after = html.unsafe_get(pre_len)
    if after == '>' {
      return html.unsafe_substring(start=pre_len + 1, end=end - suf_len)
    }
    if after == ' ' {
      let mut i = pre_len + 1
      while i < end - suf_len && html.unsafe_get(i) != '>' {
        i += 1
      }
      if i < end - suf_len {
        return html.unsafe_substring(start=i + 1, end=end - suf_len)
      }
    }
  }
  let trimmed = if end == html.length() {
    html
  } else {
    html.unsafe_substring(start=0, end~)
  }
  wrapper_tag_rx.sub(trimmed, "\\1")
}

///|
let html_formatter_cache : Map[
  (String, Bool, String, Int32),
  @py_formatters.HtmlFormatter,
] = Map([])

///|
fn get_html_formatter(
  style : String,
  noclasses : Bool,
  linenos : String,
  linenostart : Int32,
  hl_lines : String?,
) -> @py_formatters.HtmlFormatter raise {
  if hl_lines is None {
    let key = (style, noclasses, linenos, linenostart)
    match html_formatter_cache.get(key) {
      Some(f) => return f
      None => ()
    }
    let opts : Map[String, String] = {
      "classprefix": token_class_prefix,
      "cssclass": wrapper_class,
      "nobackground": "True",
      "noclasses": py_bool(noclasses),
      "style": style,
    }
    if linenos != "" {
      opts["linenos"] = linenos
      opts["linenostart"] = linenostart.to_string()
    }
    let f = @py_formatters.HtmlFormatter::new(options=opts)
    html_formatter_cache[key] = f
    return f
  }
  let opts : Map[String, String] = {
    "classprefix": token_class_prefix,
    "cssclass": wrapper_class,
    "nobackground": "True",
    "noclasses": py_bool(noclasses),
    "style": style,
    "hl_lines": hl_lines.unwrap(),
  }
  if linenos != "" {
    opts["linenos"] = linenos
    opts["linenostart"] = linenostart.to_string()
  }
  @py_formatters.HtmlFormatter::new(options=opts)
}

///|
let lexer_opts_plain : Map[String, String] = {
  "stripnl": "False",
  "startinline": "False",
}

///|
let lexer_opts_startinline : Map[String, String] = {
  "stripnl": "False",
  "startinline": "True",
}

///|
/// Highlights `source` with a cached HTML formatter and O(1)-resolved lexer
/// constructor. Returns raw (un-stripped) HTML; `None` when Pygments fails.
fn pygments_highlight(
  source : String,
  lexer_ctor : LexerCtor,
  style : String,
  noclasses : Bool,
  startinline : Bool,
  linenos : String,
  linenostart : Int32,
  hl_lines : String?,
) -> String? {
  if source == "" {
    return Some(source)
  }
  let lexer_opts = if startinline {
    lexer_opts_startinline
  } else {
    lexer_opts_plain
  }
  let html = try {
    let lexer = lexer_ctor(lexer_opts)
    let formatter = get_html_formatter(
      style, noclasses, linenos, linenostart, hl_lines,
    )
    formatter.format(lexer.get_tokens(source))
  } catch {
    _ => return None
  }
  Some(html)
}

// ---------------------------------------------------------------------------
// Lexer lookup (pygments.rb `Pygments::Lexer`)

///|
type LexerCtor = (Map[String, String]) -> @py_lexer.Lexer raise

///|
/// Lexers by alias (pygments.rb `Lexer.find_by_alias`: exact, case-sensitive
/// match; a later lexer wins), as (name, constructor).
let alias_index : Map[String, (String, LexerCtor)] = Map([])

///|
/// Lexers by MIME type (pygments.rb `Lexer.find_by_mimetype`: a later lexer wins).
let mimetype_index : Map[String, (String, LexerCtor)] = Map([])

///|
let available_styles : Set[String] = Set([])

///|
fn build_lexer_indexes() -> Unit {
  if !alias_index.is_empty() {
    return
  }
  for entry in @py_lexers.all_lexers {
    let info = entry.0
    if info.aliases.is_empty() {
      continue
    }
    let val = (info.name, entry.1)
    for a in info.aliases {
      alias_index[a] = val
    }
    for m in info.mimetypes {
      mimetype_index[m] = val
    }
  }
}

///|
fn find_lexer_by_alias(lang : String) -> (String, LexerCtor)? {
  build_lexer_indexes()
  alias_index.get(lang)
}

///|
/// pygments.rb `Lexer.find_by_mimetype` (a later lexer wins).
fn find_lexer_by_mimetype(mimetype : String) -> (String, LexerCtor) {
  build_lexer_indexes()
  mimetype_index
  .get(mimetype)
  .unwrap_or(("Text only", opts => @py_lexers.text_lexer(options=opts)))
}

// ---------------------------------------------------------------------------
// Styles (Ruby `PygmentsAdapter::Styles`)

///|
let stylesheet_cache : Map[String, String?] = Map([])

///|
let base_style_cache : Map[String, String] = Map([])

///|
/// The style name if Pygments provides it (Ruby `style_available?`),
/// otherwise the default style.
fn available_style(style : String?) -> String {
  if available_styles.is_empty() {
    for s in @py_styles.get_all_styles() {
      available_styles.insert(s)
    }
  }
  match style {
    Some(s) if available_styles.contains(s) => s
    _ => default_style
  }
}

///|
/// The stylesheet for the tokens of the Pygments style (default: "default"),
/// scoped to `pre.pygments` with the `tok-` class prefix (Ruby
/// `PygmentsAdapter.read_stylesheet`).
pub fn read_stylesheet(style : String?) -> String {
  stylesheet(style.unwrap_or(default_style)).unwrap_or(
    "/* Failed to load Pygments CSS. */",
  )
}

///|
/// The file name of the stylesheet for the style (Ruby
/// `PygmentsAdapter.stylesheet_basename`): `pygments-<style>.css`.
pub fn stylesheet_basename(style : String?) -> String {
  "pygments-\{style.unwrap_or(default_style)}.css"
}

///|
/// pygments.rb `Pygments.css('pre.pygments', classprefix: 'tok-', style:)`,
/// starting at the first `pre.pygments` rule.
fn stylesheet(style : String) -> String? {
  match stylesheet_cache.get(style) {
    Some(Some(s)) => return Some(s)
    _ => ()
  }
  let css = @py_formatters.HtmlFormatter::new(options={
    "classprefix": token_class_prefix,
    "style": style,
  }).get_style_defs(arg=base_selector) catch {
    _ => return None
  }
  let css = @rb.rstrip(css)
  let css = if css.has_prefix(base_selector) {
    css
  } else {
    match css.find(base_selector) {
      Some(i) => @rb.from(css, i)
      None => css
    }
  }
  stylesheet_cache[style] = Some(css)
  Some(css)
}

///|
/// The declarations of the `pre.pygments` rule of the style (Ruby
/// `base_style`), used as the style attribute of `<pre>` in inline CSS mode.
fn base_style(style : String) -> String? {
  match base_style_cache.get(style) {
    Some(s) => return Some(s)
    None => ()
  }
  guard stylesheet(style) is Some(css) else { return None }
  guard base_style_rx.find(css) is Some(m) else { return None }
  let s = @rb.strip(m.at(1))
  base_style_cache[style] = s
  Some(s)
}
