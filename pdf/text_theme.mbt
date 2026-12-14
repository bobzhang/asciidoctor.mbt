///|
// The theme's settings for inline text (asciidoctor-pdf's
// `FormattedText::Transform` and its `@theme_settings`): the `button`,
// `codespan`, `kbd`, `link`, `mark` and `menu` categories for their tags,
// and the `role_<name>_*` keys for the roles of an element's `class`.

///|
/// Pre-resolved theme settings for an inline category (`codespan`, `kbd`,
/// `button`, `menu`, `mark`, `link`) or themed `role_<name>`.
priv struct CategoryStyle {
  font_color : Color?
  font_family : String?
  font_size : @theme.Value
  font_style : String?
  text_decoration : String?
  background_color : Color?
  border_offset : Double?
  text_transform : String?
  has_style_or_dec : Bool
}

///|
/// Pointer-keyed per-theme cache of base font settings, inline category styles,
/// and themed roles. Automatically invalidated via `physical_equal` whenever
/// `current_theme.val` changes.
priv struct ThemeCache {
  theme : @theme.Theme
  base_font_family : String
  base_font_size : Double
  base_font_color : Color
  base_font_style : (Bool, Bool)
  base_line_height : Double
  base_text_style : Style
  big_ratio : Double
  small_ratio : Double
  codespan : CategoryStyle
  kbd : CategoryStyle
  button : CategoryStyle
  menu : CategoryStyle
  mark : CategoryStyle
  link : CategoryStyle
  roles : Map[String, CategoryStyle]
}

///|
let theme_cache_ref : Ref[ThemeCache?] = { val: None, }

///|
fn load_category_style(
  theme : @theme.Theme,
  category : String,
  family_key? : String,
  decoration~ : Bool = false,
  background~ : Bool = true,
  always_border_offset~ : Bool = false,
) -> CategoryStyle {
  let bg = if background {
    value_color(theme[category + "_background_color"])
  } else {
    None
  }
  let has_border = background &&
    value_num(theme[category + "_border_width"]).unwrap_or(0.0) > 0.0
  let border_offset = if always_border_offset || bg is Some(_) || has_border {
    value_num(theme[category + "_border_offset"])
  } else {
    None
  }
  let font_style = value_str(theme[category + "_font_style"])
  let text_decoration = if decoration {
    value_str(theme[category + "_text_decoration"])
  } else {
    None
  }
  {
    font_color: value_color(theme[category + "_font_color"]),
    font_family: value_str(
      theme[family_key.unwrap_or(category + "_font_family")],
    ),
    font_size: theme[category + "_font_size"],
    font_style,
    text_decoration,
    background_color: bg,
    border_offset,
    text_transform: value_str(theme[category + "_text_transform"]),
    has_style_or_dec: theme.has(category + "_font_style") ||
    theme.has(category + "_text_decoration"),
  }
}

///|
fn build_theme_cache(theme : @theme.Theme) -> ThemeCache {
  let family = value_str(theme["base_font_family"]).unwrap_or("Helvetica")
  let size = value_num(theme["base_font_size"]).unwrap_or(12.0)
  let color = value_color(theme["base_font_color"]).unwrap_or(rgb_hex(0))
  let (doc_bold, doc_italic) = font_style_of(
    value_str(theme["base_font_style"]).unwrap_or("normal"),
  )
  let base_lh = value_num(theme["base_line_height"]).unwrap_or(1.0)
  let base_text_style = text_style(
    family~,
    size~,
    doc_bold~,
    doc_italic~,
    color~,
  )
  let rel = (which : String, fallback : Double) => {
    match value_num(theme["base_font_size_" + which]) {
      Some(sz) => (sz / size * 100000.0).round() / 100000.0
      None => fallback
    }
  }
  let roles : Map[String, CategoryStyle] = Map([])
  for key in theme.keys() {
    if key.has_prefix("role_") {
      let rest = key[5:]
      match rest.find("_") {
        Some(i) if i > 0 => {
          let role = rest[:i].to_owned()
          if !roles.contains(role) &&
            role_properties.contains(rest[i + 1:].to_owned()) {
            roles[role] = load_category_style(
              theme,
              "role_" + role,
              decoration=true,
              always_border_offset=true,
            )
          }
        }
        _ => ()
      }
    }
  }
  let kbd_family = if theme.has("kbd_font_family") {
    "kbd_font_family"
  } else {
    "codespan_font_family"
  }
  {
    theme,
    base_font_family: family,
    base_font_size: size,
    base_font_color: color,
    base_font_style: (doc_bold, doc_italic),
    base_line_height: base_lh,
    base_text_style,
    big_ratio: rel("large", 1.1667),
    small_ratio: rel("small", 0.8333),
    codespan: load_category_style(theme, "codespan"),
    kbd: load_category_style(theme, "kbd", family_key=kbd_family),
    button: load_category_style(theme, "button"),
    menu: load_category_style(theme, "menu", background=false),
    mark: load_category_style(theme, "mark"),
    link: load_category_style(theme, "link", decoration=true),
    roles,
  }
}

