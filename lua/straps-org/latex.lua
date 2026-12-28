local disk = require("straps-org.disk")

local M = {}
local uv = vim.uv

local MOST_PASSES, MOST_LOG, MOST_PROBLEMS = 4, 512 * 1024, 40
M.limits = { bytes = 500 * 1024 * 1024, seconds = 120 }
local PACKAGES = { sty = "package", cls = "class" }
local MISSING = "straps-org-missing:"
local WIDEST, HIGHEST = 4, 5
local LATE = "the export did not finish in %d seconds"

local SIGNS = {}
for char, command in ([[α \alpha β \beta γ \gamma δ \delta ε \varepsilon ζ \zeta η \eta θ \theta ι \iota κ \kappa λ \lambda μ \mu ν \nu ξ \xi
  ο o π \pi ρ \rho ς \varsigma σ \sigma τ \tau υ \upsilon φ \varphi χ \chi ψ \psi ω \omega Α A Β B Γ \Gamma Δ \Delta Ε E Ζ Z Η H Θ \Theta
  Ι I Κ K Λ \Lambda Μ M Ν N Ξ \Xi Ο O Π \Pi Ρ P Σ \Sigma Τ T Υ \Upsilon Φ \Phi Χ X Ψ \Psi Ω \Omega ≤ \leq ≥ \geq ≠ \neq ≈ \approx ≡ \equiv
  ∼ \sim ≪ \ll ≫ \gg ∈ \in ∉ \notin ∋ \ni ∞ \infty ∑ \sum ∏ \prod ∫ \int √ \surd ∂ \partial ∇ \nabla ∀ \forall ∃ \exists ∧ \wedge ∨ \vee
  ∩ \cap ∪ \cup ⊂ \subset ⊃ \supset ⊆ \subseteq ⊇ \supseteq ∅ \emptyset ⊕ \oplus ⊗ \otimes ⊥ \perp ∠ \angle ∝ \propto ⋅ \cdot − - ∘ \circ
  ← \leftarrow → \rightarrow ↑ \uparrow ↓ \downarrow ↔ \leftrightarrow ⇐ \Leftarrow ⇒ \Rightarrow ⇔ \Leftrightarrow ↦ \mapsto
  ✓ \checkmark ✔ \checkmark ✗ \times ✘ \times ☐ \square ■ \blacksquare □ \square ▶ \blacktriangleright ★ \bigstar ◆ \blacklozenge
  ′ {}' ″ {}'' ℕ \mathbb{N} ℤ \mathbb{Z} ℚ \mathbb{Q} ℝ \mathbb{R} ℂ \mathbb{C} ● \bullet ○ \circ]]):gmatch("(%S+)%s+(%S+)") do
  SIGNS[char] = "\\ensuremath{" .. command .. "}"
end
for char, command in ([[ά \acute{\alpha} έ \acute{\varepsilon} ή \acute{\eta} ί \acute{\iota} ό \acute{o} ύ \acute{\upsilon} ώ \acute{\omega}
  ϊ \ddot{\iota} ϋ \ddot{\upsilon} ΐ \acute{\ddot{\iota}} ΰ \acute{\ddot{\upsilon}} Ά {}'A Έ {}'E Ή {}'H Ί {}'I Ό {}'O Ύ {}'\Upsilon
  Ώ {}'\Omega Ϊ \ddot{I} Ϋ \ddot{\Upsilon} ϑ \vartheta ϕ \phi ϵ \epsilon ℓ \ell ℏ \hbar ⌈ \lceil ⌉ \rceil ⌊ \lfloor ⌋ \rfloor ∥ \parallel ∖ \setminus
  ⟶ \longrightarrow ⟵ \longleftarrow ☑ \rlap{\checkmark}\square ↪ \hookrightarrow]]):gmatch("(%S+)%s+(%S+)") do
  SIGNS[char] = "\\ensuremath{" .. command .. "}"
end
for char, ends in ([[─ lr ━ lr │ ud ┃ ud ┌ dr ┐ dl └ ur ┘ ul ├ udr ┤ udl ┬ dlr ┴ ulr ┼ udlr ═ lr ║ ud ╔ dr ╗ dl ╚ ur ╝ ul ╠ udr ╣ udl ╦ dlr ╩ ulr
  ╬ udlr ╭ dr ╮ dl ╯ ul ╰ ur ╴ l ╵ u ╶ r ╷ d ┄ lr ┆ ud ┈ lr ┊ ud ┏ dr ┓ dl ┗ ur ┛ ul ┣ udr ┫ udl ┳ dlr ┻ ulr ╋ udlr]]):gmatch("(%S+)%s+(%S+)") do
  local has = {}
  for name in ("lrud"):gmatch(".") do has[#has + 1] = ends:find(name, 1, true) and "{1}" or "{0}" end
  SIGNS[char] = "\\strapsorgline" .. table.concat(has)
end
for code, width in pairs({ [0x2002] = ".5em", [0x2003] = "1em", [0x2004] = ".33em", [0x2005] = ".25em", [0x2006] = ".17em",
  [0x2009] = ".17em", [0x200A] = ".1em" }) do SIGNS[vim.fn.nr2char(code, true)] = "\\hspace{" .. width .. "}" end

M.defined = { bm = "\\boldsymbol", coloneqq = "\\mathrel{\\mathop:}\\mathrel{\\mkern-1.2mu}=",
  eqqcolon = "=\\mathrel{\\mkern-1.2mu}\\mathrel{\\mathop:}",
  mathscr = "\\mathcal", degree = "\\ensuremath{{}^\\circ}", omicron = "o", lt = "<", gt = ">", dollar = "\\$", plus = "+", minus = "-",
  middot = "\\cdot", sterling = "\\pounds" }
for name, letter in ("Alpha A Beta B Epsilon E Zeta Z Eta H Iota I Kappa K Mu M Nu N Omicron O Rho P Tau T Chi X"):gmatch("(%a+) (%a)") do
  M.defined[name] = "\\mathrm{" .. letter .. "}"
end
for name, command in ("cent cent curren currency euro euro permil perthousand reg registered trade trademark"):gmatch("(%a+) (%a+)") do
  M.defined[name] = "\\text{\\text" .. command .. "}"
end
local SCRIPT = "\\ifdefined\\mathscr\\else\\font\\strapsorgscript=rsfs10 \\relax"
  .. "\\ifx\\strapsorgscript\\nullfont\\else\\IfFileExists{mathrsfs.sty}{\\usepackage{mathrsfs}}{}\\fi\\fi\n"

M.defined.qed = "\\hfill\\ensuremath{\\square}"

M.names = {}
for _, sign in pairs(SIGNS) do for name in sign:gmatch("\\(%a+)") do M.names[name] = name ~= "strapsorgline" or nil end end
for _, code in ipairs({ 0xFE0F, 0xFE0E, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF }) do SIGNS[vim.fn.nr2char(code, true)] = "{}" end

local LINE_SIGN = [[
\DeclareRobustCommand\strapsorgline[4]{\leavevmode\begingroup\setbox0\hbox{0}\dimen0=\wd0 \dimen2=.5\wd0 \dimen4=.55ex
\hbox to\dimen0{\ifnum#1=1 \rlap{\vrule height\dimexpr\dimen4+.2pt depth\dimexpr.2pt-\dimen4 width\dimexpr\dimen2+.2pt}\fi
\ifnum#2=1 \rlap{\kern\dimexpr\dimen2-.2pt \vrule height\dimexpr\dimen4+.2pt depth\dimexpr.2pt-\dimen4 width\dimexpr\dimen2+.2pt}\fi
\ifnum#3=1 \rlap{\kern\dimexpr\dimen2-.2pt \vrule height\ht\strutbox depth-\dimen4 width.4pt}\fi
\ifnum#4=1 \rlap{\kern\dimexpr\dimen2-.2pt \vrule height\dimen4 depth\dp\strutbox width.4pt}\fi\hss}\endgroup}
]]

local IN_FORMULA = {}
for char, command in ([[× \times ÷ \div ± \pm ¬ \neg ° {}^\circ · \cdot µ \mu ← \leftarrow → \rightarrow ↑ \uparrow ↓ \downarrow ⟨ \langle
  ⟩ \rangle 〈 \langle 〉 \rangle ² {}^2 ³ {}^3 ¹ {}^1 … \ldots ‖ \Vert]]):gmatch("(%S+)%s+(%S+)") do IN_FORMULA[char] = command end

local UNDERLINE = [[\IfFileExists{ulem.sty}{\usepackage[normalem]{ulem}\DeclareRobustCommand\ul{\uline}\DeclareRobustCommand\st{\sout}}%
{\IfFileExists{soul.sty}{\usepackage{soul}}{\DeclareRobustCommand\ul[1]{\underline{#1}}%
\DeclareRobustCommand\st[1]{\leavevmode\setbox0\hbox{#1}\rlap{\rule[.5ex]{\wd0}{.4pt}}\box0}}}%
\providecommand\hl[1]{#1}]]

local function each_sign(text, visit)
  local seen = {}
  for char in text:gmatch("[\194-\244][\128-\191]+") do
    if not seen[char] then
      seen[char] = true
      visit(char, ("\\csname u8:\\detokenize{%s}\\endcsname"):format(char), vim.fn.char2nr(char, true))
    end
  end
end

local function signs_for(text, formulas)
  local out, has_lines = {}, false
  each_sign(text, function(char, name, code)
    local sign = SIGNS[char] or ("?\\typeout{%s%d}"):format(MISSING, code)
    has_lines = has_lines or vim.startswith(sign, "\\strapsorgline")
    out[#out + 1] = ("\\expandafter\\ifx%s\\relax\\expandafter\\gdef%s{%s}\\fi"):format(name, name, sign)
  end)
  each_sign(formulas, function(char, name, code)
    if SIGNS[char] and not IN_FORMULA[char] then return end
    local old = ("\\csname straps-org-text-%d\\endcsname"):format(code)
    local inside = IN_FORMULA[char] and IN_FORMULA[char] .. " " or "\\text{" .. old .. "}"
    out[#out + 1] = ("\\expandafter\\global\\expandafter\\let%s%s"):format((old:gsub("\\endcsname", "\\expandafter\\endcsname")), name)
      .. ("\\expandafter\\gdef%s{\\ifmmode%s\\else%s\\fi}"):format(name, inside, old)
  end)
  return (has_lines and LINE_SIGN or "") .. (#out > 0 and "\\AtBeginDocument{%\n" .. table.concat(out, "%\n") .. "}\n" or "")
end

local NUMBERS = [[
\makeatletter\DeclareRobustCommand\strapsorgnumber[1]{\def\@currentlabel{#1}}\makeatother
\DeclareRobustCommand\strapsorgnonumber[1]{\typeout{straps-org-unnumbered:#1}}
\AtBeginDocument{\strapsorgnumber{\protect\strapsorgnonumber{}}}
]]
local COUNTED = [[
\setcounter{secnumdepth}{%d}
\ifcsname c@maxsecnumdepth\endcsname\setcounter{maxsecnumdepth}{\value{secnumdepth}}\fi
%s\ifdefined\bookmarksetup\bookmarksetup{numbered}\fi
\makeatletter
\newcommand\strapsorghead[2]{\begingroup\c@secnumdepth-\maxdimen\count@#1\relax\ifcsname c@chapter\endcsname\else\advance\count@\@ne\fi
\ifcase\count@\or\chaptermark{#2}\or\sectionmark{#2}\or\subsectionmark{#2}\fi\endgroup}
\DeclareRobustCommand\strapsorgstep[2]{\ifnum#2>\c@secnumdepth\else\stepcounter{strapsorgdeep#1}%%
\protected@edef\@currentlabel{\csname thestrapsorgdeep#1\endcsname}\fi}
\DeclareRobustCommand\strapsorgdeep[2]{\ifnum#2>\c@secnumdepth\expandafter\ignorespaces\else\csname thestrapsorgdeep#1\endcsname\fi}
\makeatother
]]
local CONTENTS = [[
\makeatletter
\newif\ifstrapsorglisted
\newcommand\strapsorghere[1]{}
\newcommand\strapsorgtoc{}
\long\def\strapsorgkeep#1\@nil{\gdef\strapsorgtoc{#1}}
\newcommand\strapsorgread{\IfFileExists{\jobname.toc}{\begingroup\makeatletter\everyeof{\@nil}%
\expandafter\strapsorgkeep\@@input\jobname.toc \endgroup}{}}
\ifdefined\AddToHook\AddToHook{begindocument/end}{\strapsorgread}\else\AtBeginDocument{\strapsorgread}\fi
\AtEndDocument{\if@filesw\ifcsname tf@toc\endcsname\else\expandafter\newwrite\csname tf@toc\endcsname
\immediate\expandafter\openout\csname tf@toc\endcsname\jobname.toc\relax\fi\fi}
\newcommand\strapsorglist[1]{\par\begingroup\c@tocdepth#1\relax\strapsorgtoc\par\endgroup}
\newcommand\strapsorglocal[3]{\addtocontents{toc}{\protect\strapsorghere{#1}}\par\begingroup\c@tocdepth#2\relax\strapsorglistedfalse
\def\strapsorghere##1{\ifnum##1=#1 \strapsorglistedtrue\fi}\let\strapsorgline\contentsline
\def\contentsline##1{\ifnum\csname toclevel@##1\endcsname>#3 \else\strapsorglistedfalse\fi
\ifstrapsorglisted\expandafter\strapsorgline\else\expandafter\@gobblefour\fi{##1}}\strapsorgtoc\par\endgroup}
\makeatother
]]
local WITHOUT_DOTS = { spanish = "\\PassOptionsToPackage{es-nosectiondot}{babel}\n",
  magyar = "\\def\\magyarOptions{sectiondot=none,chapterhead=unchanged,dottedtocline=unchanged,hynumberline=unchanged,titles=unchanged}\n" }
local COUNTED_CHAPTERS = [[
\makeatletter
\counterwithout{equation}{chapter}\counterwithout{figure}{chapter}\counterwithout{table}{chapter}\counterwithout{footnote}{chapter}
\ifdefined\@memmain@floats\let\@memmain@floats\relax\fi
\def\strapsorglowest{\numexpr\expandafter\ifx\csname if@mainmatter\endcsname\iffalse\maxdimen\else\m@ne\fi\relax}
\ifcsname KOMAClassName\endcsname\else\ifdefined\@makechapterhead
\newcommand\strapsorgbefore[2]{\ifnum\c@secnumdepth>#2\csname the\expandafter\@gobble\string#1\endcsname\space\fi}
\newcommand\strapsorgnumbered[4]{\begingroup\protected@edef\@tempa{\strapsorgbefore#1#2}\c@secnumdepth-\maxdimen
\ifdefined\m@m@Andfalse\m@m@Andfalse\fi
\expandafter#3\expandafter{\@tempa#4}\endgroup}
\let\strapsorgchapterhead\@makechapterhead
\def\@makechapterhead{\strapsorgnumbered\chapter\strapsorglowest\strapsorgchapterhead}
\def\strapsorgchapters{\strapsorgnumbered\chapter\strapsorglowest\strapsorgchaptermark}
\def\strapsorgsections{\strapsorgnumbered\section\z@\strapsorgsectionmark}
\newcommand\strapsorgmarks{\ifx\chaptermark\strapsorgchapters\else\let\strapsorgchaptermark\chaptermark\let\chaptermark\strapsorgchapters\fi
\ifx\sectionmark\strapsorgsections\else\let\strapsorgsectionmark\sectionmark\let\sectionmark\strapsorgsections\fi}
\strapsorgmarks
\let\strapsorgpagestyle\pagestyle\renewcommand\pagestyle[1]{\strapsorgpagestyle{#1}\strapsorgmarks}
\fi\fi
\makeatother
]]
local FRONT = [[
\makeatletter
\newcommand\strapsorgmatter[2]{\expandafter\let\csname strapsorg\string#1\endcsname#1%
\def#1{\global\let\if@mainmatter#2\csname strapsorg\string#1\endcsname}}
\strapsorgmatter\frontmatter\iffalse
\strapsorgmatter\mainmatter\iftrue
\strapsorgmatter\backmatter\iffalse
\makeatother
]]
local ROOM = [[
\newcommand\strapsorgroom[1]{\par\ifdim\pagetotal>\pagegoal\penalty0 \fi\ifdim\pagetotal>0pt \ifdim\pagetotal>\pagegoal\else
\ifdim\dimexpr\pagegoal-\pagetotal\relax<#1\baselineskip \newpage\fi\fi\fi}
]]
local NOTES = [[
\makeatletter
\newbox\strapsorgbox
\newif\ifstrapsorgtitle
\newcount\strapsorglast
\newcommand\strapsorgcount[1]{\ifcsname strapsorgnote@#1\endcsname\else\ifnum\value{footnote}>\strapsorglast
\global\strapsorglast\value{footnote}\fi\global\advance\strapsorglast1 \setcounter{footnote}{\strapsorglast}%
\expandafter\protected@xdef\csname strapsorgnote@#1\endcsname{\thefootnote}\fi}
\DeclareRobustCommand\strapsorgmark[2][]{\strapsorgcount{#2}%
\textsuperscript{\normalfont#1\hyperlink{strapsorgnote.#2}{\csname strapsorgnote@#2\endcsname}}}
\newcommand\strapsorglabel[1]{\noindent\strapsorgcount{#1}\hbox to1.8em{\hss\raise\footnotesep\hbox{\hypertarget{strapsorgnote.#1}{}}%
\textsuperscript{\normalfont\csname strapsorgnote@#1\endcsname}}\rule\z@\footnotesep\ignorespaces}
\newcommand\strapsorgfoot{\reset@font\footnotesize\interlinepenalty\interfootnotelinepenalty\splittopskip\footnotesep
\splitmaxdepth\dp\strutbox\floatingpenalty\@MM}
\newenvironment{strapsorgnote}{\par
\ifstrapsorgtitle\global\setbox\strapsorgbox\vbox\bgroup\hsize\textwidth\columnwidth\hsize\unvbox\strapsorgbox
\else\ifcsname beamer@footins\endcsname\expandafter\strapsorgkept\csname beamer@footins\endcsname\columnwidth\framewidth
\else\ifx\@footnotetext\@mpfootnotetext\strapsorgkept\@mpfootins
\else\insert\footins\bgroup\fi\fi\fi
\strapsorgfoot\hsize\columnwidth\@parboxrestore\parskip3\p@\relax
\let\if@nobreak\iffalse\let\if@noskipsec\iffalse\let\strapsorgroom\@gobble\color@begingroup}%
{\par\dimen@\prevdepth\ifdim\dimen@<\z@\dimen@\z@\fi\ifdim\dimen@<\dp\strutbox\kern\dimexpr\dp\strutbox-\dimen@\relax\fi
\color@endgroup\egroup\ifvmode\if@nobreak\nobreak\fi\fi}
\newcommand\strapsorgkept[1]{\global\setbox#1\vbox\bgroup\unvbox#1}
\newcommand\strapsorgputtitle{\ifvoid\strapsorgbox\else\insert\footins{\strapsorgfoot\unvbox\strapsorgbox}\fi
\ifnum\value{footnote}<\strapsorglast\setcounter{footnote}{\strapsorglast}\fi}
\ifcsname beamer@footins\endcsname\let\strapsorgcontents\tableofcontents
\renewcommand\tableofcontents[1][]{\begingroup\renewcommand\strapsorgmark[2][]{}\strapsorgcontents[#1]\endgroup}\fi
\ifdefined\AddToHook\AddToHook{env/titlepage/end}{\strapsorgputtitle}\fi
\AtBeginDocument{\ifdim\dimen\footins>.9\textheight\dimen\footins=.9\textheight\fi}
\makeatother
]]
local TITLE_NOTES = "%%%%straps%%-org%%-title %s\n(.-)\n%%%%straps%%-org%%-title%%-end %s\n"
local LISTING = "\\newcounter{strapsorglisting}\n"
local PROOF = [[
\providecommand\proofname{Proof}
\ifcsname proof\endcsname\else\newenvironment{proof}[1][\proofname]{\par\noindent\textit{#1.} }{\hfill\ensuremath{\square}\par}\fi
]]
local ABSTRACT = [[
\providecommand\abstractname{%s}
\ifcsname abstract\endcsname\else\newenvironment{abstract}{\begin{center}\bfseries\abstractname\end{center}\begin{quotation}}{\end{quotation}}\fi
]]

local function definitions_for(formulas)
  local used, out = {}, {}
  for name in formulas:gmatch("\\(%a+)") do used[name] = M.defined[name] end
  for name, meaning in vim.spairs(used) do out[#out + 1] = ("\\providecommand\\%s{%s}\n"):format(name, meaning) end
  return (used.mathscr and SCRIPT or "") .. table.concat(out)
end

local function without_soul(text)
  local first, last = text:find("\\usepackage{soul}", 1, true)
  return first and text:sub(1, first - 1) .. UNDERLINE .. text:sub(last + 1) or text
end

local function theorems_for(kinds)
  local out = {}
  for kind, name in vim.spairs(kinds) do
    out[#out + 1] = kind == "proof" and PROOF
      or ("\\ifcsname %s\\endcsname\\else\\newtheorem{%s}{%s}\\fi\n"):format(kind, kind, name)
  end
  return table.concat(out)
end

local function with_title_notes(text, key)
  local first, last, notes = text:find(TITLE_NOTES:format(key, key))
  if not first then return text end
  local slide, title = "\\frame{\\titlepage}", "\n\\maketitle\n"
  local before, rest = text:sub(1, first - 1), text:sub(last + 1)
  local body = before:find("\\begin{document}", 1, true) or 1
  local at, stop = before:find(slide, body, true)
  local made
  if at then
    made = "\\begin{frame}[fragile]\n\\titlepage\n" .. notes .. "\n\\end{frame}"
  else
    at, stop = before:find(title, body, true)
    made = "\n\\strapsorgtitletrue\n" .. notes .. "\n\\strapsorgtitlefalse\n\\maketitle\n\\strapsorgputtitle\n"
  end
  if not at then return before .. notes .. "\n" .. rest end
  return before:sub(1, at - 1) .. made .. before:sub(stop + 1) .. rest
end

local BEFORE_HEADER = [[
\IfFileExists{graphicx.sty}{\usepackage{graphicx}}{}
\IfFileExists{longtable.sty}{\usepackage{longtable}}{}
\IfFileExists{wrapfig.sty}{\usepackage{wrapfig}}{}
\IfFileExists{rotating.sty}{\usepackage{rotating}}{}
\IfFileExists{ulem.sty}{\usepackage[normalem]{ulem}}{}
\IfFileExists{amssymb.sty}{\usepackage{amsmath,amssymb}}{}
\ifdefined\captionof\expandafter\def\csname ver@capt-of.sty\endcsname{2009/12/29}
\else\IfFileExists{capt-of.sty}{\usepackage{capt-of}}{}\fi
]]
local CONTINUED = [[
\setbeamertemplate{frametitle continuation}[from second][\insertcontinuationcountroman]
\makeatletter
\newcommand\strapsorgabove[1]{\ifdefined\AddToHookNext\AddToHookNext{shipout/foreground}{\hyper@anchorstart{#1}\hyper@anchorend}\fi}
\makeatother
]]
local WORDS = "contentsname,listfigurename,listtablename,figurename,tablename,abstractname,appendixname,chaptername,partname,"
  .. "refname,bibname,indexname"
local KEPT_WORDS = "\\makeatletter\\@for\\@tempa:=" .. WORDS
  .. "\\do{\\expandafter\\let\\csname strapsorg-\\@tempa\\expandafter\\endcsname\\csname\\@tempa\\endcsname}\\makeatother\n"
local OWN_WORDS = "\\makeatletter\\@for\\@tempa:=" .. WORDS .. [[
\do{\expandafter\ifx\csname strapsorg-\@tempa\expandafter\endcsname\csname\@tempa\endcsname\else
\expandafter\let\csname strapsorg-\@tempa\expandafter\endcsname\csname\@tempa\endcsname
\edef\@tempb{\noexpand\AtBeginDocument{\let\expandafter\noexpand\csname\@tempa\endcsname
\expandafter\noexpand\csname strapsorg-\@tempa\endcsname}}\@tempb\fi}
\makeatother
]]
local HEADER_STANDS_AFTER = "\n  pdfcreator={LaTeX via pandoc}}\n"

local function without_remarks(text) return (("\n" .. text):gsub("([^\\])%%[^\n]*", "%1")) end

function M.packages(header)
  local out, text = {}, without_remarks(header)
  local function add(pattern)
    for options, names in text:gmatch(pattern) do
      options = options:sub(2, -2)
      for name in names:gmatch("[^%s,{}]+") do
        if options:find("%S") and not options:find("\\", 1, true) and name ~= "fontenc" then out[#out + 1] = { name = name, options = options } end
      end
    end
  end
  add("\\usepackage%s*(%b[])%s*(%b{})")
  add("\\RequirePackage%s*(%b[])%s*(%b{})")
  add("\\PassOptionsToPackage%s*(%b{})%s*(%b{})")
  return out
end

local MEMOIR_DEPTH = "\\ifcsname c@maxsecnumdepth\\endcsname\\ifnum\\value{secnumdepth}=%d "
  .. "\\else\\setcounter{maxsecnumdepth}{\\value{secnumdepth}}\\fi\\fi\n"

local function deep_counters(above, count)
  local out = {}
  for at = 1, count do
    local own = ("strapsorgdeep%d"):format(at)
    out[at] = ("\\newcounter{%s}%s\n\\expandafter\\def\\csname the%s\\endcsname{%s\\arabic{%s}}\n"):format(own,
      above and "[" .. above .. "]" or "", own, above and "\\csname the" .. above .. "\\endcsname." or "", own)
    above = own
  end
  return table.concat(out)
end

local function counted(text, depth, facts)
  local contents = "\n\\setcounter{tocdepth}{(%-?%d+)}\n\\tableofcontents\n"
  local listed, options = text:match(contents), text:match("\\documentclass(%b[])") or ""
  local dots = options:find("numbers=", 1, true) and "" or "\\ifdefined\\KOMAoptions\\KOMAoptions{numbers=noenddot}\\fi\n"
  return (text:gsub(contents, "\n\\tableofcontents\n", 1)),
    COUNTED:format(depth, listed and "\\setcounter{tocdepth}{" .. listed .. "}\n" or "") .. dots
    .. (facts.has_chapters and COUNTED_CHAPTERS or "") .. (facts.has_front and FRONT or "")
    .. deep_counters(facts.above_deep, facts.deep_steps or 0)
    .. (facts.lists_contents and CONTENTS or "")
end

function M.with_header(text, header, depth, facts)
  local before = depth and "" or CONTINUED
  if depth then text, before = counted(text, depth, facts) end
  local _, stop = text:find(HEADER_STANDS_AFTER, 1, true)
  stop = stop or text:find("\n\\begin{document}", 1, true) or 0
  local passed = {}
  for _, each in ipairs(M.packages(header)) do
    passed[#passed + 1] = ("\\PassOptionsToPackage{%s}{%s}\n"):format(each.options, each.name)
  end
  header = header:gsub("\\usepackage%s*(%b[])%s*{hyperref}", function(options) return "\\hypersetup{" .. options:sub(2, -2) .. "}" end)
  local languages = ((text:match("\\documentclass(%b[])") or "") .. header)
  for language, line in vim.spairs(depth and WITHOUT_DOTS or {}) do
    if languages:find("%f[%w]" .. language .. "%f[%W]") then passed[#passed + 1] = line end
  end
  if header:find("%S") then
    before = before .. BEFORE_HEADER .. KEPT_WORDS .. header .. "\n" .. (depth and MEMOIR_DEPTH:format(depth) or "") .. OWN_WORDS
  end
  return table.concat(passed) .. text:sub(1, stop) .. before .. text:sub(stop + 1)
end

function M.prepared(text, formulas, key, kinds, abstract)
  text = with_title_notes(text, key):gsub("\\footnote%f[^%a][^\n{}]*{?[^\n{}]*}?[^\n{}]*{(\\strapsorgmark%[?,?%]?{%d+})}", "%1")
  local at = text:find("\\begin{document}", 1, true)
  if not at then return text end
  formulas = table.concat(formulas or {}, "\n")
  return without_soul(text:sub(1, at - 1)) .. (text:find("\\%a*ref{") and NUMBERS or "") .. (text:find("\\strapsorgroom", 1, true) and ROOM or "")
    .. definitions_for(formulas) .. (text:find("\\strapsorg[ml]a[rb]") and NOTES or "")
    .. (text:find("{strapsorglisting}", 1, true) and LISTING or "") .. theorems_for(kinds or {})
    .. (text:find("\\begin{abstract}", 1, true) and ABSTRACT:format(abstract or "Abstract") or "") .. signs_for(text, formulas) .. text:sub(at)
end

local function start_of(path, most, has_end)
  local file = io.open(path, "rb")
  if not file then return nil end
  local text, size = file:read(most) or "", file:seek("end")
  if has_end and size > most then
    file:seek("set", math.max(most, size - most))
    text = text:gsub("[^\n]*$", "") .. (file:read(most) or ""):gsub("^[^\n]*\n", "")
  end
  file:close()
  return text
end

local function each_file(folder, visit) for name in vim.fs.dir(folder) do visit(name, vim.fs.joinpath(folder, name)) end end

local function size_of(folder)
  local total = 0
  each_file(folder, function(_, path) total = total + ((uv.fs_stat(path) or {}).size or 0) end)
  return total
end

local KINDS = { alignment = "table", paragraph = "line" }
local IGNORED = { ["ignored error: Infinite glue shrinkage found in box being split"] = true }
local NO_COLUMNS = "a table does not work in a document with two columns, so it may stand in the wrong place or run into the text"
local PLAIN = { ["longtable not in 1-column mode"] = NO_COLUMNS,
  ["Too deeply nested"] = "a list or a quote has more levels than LaTeX allows, so its place on the page is wrong" }

local function text_in_box(line)
  if not line or line:find("^Overfull ") then return nil end
  local text = line:gsub("\\[%w]+/[^%s]+/[%d.]+ ?", ""):gsub("%(%-?%d+%)", ""):gsub("%[%]", "")
  return text:find("%w") and vim.trim(text:sub(1, 400)) or nil
end

local function in_files(lines)
  local name, depth, in_box = nil, 0, false
  return function(at)
    local line = lines[at]
    if line:find("^Overfull ") or line:find("^Underfull ") then
      in_box = true
    elseif line == "" then
      in_box = false
    elseif not in_box or line:find("^ ?%[%]$") then
      if not name then
        local _, stop, file = line:find("%(%./made%.(%l+)")
        if not file or file == "tex" then return nil end
        name, depth, line = file, 1, line:sub(stop + 1)
      end
      local here = name
      for sign in line:gmatch("[()]") do depth = depth + (sign == "(" and 1 or -1) end
      if depth <= 0 then name = nil end
      return here
    end
    return name
  end
end

local function wide_part(line, shown, file)
  local points, kind, first, last = line:match("^Overfull \\hbox %(([%d.]+)pt too wide%) in (%l+) at lines (%d+)%-%-(%d+)")
  if not points then
    points, first = line:match("^Overfull \\hbox %(([%d.]+)pt too wide%) detected at line (%d+)")
    last = first
  end
  if points then
    points, first, last = tonumber(points), tonumber(first), tonumber(last)
    if not (points and first and last) or points <= WIDEST then return nil end
    return { kind = KINDS[kind] or "line", first = not file and first or nil, last = not file and last or nil, shown = text_in_box(shown) }
  end
  local high, rest = line:match("^Overfull \\vbox %(([%d.]+)pt too high%) (.*)$")
  if not high or not tonumber(high) or tonumber(high) <= HIGHEST then return nil end
  local at = tonumber(rest:match("^detected at line (%d+)"))
  if at then return { kind = "slide", first = not file and at or nil, last = not file and at or nil } end
  return rest:find("while \\output is active", 1, true) and { kind = "page" } or nil
end

local function findings(log)
  local out, chars, seen, lines, pages, more = {}, {}, {}, vim.split(log, "\n", { plain = true }), 0, 0
  local file_at, is_missing = in_files(lines), false
  local function add(key, made)
    if seen[key] then return end
    seen[key] = true
    if #out >= MOST_PROBLEMS then
      more = more + 1
      return
    end
    out[#out + 1] = made
  end
  local function wide(part)
    if part.kind == "page" then
      pages = pages + 1
      part.count = pages
    end
    local before = out[#out]
    if before and before.kind == part.kind and before.first and part.first and part.kind ~= "slide" and part.first >= before.first
      and part.first <= before.last and (part.kind == "table" or before.shown == part.shown) then
      before.last = math.max(before.last, part.last)
      return
    end
    add(table.concat({ part.kind, part.first or "", part.count or "", part.shown or "" }, " "), part)
  end
  for at, line in ipairs(lines) do
    local file = file_at(at)
    local part = line:find("^Overfull ") and wide_part(line, lines[at + 1], file)
    if part then wide(part) end
    local code = line:match("^" .. vim.pesc(MISSING) .. "(%d+)")
    local source, row, text = line:match("^(%S*):(%d+): (.+)$")
    text = text or line:match("^! ?(.+)$")
    local heading = line:match("^straps%-org%-unnumbered:(.*)$")
    if heading then
      add("unnumbered " .. heading, { text = "a \\ref leads to a place without a number, so it prints nothing", id = heading })
    end
    local label = line:match("^LaTeX Warning: %u%l+ [`'](.-)' .-undefined")
    code = code and #code < 8 and tonumber(code)
    if code and code < 0x110000 and not seen[code] then
      seen[code] = true
      chars[#chars + 1] = vim.fn.nr2char(code, true)
    elseif label then
      add("label " .. label, { text = ("the LaTeX reference %s leads nowhere"):format(label) })
    elseif text and not (is_missing and text:find("Emergency stop", 1, true))
      and not text:find("^ ?==>") and not text:find("\\strapsorgscript", 1, true) and not IGNORED[text:gsub(" ?%[.*$", "")] then
      local name, kind = text:match("File [`'](.-)%.(%l+)' not found")
      local command = text:find("^Undefined control sequence") and (lines[at + 1] or ""):match(".*(\\[%a@]+)") or nil
      local first = source == "./made.tex" and #row < 10 and tonumber(row) or nil
      local context
      for below = at + 1, math.min(#lines, at + 12) do
        context = context or lines[below]:match("^l%.%d+ (.*)$")
        if lines[below]:find("^%S*:%d+: ") then break end
      end
      local made = { first = first, last = first, context = context, command = command }
      if PACKAGES[kind] then
        is_missing = true
        add("file " .. name, { text = ("the LaTeX %s %s is not installed"):format(PACKAGES[kind], name) })
      elseif command then
        made.text = (command:find("@", 1, true) and "LaTeX reports an error inside its own command " or "LaTeX does not know ") .. command
        add("command " .. command, made)
      else
        for part_of, plain in pairs(PLAIN) do if text:find(part_of, 1, true) then made.text = plain end end
        local is_plain = made.text ~= nil
        made.text = made.text
          or "LaTeX: " .. text:gsub("^LaTeX Error: ", ""):gsub("^Package %S+ Error: ", ""):gsub(" on input line %d+", ""):gsub("%.$", "")
        add(is_plain and made.text or table.concat({ made.text, first or "", context or "" }, "\1"), made)
      end
    end
  end
  if more > 0 then out[#out + 1] = { text = ("LaTeX names %d more problems, which are not listed"):format(more) } end
  if #chars > 0 then
    out[#out + 1] = { text = ("LaTeX has no sign for %s, so ? stands there. The html export shows them"):format(
      table.concat(vim.list_slice(chars, 1, 10), " ") .. (#chars > 10 and " and more" or "")) }
  end
  return out
end

local function printed(text)
  for line in (text or ""):gmatch("[^\n]+") do
    line = vim.trim(line)
    if line ~= "" and not line:find("^This is ") and not line:find("^kpathsea: ") and not line:find("^entering extended mode")
      and not line:find("^restricted ") then return ": " .. vim.fn.strcharpart(line, 0, 200) end
  end
  return ""
end

local SEARCHED = { "^%u*INPUTS", "^%u%d?FONTS", "^%u+FONTS", "^TEXFONTMAPS", "^TEXPSHEADERS", "^TEXPICTS" }
local FIXED = { openin_any = "p", openout_any = "p", max_print_line = "1000", error_line = "254", half_error_line = "238",
  MKTEXTFM = "0", MKTEXPK = "0", MKTEXMF = "0", MKTEXTEX = "0" }

local function environment(folder)
  local out = {}
  for name, value in pairs(vim.fn.environ()) do
    local is_searched = vim.iter(SEARCHED):any(function(pattern) return name:find(pattern) ~= nil end)
    if not is_searched and not FIXED[name] and name ~= "TEXMFOUTPUT" then out[#out + 1] = name .. "=" .. value end
  end
  for name, value in pairs(FIXED) do out[#out + 1] = name .. "=" .. value end
  out[#out + 1] = "TEXMFOUTPUT=" .. folder
  return out
end

local function limited(command, seconds)
  if vim.fn.executable("/bin/sh") == 0 then return command end
  return vim.list_extend({ "/bin/sh", "-c", ("ulimit -St %d; ulimit -Ht %d; ulimit -f %d; exec \"$0\" \"$@\""):format(
    math.max(1, math.ceil(seconds)), math.max(1, math.ceil(seconds)) + 5, math.ceil(M.limits.bytes / 512)) }, command)
end

M.limited = limited

function M.cannot_start(path)
  local name, first = vim.fs.basename(path), (start_of(path, 200) or ""):match("^#![ \t]*(%S+)")
  if first and vim.fn.executable(first) == 0 then
    return ("%s cannot be started: its first line names the program %s, and there is no such program"):format(name, first)
  end
end

local running = {}

local function stop_group(pid) return uv.kill(-pid, "sigkill") == 0 end

local ENDED = { [24] = "LaTeX used up its computing time, so it was stopped", [25] = "LaTeX wrote too much, so it was stopped" }

local function run(job, done)
  local missing = M.cannot_start(job.program)
  if missing then return done(missing) end
  local folder, left = job.folder, job.deadline - uv.now()
  if left <= 0 then return done(LATE:format(M.limits.seconds)) end
  local fd = assert(uv.fs_open(vim.fs.joinpath(folder, "printed.txt"), "w", 384))
  local command = limited({ job.program, "-no-shell-escape", "-interaction=batchmode", "-file-line-error", "made.tex" }, left / 1000)
  local watch, stopped, process, pid = uv.new_timer(), nil, nil, nil
  process, pid = uv.spawn(command[1], { args = vim.list_slice(command, 2), cwd = folder, env = environment(folder),
    stdio = { nil, fd, fd }, detached = true, hide = true }, vim.schedule_wrap(function(_, signal)
    stop_group(pid)
    running[pid] = nil
    watch:close()
    process:close()
    done(stopped or signal ~= 0 and (ENDED[signal] or ("LaTeX was ended by the signal %d"):format(signal)) or nil)
  end))
  uv.fs_close(fd)
  if not process then
    watch:close()
    return done("LaTeX cannot be started: " .. tostring(pid))
  end
  running[pid] = true
  watch:start(300, 300, function()
    if stopped then return end
    if uv.now() > job.deadline then stopped = LATE:format(M.limits.seconds) end
    if size_of(folder) > M.limits.bytes then stopped = "LaTeX wrote too much, so it was stopped" end
    if stopped and not stop_group(pid) then process:kill("sigkill") end
  end)
end

vim.api.nvim_create_autocmd("VimLeavePre", { group = vim.api.nvim_create_augroup("straps-org-latex", {}),
  callback = function() for pid in pairs(running) do stop_group(pid) end end })

local function clear(job, count)
  each_file(job.folder, function(name, path)
    if name == "made.tex" or count == 1 and not job.images[name] then uv.fs_unlink(path) end
  end)
end

local function first_text(found)
  local each = vim.iter(found):find(function(one) return one.text ~= nil end)
  return each and each.text or nil
end

local function outcome(job, count)
  local log = start_of(job.folder .. "/made.log", MOST_LOG, true) or ""
  local found, bytes = findings(log), disk.read(job.folder .. "/made.pdf")
  local is_whole = bytes and bytes:sub(-1024):find("%%EOF", 1, true) and not log:find("no output PDF file produced", 1, true)
  if is_whole and count < MOST_PASSES and (count == 1 or log:find("Rerun ", 1, true)) then return nil end
  return { bytes = is_whole and bytes or nil, found = found, log = log,
    problem = not is_whole and (first_text(found) or "LaTeX made no PDF" .. printed(start_of(job.folder .. "/printed.txt", 20000))) or nil }
end

local function pass(job, count, done)
  local function failed(problem) return done({ problem = problem, is_stopped = true, found = {}, log = "" }) end
  clear(job, count)
  local ok, problem = disk.write(job.folder .. "/made.tex", job.text, nil, true)
  if not ok then return failed(problem.message) end
  run(job, function(stopped)
    if stopped then return failed(stopped) end
    local is_read, result = pcall(outcome, job, count)
    if not is_read then return failed("the output of LaTeX cannot be read: " .. tostring(result)) end
    if not result then return pass(job, count + 1, done) end
    done(result)
  end)
end

function M.deadline() return uv.now() + M.limits.seconds * 1000 end

function M.make(job, done)
  job.deadline = job.deadline or M.deadline()
  pass(job, 1, done)
end

return M
