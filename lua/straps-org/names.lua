local M = {}

local IN_LATEX = {}
local USUAL = {}
for code, words in pairs({ en = "english american british UKenglish USenglish canadian australian", de = "ngerman german naustrian nswissgerman austrian",
  fr = "french francais acadian canadien", es = "spanish", it = "italian", nl = "dutch", pt = "portuguese portuges brazilian brazil",
  sv = "swedish", da = "danish", pl = "polish", cs = "czech", nb = "norsk", nn = "nynorsk", fi = "finnish", hu = "hungarian magyar",
  ru = "russian", uk = "ukrainian", el = "greek", tr = "turkish", ro = "romanian", sk = "slovak", ca = "catalan" }) do
  USUAL[code] = words:match("%a+")
  for word in words:gmatch("%a+") do IN_LATEX[word] = code end
end

local REGIONS = { ["pt-br"] = "brazilian", ["en-gb"] = "british", ["de-at"] = "naustrian", ["de-ch"] = "nswissgerman" }

function M.in_latex(language)
  local code = language:lower():gsub("_", "-")
  return REGIONS[code] or USUAL[code:match("^%a+")]
end

function M.language_of(options)
  local last
  for option in options:gmatch("[^,%s]+") do
    if option:find("^main=") then return IN_LATEX[option:sub(6)] end
    last = IN_LATEX[option] or last
  end
  return last
end

local KNOWN = {
  en = { contents = "Contents", footnotes = "Footnotes", listing = "Listing", abstract = "Abstract", theorem = "Theorem", lemma = "Lemma", corollary = "Corollary",
    definition = "Definition", definitions = "Definitions", example = "Example", examples = "Examples", fact = "Fact", proof = "Proof" },
  de = { contents = "Inhaltsverzeichnis", footnotes = "Fußnoten", listing = "Listing", abstract = "Zusammenfassung", theorem = "Satz", corollary = "Korollar",
    definitions = "Definitionen", example = "Beispiel", examples = "Beispiele", fact = "Fakt", proof = "Beweis" },
  fr = { contents = "Table des matières", footnotes = "Notes de bas de page", listing = "Programme", abstract = "Résumé", theorem = "Théorème", lemma = "Lemme",
    corollary = "Corollaire", definition = "Définition", definitions = "Définitions", example = "Exemple", examples = "Exemples",
    fact = "Fait", proof = "Démonstration" },
  es = { contents = "Índice", footnotes = "Notas al pie", listing = "Listado", abstract = "Resumen", theorem = "Teorema", lemma = "Lema", corollary = "Corolario",
    definition = "Definición", definitions = "Definiciones", example = "Ejemplo", examples = "Ejemplos", fact = "Hecho",
    proof = "Demostración" },
  it = { contents = "Indice", footnotes = "Note a piè di pagina", listing = "Listato", abstract = "Sommario", theorem = "Teorema", corollary = "Corollario",
    definition = "Definizione", definitions = "Definizioni", example = "Esempio", examples = "Esempi", fact = "Fatto",
    proof = "Dimostrazione" },
  nl = { contents = "Inhoudsopgave", footnotes = "Voetnoten", listing = "Listing", abstract = "Samenvatting", theorem = "Stelling", corollary = "Gevolg",
    definition = "Definitie", definitions = "Definities", example = "Voorbeeld", examples = "Voorbeelden", fact = "Feit",
    proof = "Bewijs" },
  pt = { contents = "Sumário", footnotes = "Notas de rodapé", listing = "Listagem", abstract = "Resumo", theorem = "Teorema", lemma = "Lema",
    corollary = "Corolário", definition = "Definição", definitions = "Definições", example = "Exemplo", examples = "Exemplos",
    fact = "Fato", proof = "Demonstração" },
  sv = { contents = "Innehåll", footnotes = "Fotnoter", listing = "Kodlista", abstract = "Sammanfattning", theorem = "Sats", corollary = "Korollarium",
    definitions = "Definitioner", example = "Exempel", examples = "Exempel", fact = "Faktum", proof = "Bevis" },
  da = { contents = "Indhold", footnotes = "Fodnoter", listing = "Programudskrift", abstract = "Resumé", theorem = "Sætning", corollary = "Korollar",
    definitions = "Definitioner", example = "Eksempel", examples = "Eksempler", fact = "Faktum", proof = "Bevis" },
  pl = { contents = "Spis treści", footnotes = "Przypisy", listing = "Listing", abstract = "Streszczenie", theorem = "Twierdzenie", lemma = "Lemat",
    corollary = "Wniosek", definition = "Definicja", definitions = "Definicje", example = "Przykład", examples = "Przykłady",
    fact = "Fakt", proof = "Dowód" },
  cs = { contents = "Obsah", footnotes = "Poznámky pod čarou", listing = "Výpis", abstract = "Abstrakt", theorem = "Věta", corollary = "Důsledek",
    definition = "Definice", definitions = "Definice", example = "Příklad", examples = "Příklady", fact = "Fakt", proof = "Důkaz" },
}

function M.of(kind, language)
  local own = KNOWN[(language or "en"):lower():match("^%a+") or "en"] or KNOWN.en
  return own[kind] or KNOWN.en[kind]
end

return M
