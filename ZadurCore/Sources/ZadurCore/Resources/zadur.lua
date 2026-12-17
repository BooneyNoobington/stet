-- Zadur: makes markup from any scene (also from old versions) safe for every output format.

-- A link without a target ("[text]()") becomes its text. Typst refuses empty URLs.
function Link(el)
  if el.target == nil or el.target == "" then
    return el.content
  end
end

-- An image whose file isn't there becomes its caption, instead of failing the whole export.
function Image(el)
  if el.src:match("^%a[%w+.-]*://") then
    return nil
  end
  local file = io.open(el.src, "r")
  if file then
    file:close()
    return nil
  end
  return el.caption
end

-- Book pages without a heading (Crea §3.4): a dedication, a motto, or another page whose scene
-- has no title. Each stands on a page of its own; the templates set them (`zadur-dedication` …).
local pages = { ["zadur-dedication"] = "dedication", ["zadur-epigraph"] = "epigraph", ["zadur-untitled"] = "untitled" }

function Div(el)
  local kind
  for class, name in pairs(pages) do
    if el.classes:includes(class) then kind = name end
  end
  if not kind then return nil end

  if FORMAT:match("typst") then
    local blocks = { pandoc.RawBlock("typst", "#zadur-" .. kind .. "[") }
    for _, block in ipairs(el.content) do table.insert(blocks, block) end
    table.insert(blocks, pandoc.RawBlock("typst", "]"))
    return blocks
  elseif FORMAT:match("epub") then
    -- A file of its own needs a heading; this one is hidden (epub.css) and not in the contents.
    local attributes = {}
    if kind ~= "untitled" then attributes["epub:type"] = kind end
    local title = el.attributes["title"] or ""
    local heading = pandoc.Header(1, title, pandoc.Attr("", { "unnumbered", "unlisted", "zadur-hidden", "zadur-" .. kind }, attributes))
    local blocks = { heading }
    for _, block in ipairs(el.content) do table.insert(blocks, block) end
    return blocks
  elseif FORMAT:match("docx") then
    local pagebreak = pandoc.RawBlock("openxml", '<w:p><w:r><w:br w:type="page"/></w:r></w:p>')
    el.attributes["title"] = nil
    el.attributes["custom-style"] = kind == "epigraph" and "Motto" or (kind == "dedication" and "Widmung" or "Seite")
    return { pagebreak, el, pagebreak }
  end
  el.attributes["title"] = nil
  return el
end
