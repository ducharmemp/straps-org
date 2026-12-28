local latex = require("straps-org.latex")

local M = {}

local ENVIRONMENTS, KNOWN = {}, {}

local OUTER = {}
for name in ([[math displaymath equation eqnarray align alignat flalign gather multline xalignat xxalignat subequations]]):gmatch("%S+") do
  OUTER[name], ENVIRONMENTS[name] = true, true
end
for name in ([[array cases matrix pmatrix bmatrix Bmatrix vmatrix Vmatrix smallmatrix split aligned alignedat gathered subarray]]):gmatch(
  "%S+") do ENVIRONMENTS[name] = true end

for name in ([[
  frac dfrac tfrac cfrac genfrac binom dbinom tbinom sqrt root of over atop above choose brace brack substack sideset
  left right middle big Big bigg Bigg bigl bigr bigm Bigl Bigr Bigm biggl biggr biggm Biggl Biggr Biggm
  lvert rvert lVert rVert vert Vert lbrace rbrace lbrack rbrack langle rangle lceil rceil lfloor rfloor lgroup rgroup lmoustache rmoustache
  ulcorner urcorner llcorner lrcorner backslash
  hat widehat check tilde widetilde acute grave dot ddot dddot ddddot breve bar vec mathring overline underline
  overbrace underbrace overrightarrow overleftarrow overleftrightarrow underrightarrow underleftarrow underleftrightarrow
  xrightarrow xleftarrow stackrel overset underset
  mathrm mathbf mathit mathsf mathtt mathcal mathfrak mathbb mathnormal boldsymbol pmb bold Bbb frak
  text textrm textbf textit textsf texttt textsc textnormal textup textsl emph mbox hbox fbox boxed ensuremath operatorname
  rm bf it sf tt cal sl sc bfseries itshape rmfamily sffamily ttfamily normalfont
  displaystyle textstyle scriptstyle scriptscriptstyle limits nolimits displaylimits
  tiny scriptsize footnotesize small normalsize large Large LARGE huge Huge
  mathop mathbin mathrel mathopen mathclose mathpunct mathord mathinner mathstrut strut
  quad qquad enspace thinspace medspace thickspace negthinspace negmedspace negthickspace hspace vspace mspace hfill hfil hskip mskip kern mkern
  phantom hphantom vphantom smash rlap llap rule raisebox
  nonumber notag tag label ref eqref intertext shoveleft shoveright allowbreak allowdisplaybreaks displaybreak nobreak
  hline cline vline multicolumn arraystretch hdotsfor
  dots ldots cdots vdots ddots dotsb dotsc dotsi dotsm dotso
  arccos arcsin arctan arg cos cosh cot coth csc deg det dim exp gcd hom inf ker lg lim liminf limsup ln log max min Pr sec sin sinh sup tan
  tanh injlim projlim varinjlim varprojlim varliminf varlimsup bmod pmod mod pod
  sum prod coprod int iint iiint iiiint idotsint oint bigcap bigcup bigoplus bigotimes bigodot bigvee bigwedge biguplus bigsqcup
  alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa varkappa lambda mu nu xi pi varpi rho varrho sigma varsigma
  tau upsilon phi varphi chi psi omega digamma Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega
  varGamma varDelta varTheta varLambda varXi varPi varSigma varUpsilon varPhi varPsi varOmega
  aleph beth gimel daleth ell hbar hslash imath jmath wp Re Im partial nabla infty prime backprime forall exists nexists Finv Game Bbbk eth
  emptyset varnothing angle measuredangle sphericalangle complement surd top bot perp flat natural sharp
  clubsuit diamondsuit heartsuit spadesuit triangle triangledown vartriangle blacktriangle blacktriangledown square blacksquare lozenge
  blacklozenge bigstar circledS diagup diagdown checkmark maltese
  pm mp times div cdot cdotp ast star circ bullet cap cup uplus sqcap sqcup vee wedge lor land lnot neg setminus smallsetminus wr diamond
  bigtriangleup bigtriangledown triangleleft triangleright oplus ominus otimes oslash odot bigcirc dagger ddagger dag ddag amalg
  boxplus boxminus boxtimes boxdot centerdot circledast circledcirc circleddash ltimes rtimes leftthreetimes rightthreetimes intercal
  dotplus divideontimes barwedge veebar doublebarwedge curlyvee curlywedge Cap Cup doublecap doublecup lhd rhd unlhd unrhd
  leq le geq ge neq ne lneq gneq leqq geqq lneqq gneqq leqslant geqslant eqslantless eqslantgtr ll gg lll ggg llless gggtr lesssim gtrsim
  lessapprox gtrapprox lessdot gtrdot lessgtr gtrless lesseqgtr gtreqless lesseqqgtr gtreqqless lnsim gnsim lnapprox gnapprox
  equiv sim simeq approx approxeq cong ncong doteq doteqdot Doteq fallingdotseq risingdotseq eqcirc circeq triangleq bumpeq Bumpeq
  thicksim thickapprox backsim backsimeq asymp propto varpropto prec succ preceq succeq precsim succsim precapprox succapprox
  preccurlyeq succcurlyeq curlyeqprec curlyeqsucc precnsim succnsim precnapprox succnapprox nprec nsucc npreceq nsucceq
  subset supset subseteq supseteq subsetneq supsetneq subseteqq supseteqq subsetneqq supsetneqq varsubsetneq varsupsetneq
  varsubsetneqq varsupsetneqq nsubseteq nsupseteq nsubseteqq nsupseteqq Subset Supset sqsubset sqsupset sqsubseteq sqsupseteq
  in ni owns notin mid nmid parallel nparallel shortmid nshortmid shortparallel nshortparallel models vdash dashv vDash Vdash Vvdash
  nvdash nvDash nVdash nVDash smile frown smallsmile smallfrown bowtie between pitchfork therefore because backepsilon
  nless ngtr nleq ngeq nleqslant ngeqslant nleqq ngeqq lvertneqq gvertneqq nsim not vartriangleleft vartriangleright
  trianglelefteq trianglerighteq ntriangleleft ntriangleright ntrianglelefteq ntrianglerighteq blacktriangleleft blacktriangleright
  to gets mapsto longmapsto iff implies impliedby leftarrow rightarrow leftrightarrow Leftarrow Rightarrow Leftrightarrow
  longleftarrow longrightarrow longleftrightarrow Longleftarrow Longrightarrow Longleftrightarrow uparrow downarrow updownarrow
  Uparrow Downarrow Updownarrow nearrow searrow swarrow nwarrow hookleftarrow hookrightarrow
  leftharpoonup leftharpoondown rightharpoonup rightharpoondown rightleftharpoons leftrightharpoons leadsto rightsquigarrow
  leftrightsquigarrow leftleftarrows rightrightarrows leftrightarrows rightleftarrows upuparrows downdownarrows
  upharpoonleft upharpoonright downharpoonleft downharpoonright restriction Lleftarrow Rrightarrow twoheadleftarrow twoheadrightarrow
  leftarrowtail rightarrowtail looparrowleft looparrowright curvearrowleft curvearrowright circlearrowleft circlearrowright Lsh Rsh
  multimap dashleftarrow dashrightarrow nleftarrow nrightarrow nLeftarrow nRightarrow nleftrightarrow nLeftrightarrow
  colon S P copyright pounds yen lq rq
  Box Join dasharrow overunderset hdots uproot leftroot raisetag nobreakdash abovewithdelims atopwithdelims overwithdelims eqno leqno
  And Hat Check Tilde Acute Grave Dot Ddot Breve Bar Vec operatornamewithlimits smallint skew intop ointop joinrel relbar Relbar lhook rhook
  ldotp arrowvert Arrowvert bracevert bordermatrix buildrel lefteqn boldmath unboldmath varbigtriangleup varbigtriangledown
  mathdollar mathellipsis mathparagraph mathsection mathsterling mathunderscore mathchoice nonscript sqrtsign
  textsuperscript textsubscript textmd em underbar Diamond eqsim mho circledR precneqq succneqq nshortparallel
  AA AE L O OE ae l o oe ss slash textasciiacute textasciigrave textasciitilde textexclamdown textquestiondown
  textquotedblleft textquotedblright
]]):gmatch("%S+") do KNOWN[name] = true end
for name in pairs(latex.defined) do KNOWN[name] = true end
for name in pairs(latex.names) do KNOWN[name] = true end