///|
fn theme_cache() -> ThemeCache {
  let theme = current_theme.val
  match theme_cache_ref.val {
    Some(c) if physical_equal(c.theme, theme) => c
    _ => {
      let c = build_theme_cache(theme)
      theme_cache_ref.val = Some(c)
      c
    }
  }
}

///|
fn apply_cached_category(
  style : Style,
  setting : String,
  cat : CategoryStyle,
  check_style_flag~ : Bool = false,
) -> Style {
  let mut s = style
  match cat.font_color {
    Some(color) => s = { ..s, color, }
    None => ()
  }
  match cat.font_family {
    Some(family) => s = { ..s, family, font_set: true, }
    None => ()
  }
  match resolve_font_size(cat.font_size, s.size) {
    Some(size) => s = { ..s, size, }
    None => ()
  }
  if !check_style_flag || cat.has_style_or_dec {
    s = apply_text_styles(s, setting, cat.font_style, cat.text_decoration)
  }
  match cat.background_color {
    Some(color) => s = { ..s, background: Some(color), }
    None => ()
  }
  match cat.border_offset {
    Some(offset) => s = { ..s, border_offset: offset, }
    None => ()
  }
  match cat.text_transform {
    Some("none") => s = { ..s, text_transform: None, }
    Some(transform) => s = { ..s, text_transform: Some(transform), }
    None => ()
  }
  s
}

///|
/// Merge a theme's `font_style` and `text_decoration` into `style`
/// (`update_fragment`): `normal` (of `normal_italic`) drops the bold and
/// italic the text has, but only the first time the setting is applied
/// (asciidoctor-pdf deletes it from the theme's own set as it applies it).
fn apply_text_styles(
  style : Style,
  setting : String,
  font_style : String?,
  text_decoration : String?,
) -> Style {
  let mut s = style
  match font_style {
    Some(fs) => {
      if fs == "normal_italic" && !session().normal_spent.contains(setting) {
        session().normal_spent[setting] = true
        s = { ..s, bold: false, italic: false, }
      }
      let (bold, italic) = font_style_of(fs)
      if bold {
        s = { ..s, bold: true, }
      }
      if italic {
        s = { ..s, italic: true, }
      }
    }
    None => ()
  }
  match text_decoration {
    Some("underline") => s = { ..s, underline: true, }
    Some("line-through") => s = { ..s, strike: true, }
    _ => ()
  }
  s
}

///|
/// The roles of an element's `class`, applied in order: each role's
/// `role_<name>_*` theme keys (a role name with an underscore cannot have
/// any, as asciidoctor-pdf splits the key at the first one), else the
/// built-in `underline`, `line-through`, `big` and `small`; and `wj`, a
/// word joiner.
fn apply_roles(style : Style, classes : String) -> Style {
  let cache = theme_cache()
  let mut s = style
  for role in classes.split(" ") {
    let role = role.to_owned()
    if role == "" {
      continue
    }
    if role == "wj" {
      s = { ..s, wj: true, }
    }
    match cache.roles.get(role) {
      Some(cat) =>
        s = apply_cached_category(s, "role_" + role, cat, check_style_flag=true)
      None =>
        match role {
          "underline" => s = { ..s, underline: true, }
          "line-through" => s = { ..s, strike: true, }
          "big" => s = { ..s, size: s.size * cache.big_ratio, }
          "small" => s = { ..s, size: s.size * cache.small_ratio, }
          _ => ()
        }
    }
  }
  s
}

