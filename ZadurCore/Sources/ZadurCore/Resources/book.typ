// Zadur – Buchsatz (Pandoc-Vorlage für Typst)
// 13,5 × 21 cm, Blocksatz mit Silbentrennung, Einzug, Kolumnentitel (links Autor:in, rechts das
// Kapitel), Kapitel beginnen auf rechten Seiten, Titelei mit Impressum (Rechte, Lizenz, Fassung),
// Widmung und Motto auf eigenen rechten Seiten.

#let scenebreak() = block(width: 100%, above: 1.2em, below: 1.2em, align(center, text(fill: luma(60))[⁂]))
#let horizontalRule = scenebreak()
#let divider() = scenebreak()

#set document(
  title: [$title$],
  author: ($for(author)$"$author$"$sep$, $endfor$),
)
#set text(
  lang: "$typst-lang$",
$if(typst-region)$
  region: "$typst-region$",
$endif$
  font: ("Iowan Old Style", "Palatino", "Libertinus Serif"),
  size: 10.5pt,
  hyphenate: true,
)
$if(zadur-keep-quotes)$
#set smartquote(enabled: false)
$endif$
#set par(justify: true, leading: 0.7em, spacing: 0.7em, first-line-indent: 1.1em)

#let book-title = [$title$]
#let book-author = [$for(author)$$author$$sep$, $endfor$]

// Before every break to a right-hand page there is a marker <zadur-odd>. A left-hand page is
// empty when such a break skipped it: the marker is on the page before, below other content, or
// at the very top of this page with nothing before it. Empty pages get no running head and no number.
#let zadur-top = 2.1cm
#let empty-page() = {
  let p = here().page()
  if calc.odd(p) { return false }
  query(<zadur-odd>).any(m => {
    let at = m.location().position()
    (at.page == p - 1 and at.y > zadur-top + 1pt) or (at.page == p and at.y <= zadur-top + 1pt)
  })
}
#let to-right-page() = {
  [#metadata(none) <zadur-odd>]
  pagebreak(weak: true, to: "odd")
}

#let running-head() = context {
  if empty-page() { return }
  let page-number = here().page()
  // No running head on pages where a chapter or part begins.
  let starts = query(heading.where(level: 1)).filter(h => h.location().page() == page-number)
  let starts2 = query(heading.where(level: 2)).filter(h => h.location().page() == page-number)
  if starts.len() > 0 or starts2.len() > 0 { return }
  set text(size: 8pt, tracking: 0.06em)
  if calc.even(page-number) {
    upper(book-author)
  } else {
    // The chapter, or a book page with a heading (an afterword is a level-1 heading also in books with parts).
    let chapters = query($if(zadur-has-parts)$heading.where(level: 1).or(heading.where(level: 2))$else$heading.where(level: 1)$endif$.before(here()))
    h(1fr)
    if chapters.len() > 0 { upper(chapters.last().body) } else { upper(book-title) }
  }
}

#set page(
  width: 13.5cm,
  height: 21cm,
  binding: left,
  margin: (inside: 2cm, outside: 1.6cm, top: zadur-top, bottom: 2.3cm),
  header: running-head(),
  footer: context if not empty-page() { align(center, text(size: 8.5pt, counter(page).display())) },
)

// Headings are blocks, so the paragraph after them starts without indent.
#show heading.where(level: 1): it => {
  to-right-page()
  v(24%)
  block(width: 100%, below: 2.6em, align(center, text(size: 15pt, style: "italic", weight: "regular", it.body)))
}
#show heading.where(level: 2): it => {
  to-right-page()
  v(24%)
  block(width: 100%, below: 2.4em, align(center, text(size: 14pt, style: "italic", weight: "regular", it.body)))
}
#show heading.where(level: 3): it => block(above: 1.4em, below: 0.9em, align(center, text(size: 9.5pt, tracking: 0.08em, upper(it.body))))
// Quotes (a letter, an epigraph …): indented on both sides, a little smaller, with air around.
#show quote.where(block: true): it => block(above: 1.1em, below: 1.1em, inset: (left: 1.2em, right: 1.2em), text(size: 9.5pt, it.body))

// Book pages without a heading (zadur.lua): a dedication, a motto, each on a right-hand page.
#let zadur-dedication(body) = {
  to-right-page()
  page(header: none, footer: none)[
    #set par(first-line-indent: 0pt, justify: false)
    #v(24%)
    #align(center, text(style: "italic", body))
  ]
}
#let zadur-epigraph(body) = {
  to-right-page()
  page(header: none, footer: none)[
    #set par(first-line-indent: 0pt, justify: false)
    #v(24%)
    #align(right, block(width: 72%, align(right, text(size: 9.5pt, body))))
  ]
}
#let zadur-untitled(body) = {
  to-right-page()
  body
}

// Titelei
#set page(header: none, footer: none)
$if(zadur-cover)$
#page(margin: 0pt)[#image("$zadur-cover$", width: 100%, height: 100%, fit: "cover")]
#page[]
$endif$
#page[
  #set par(first-line-indent: 0pt, justify: false)
  #v(22%)
  #align(center)[
    #text(size: 11pt, tracking: 0.08em)[#upper(book-author)]
    #v(1.6em)
    #text(size: 22pt, style: "italic")[#book-title]
  ]
]
#page[
  #set par(first-line-indent: 0pt, justify: false)
  #set text(size: 8pt)
  #v(1fr)
  $zadur-rights$

  $zadur-license$

  $zadur-version-line$ \
  Gesetzt mit Zadur aus der $if(zadur-font)$$zadur-font$$else$Iowan Old Style$endif$.
]

#set page(header: running-head(), footer: context if not empty-page() { align(center, text(size: 8.5pt, counter(page).display())) })
#counter(page).update(1)

$body$
