///|
// Pygments for `source-highlighter: pygments` in PDF output: registers
// bobzhang/pygments (a port of Pygments 2.21) as the converter's
// PygmentsBackend, standing in for pygments.rb. Kept out of the converter
// so that only programs that want Pygments link its lexers.

///|
type LexerCtor = (Map[String, String]) -> @py_lexer.Lexer raise

///|
/// Lexers by alias (pygments.rb's `Lexer.find_by_alias`: exact,
/// case-sensitive; a later lexer wins), as (name, first alias).
let alias_index : Map[String, (String, String)] = Map([])

///|
/// Lexers by MIME type (pygments.rb's `Lexer.find_by_mimetype`: a later lexer wins).
let mimetype_index : Map[String, (String, String)] = Map([])

///|
/// Lexer constructors by lowercased alias (matching `get_lexer_by_name`: first wins).
let ctor_index : Map[String, LexerCtor] = Map([])

///|
let cached_styles : Array[String] = []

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
    let pair = (info.name, info.aliases[0])
    for a in info.aliases {
      alias_index[a] = pair
      let lower = a.to_lower()
      if !ctor_index.contains(lower) {
        ctor_index[lower] = entry.1
      }
    }
    for m in info.mimetypes {
      mimetype_index[m] = pair
    }
  }
}

///|
fn find_lexer(alias_ : String) -> (String, String)? {
  build_lexer_indexes()
  alias_index.get(alias_)
}

///|
/// pygments.rb's `Lexer.find_by_mimetype` (a later lexer wins).
fn find_lexer_by_mimetype(mimetype : String) -> (String, String)? {
  build_lexer_indexes()
  mimetype_index.get(mimetype)
}

///|
fn all_styles() -> Array[String] {
  if cached_styles.is_empty() {
    cached_styles.append(@py_styles.get_all_styles())
  }
  cached_styles
}

///|
/// Ruby's `String#rstrip`, as pygments.rb applies it to what Pygments
/// returns.
fn rstrip(s : String) -> String {
  let mut end = s.length()
  while end > 0 {
    let c = s[end - 1]
    if c == ' ' ||
      c == '\t' ||
      c == '\n' ||
      c == '\r' ||
      c == '\u{0B}' ||
      c == '\u{0C}' ||
      c == '\u{00}' {
      end -= 1
    } else {
      break
    }
  }
  s[:end].to_owned()
}

///|
let html_formatter_cache : Map[
  (String, String, String),
  @py_formatters.HtmlFormatter,
] = Map([])

///|
fn is_standard_pdf_opts(options : Map[String, String]) -> Bool {
  for k, _ in options {
    if k != "nowrap" &&
      k != "noclasses" &&
      k != "stripnl" &&
      k != "style" &&
      k != "startinline" {
      return false
    }
  }
  true
}

///|
fn get_html_formatter(
  options : Map[String, String],
) -> @py_formatters.HtmlFormatter raise {
  if is_standard_pdf_opts(options) {
    let key = (
      options.get("style").unwrap_or("default"),
      options.get("nowrap").unwrap_or("False"),
      options.get("noclasses").unwrap_or("False"),
    )
    match html_formatter_cache.get(key) {
      Some(f) => return f
      None => ()
    }
    let f = @py_formatters.HtmlFormatter::new(options~)
    html_formatter_cache[key] = f
    f
  } else {
    @py_formatters.HtmlFormatter::new(options~)
  }
}

///|
/// `Pygments.highlight`: the options go to the lexer and to the HTML
/// formatter alike; None when Pygments fails.
fn highlight(
  source : String,
  alias_ : String,
  options : Map[String, String],
) -> String? {
  if source == "" {
    return Some(source)
  }
  build_lexer_indexes()
  guard ctor_index.get(alias_.to_lower()) is Some(ctor) else { return None }
  let html = try {
    let lexer = ctor(options)
    let formatter = get_html_formatter(options)
    formatter.format(lexer.get_tokens(source))
  } catch {
    _ => return None
  }
  Some(rstrip(html))
}

///|
let css_cache : Map[(String, String), String] = Map([])

///|
/// `Pygments.css(selector, style:)`: the style definitions of the HTML
/// formatter, right-stripped.
fn css(selector : String, style : String) -> String {
  let key = (selector, style)
  match css_cache.get(key) {
    Some(cached) => return cached
    None => ()
  }
  let defs = @py_formatters.HtmlFormatter::new(options={ "style": style }).get_style_defs(
    arg=selector,
  ) catch {
    _ => return ""
  }
  let res = rstrip(defs)
  css_cache[key] = res
  res
}

///|
/// Make Pygments the converter's highlighter for `source-highlighter:
/// pygments`.
pub fn register() -> Unit {
  @asciidoctor_pdf.register_pygments({
    find_lexer,
    find_lexer_by_mimetype,
    highlight,
    css,
    styles: all_styles,
  })
}