///|
/// The properties a role's theme keys can set (`ThemeKeyToFragmentProperty`
/// and the styles).
let role_properties : Array[String] = [
  "background_color", "border_color", "border_offset", "border_radius", "border_width",
  "font_color", "font_family", "font_size", "text_decoration_color", "text_decoration_width",
  "text_transform", "font_style", "text_decoration",
]

///|
/// asciidoctor-pdf's `TextTransformer#transform_text`: `uppercase`,
/// `lowercase`, `capitalize` (each run of non-blank characters
/// capitalized, as Ruby's `capitalize` does) or `smallcaps`, applied to
/// the text between tags and character references only; anything else
/// leaves the text as it is.
fn transform_text(text : String, transform : String) -> String {
  match transform {
    "uppercase" => pcdata_map(text, @core.ruby_upcase)
    "lowercase" =>
      if text.contains("<") {
        // TagFilterRx: character references are lowercased too
        pcdata_map(text, @core.ruby_downcase, entities=false)
      } else {
        @core.ruby_downcase(text)
      }
    "capitalize" => pcdata_map(text, capitalize_words)
    "smallcaps" => pcdata_map(text, smallcaps)
    _ => text
  }
}

///|
/// The length of the markup at `i` that `PCDATAFilterRx` leaves alone: a
/// tag (`<[^>]+>`), or with `entities` a character reference
/// (`&#?[a-z\d]+;`); 0 when there is none.
fn pcdata_markup_at(text : String, i : Int32, entities : Bool) -> Int32 {
  let n = text.length()
  if text[i] == '<' {
    let mut j = i + 1
    while j < n && text[j] != '>' {
      j += 1
    }
    if j < n && j > i + 1 {
      j + 1 - i
    } else {
      0
    }
  } else if entities && text[i] == '&' {
    let mut j = i + 1
    if j < n && text[j] == '#' {
      j += 1
    }
    let start = j
    while j < n &&
          (
            (text[j] >= 'a' && text[j] <= 'z') ||
            (text[j] >= '0' && text[j] <= '9')
          ) {
      j += 1
    }
    if j > start && j < n && text[j] == ';' {
      j + 1 - i
    } else {
      0
    }
  } else {
    0
  }
}

///|
/// `string.gsub(PCDATAFilterRx) { $2 ? f($2) : $1 }` (`TagFilterRx`
/// without `entities`), when the text has markup (`XMLMarkupRx`); `f` of
/// the whole text otherwise. A `&` or `<` that starts no markup matches
/// neither group and is kept as is.
fn pcdata_map(
  text : String,
  f : (String) -> String,
  entities~ : Bool = true,
) -> String {
  let n = text.length()
  let mut has_markup = false
  for i in 0..<n {
    if text[i] == '<' || (entities && pcdata_markup_at(text, i, true) > 0) {
      has_markup = true
      break
    }
  }
  if !has_markup {
    return f(text)
  }
  let sb = StringBuilder()
  let mut i = 0
  while i < n {
    let markup = pcdata_markup_at(text, i, entities)
    if markup > 0 {
      sb.write_string(text.unsafe_substring(start=i, end=i + markup))
      i += markup
      continue
    }
    if text[i] == '<' || (entities && text[i] == '&') {
      sb.write_char(text[i].unsafe_to_char())
      i += 1
      continue
    }
    let start = i
    while i < n && text[i] != '<' && !(entities && text[i] == '&') {
      i += 1
    }
    sb.write_string(f(text.unsafe_substring(start~, end=i)))
  }
  sb.to_string()
}

///|
/// `capitalize_words`: `string.gsub(/\p{Graph}+/) { $&.capitalize }`.
fn capitalize_words(text : String) -> String {
  let sb = StringBuilder()
  let word = StringBuilder()
  let flush = () => {
    let w = word.to_string()
    if w != "" {
      sb.write_string(@core.ruby_capitalize(w))
      word.reset()
    }
  }
  for c in text {
    if c.is_whitespace() || c.to_int() < 0x20 || c.to_int() == 0x7f {
      flush()
      sb.write_char(c)
    } else {
      word.write_char(c)
    }
  }
  flush()
  sb.to_string()
}

