///|
// Rouge's themes (lib/rouge/theme.rb, themes/*.rb, and asciidoctor-pdf's
// asciidoctor_pdf_default): the style of each token type, generated from
// Rouge itself (themes_data.mbt).

///|
/// The style a theme gives a token type (Rouge's `Theme::Style`): colors as
/// the theme writes them (`#888`, `#a61717`), unset when None.
pub(all) struct TokenStyle {
  fg : String?
  bg : String?
  bold : Bool
  italic : Bool
  underline : Bool
}

///|
/// A Rouge theme: the styles it sets (or inherits) by token type.
pub struct Theme {
  name : String
  priv styles : Map[String, TokenStyle]
  priv resolved : Map[String, TokenStyle?]
  priv text_style : TokenStyle?
}

///|
let theme_cache : Map[String, Theme] = Map([])

///|
fn build_theme(
  name : String,
  entries : Array[(String, String, String, Bool, Bool, Bool)],
) -> Theme {
  let styles = Map([])
  for s in entries {
    styles[s.0] = {
      fg: if s.1 == "" {
        None
      } else {
        Some(s.1)
      },
      bg: if s.2 == "" {
        None
      } else {
        Some(s.2)
      },
      bold: s.3,
      italic: s.4,
      underline: s.5,
    }
  }
  let theme : Theme = {
    name,
    styles,
    resolved: Map([]),
    text_style: styles.get("Text"),
  }
  // Pre-resolve every standard Rouge token type once per active theme so
  // `style_for` avoids parent-chain substring allocations on every token.
  for entry in token_table {
    let tok = entry.0
    theme.resolved[tok] = match theme.own_style(tok) {
      Some(s) => Some(s)
      None => theme.text_style
    }
  }
  theme
}

///|
/// The theme registered as `name` (Rouge's `Theme.find`).
pub fn Theme::find(name : String) -> Theme? {
  if theme_cache.get(name) is Some(t) {
    return Some(t)
  }
  for entry in theme_table {
    if entry.0 == name {
      let t = build_theme(entry.0, entry.1)
      theme_cache[name] = t
      return Some(t)
    }
  }
  None
}

///|
/// asciidoctor-pdf's default theme (`asciidoctor_pdf_default`, a variation
/// on pastie).
pub fn Theme::default() -> Theme {
  Theme::find("asciidoctor_pdf_default").unwrap()
}

///|
/// The names of the registered themes.
pub fn Theme::names() -> Array[String] {
  theme_table.map(e => e.0)
}

///|
/// The style of the nearest of `tok` and its ancestors that has one
/// (Rouge's `get_own_style`).
fn Theme::own_style(self : Theme, tok : String) -> TokenStyle? {
  let mut t = tok
  while true {
    if self.styles.get(t) is Some(s) {
      return Some(s)
    }
    match token_parent(t) {
      Some(p) => t = p
      None => break
    }
  }
  None
}

///|
/// The style of `tok` (Rouge's `CSSTheme#style_for`): its own or an
/// ancestor's, else the theme's `Text` style, else None.
pub fn Theme::style_for(self : Theme, tok : String) -> TokenStyle? {
  if self.resolved.get(tok) is Some(cached) {
    return cached
  }
  let res = match self.own_style(tok) {
    Some(s) => Some(s)
    None => self.text_style
  }
  self.resolved[tok] = res
  res
}
