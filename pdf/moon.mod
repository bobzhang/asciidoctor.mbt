name = "bobzhang/asciidoctor-pdf"

version = "0.2.6"

readme = "README.mbt.md"

repository = "https://github.com/bobzhang/asciidoctor.mbt"

license = "MIT"

keywords = [ "asciidoc", "asciidoctor", "asciidoctor-pdf", "pdf" ]

description = "PDF backend for asciidoctor.mbt: a port of Asciidoctor PDF 2.3.27 with its themes and fonts bundled"

import {
  "bobzhang/asciidoctor@0.3.8",
  "bobzhang/prawn@0.2.5",
  "bobzhang/pygments@0.2.10",
  "moonbitlang/pagelayout@0.9.2",
  "moonbitlang/pdflite@0.4.11",
  "moonbitlang/async@0.22.11",
  "moonbit-community/yaml@0.0.10",
}

preferred_target = "native"