///|
/// `smallcaps`: `string.tr 'a-z', 'ᴀʙᴄᴅᴇғɢʜɪᴊᴋʟᴍɴoᴘǫʀsᴛᴜᴠᴡxʏᴢ'`.
fn smallcaps(text : String) -> String {
  let chars = "ᴀʙᴄᴅᴇғɢʜɪᴊᴋʟᴍɴoᴘǫʀsᴛᴜᴠᴡxʏᴢ".to_array()
  let sb = StringBuilder()
  for c in text {
    if c >= 'a' && c <= 'z' {
      sb.write_char(chars[c.to_int() - 'a'.to_int()])
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// The style a tag gives its content.
fn tag_style(tag : String, attrs : Map[String, String], style : Style) -> Style {
  match tag {
    "strong" | "b" => { ..style, bold: true, }
    "em" | "i" => { ..style, italic: true, }
    "code" => apply_cached_category(style, "codespan", theme_cache().codespan)
    "kbd" => apply_cached_category(style, "kbd", theme_cache().kbd)
    "button" => apply_cached_category(style, "button", theme_cache().button)
    "menu" => apply_cached_category(style, "menu", theme_cache().menu)
    "mark" => apply_cached_category(style, "mark", theme_cache().mark)
    "sup" => { ..style, size: style.size * 0.583, script: 1, }
    "sub" => { ..style, size: style.size * 0.583, script: -1, }
    "u" => { ..style, underline: true, }
    "del" | "s" | "strikethrough" => { ..style, strike: true, }
    "a" =>
      match attrs.get("href") {
        Some(href) =>
          apply_cached_category(
            { ..style, link: Some(Uri(href)), },
            "link",
            theme_cache().link,
          )
        None =>
          match attrs.get("anchor") {
            Some(anchor) =>
              apply_cached_category(
                { ..style, link: Some(Named(pdf_anchor_name(anchor))), },
                "link",
                theme_cache().link,
              )
            None => style
          }
      }
    "font" | "color" | "span" => {
      let mut s = style
      match attrs.get("size") {
        Some(size) => s = { ..s, size: parse_size(size, s.size), }
        None => ()
      }
      match attrs.get("name") {
        Some(family) => s = { ..s, family, font_set: true, }
        None => ()
      }
      match
        (match attrs.get("color") {
          Some(c) => Some(c)
          None => attrs.get("rgb")
        }) {
        Some(color) =>
          match parse_color(color) {
            Some(c) => s = { ..s, color: c, }
            None => ()
          }
        None => ()
      }
      match attrs.get("style") {
        Some(css) if tag == "span" => span_style(css, s)
        _ => s
      }
    }
    _ => style
  }
}

///|
/// The `style` attribute of a `<span>` (asciidoctor-pdf's Transform, for
/// syntax highlighters): `color` and `background-color` (`#` and three to
/// six hex digits), `font-weight: bold`, `font-style: italic`; spaces are
/// ignored, other properties too.
fn span_style(css : String, style : Style) -> Style {
  let mut s = style
  let hex = fn(value : String) -> Color? {
    let n = value.length()
    if !value.has_prefix("#") || n < 4 || n > 7 {
      return None
    }
    for c in value[1:] {
      if !c.is_ascii_hexdigit() {
        return None
      }
    }
    if n == 7 {
      parse_color(value)
    } else {
      let sb = StringBuilder()
      for c in value[1:4] {
        sb.write_char(c)
        sb.write_char(c)
      }
      parse_color(sb.to_string())
    }
  }
  for decl in css.replace_all(old=" ", new="").split(";") {
    let decl = decl.to_owned()
    let (name, value) = match decl.find(":") {
      Some(i) => (decl[:i].to_owned(), decl[i + 1:].to_owned())
      None => (decl, "")
    }
    match name {
      "color" =>
        match hex(value) {
          Some(c) => s = { ..s, color: c, }
          None => ()
        }
      "font-weight" => if value == "bold" { s = { ..s, bold: true, } }
      "font-style" => if value == "italic" { s = { ..s, italic: true, } }
      "background-color" =>
        match hex(value) {
          Some(c) => s = { ..s, background: Some(c), }
          None => ()
        }
      _ => ()
    }
  }
  s
}