local COLOR = { color = "^%s*{[%w .,!-]+}", textcolor = "^%s*{[%w .,!-]+}" }
local AFTER_BACKSLASH = "^[,:;!>|{}\\%%$&#_%-/()%[%] '\"=.~%^`*\n\t]"

function M.is_known(text)
  if text:find("^^", 1, true) or text:find("[%z\1-\8\11-\31\127]") then return false end
  local at = 1
  while true do
    at = text:find("[\\%%#]", at)
    if not at then return true end
    if text:sub(at, at) ~= "\\" then return false end
    local name, after = text:match("^(%a+)()", at + 1)
    if name == "begin" or name == "end" then
      local environment, stop = text:match("^{(%a+)%*?}()", after)
      if not ENVIRONMENTS[environment] then return false end
      at = stop
    elseif name then
      if not KNOWN[name] and not (COLOR[name] and text:find(COLOR[name], after)) then return false end
      at = after
    elseif text:find(AFTER_BACKSLASH, at + 1) then
      at = at + 2
    else
      return false
    end
  end
end

function M.without_comments(text)
  if not text:find("%", 1, true) then return text end
  local out, joins, lines = {}, false, vim.split(text, "\n", { plain = true })
  for row, line in ipairs(lines) do
    local at, cut = 1, nil
    while not cut do
      at = line:find("[\\%%]", at)
      if not at then break end
      if line:sub(at, at) == "\\" then
        at = at + 2
      elseif row < #lines then
        cut = at
      else
        line, at = line:sub(1, at - 1) .. "\\" .. line:sub(at), at + 2
      end
    end
    if joins then line, cut = line:gsub("^%s+", ""), cut and cut - #line:match("^%s*") end
    local kept = cut and line:sub(1, cut - 1) or line
    if cut and kept:find("\\%a+$") then kept = kept .. " " end
    if joins then out[#out] = out[#out] .. kept else out[#out + 1] = kept end
    joins = cut ~= nil
  end
  return table.concat(out, "\n")
end

function M.is_even(text)
  local depth = 0
  for sign in text:gsub("\\.", ""):gmatch("[{}]") do
    depth = depth + (sign == "{" and 1 or -1)
    if depth < 0 then return false end
  end
  return depth == 0
end

function M.environment(text) return text:match("^%s*\\begin{(%a+)%*?}") end
function M.is_formula(name) return ENVIRONMENTS[name] == true end
function M.is_outer(name) return OUTER[name] == true end

return M
