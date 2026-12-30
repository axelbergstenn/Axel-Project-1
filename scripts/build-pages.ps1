<#
.SYNOPSIS
  Bygger en fast sida per aktie, fond och fondbolag, delningsbilder, sitemap.xml och robots.txt.

.DESCRIPTION
  Sajten är en enda sida där vyn styrs av det som står efter # (fondinsyn.se/#/aktie/SE0000115446).
  Sökmotorer läser inte det som står efter #, och en delad länk får ingen egen förhandsbild. Skriptet
  skapar därför en riktig sida för varje aktie, fond och fondbolag (fondinsyn.se/aktie/volvo-b/) med
  egen titel, beskrivning, delningsbild och innehållet förifyllt. När sidan har laddats tar appen över
  och visar samma vy som vanligt (sidan anger vyn i <body data-route="...">).

  Sidorna utgår från site/index.html och körs därför efter att versionsnumret satts i bygget.
  Delningsbilderna (1200 x 630) ritas som SVG och görs om till PNG med rsvg-convert. Finns inte
  rsvg-convert (till exempel lokalt i Windows) blir SVG-filerna kvar och sidorna använder standardbilden.
#>
param(
  [string]$Site = "site",
  [string]$BaseUrl = "https://www.fondinsyn.se",
  # Skriver även om site/index.html med förifyllt innehåll. Används bara i bygget, inte lokalt.
  [switch]$WriteHome
)

$ErrorActionPreference = "Stop"
$Inv = [System.Globalization.CultureInfo]::InvariantCulture
$Utf8 = New-Object System.Text.UTF8Encoding $false
$DataDir = Join-Path $Site "data"
$NB = [string][char]0xA0
$MINUS = [string][char]0x2212
$MONTHS = @("januari", "februari", "mars", "april", "maj", "juni", "juli", "augusti", "september", "oktober", "november", "december")
# Typsnitten i delningsbilderna, som på sajten. Arbetsflödet installerar dem från scripts/fonts.
$FONT = "'Inter Tight', 'DejaVu Sans', Arial, sans-serif"
$DISPLAY = "'Schibsted Grotesk', 'Inter Tight', 'DejaVu Sans', Arial, sans-serif"

# Samma regler som i app.js
$INDEX_RE = '(?i)index|indx|\bomx|passiv|tracker|\betf\b|\bzero\b|\baccess\b'
$MIXED_RE = '(?i)balanser|generation|stratega|\bmix|fokus \d|pension|flex|ränt|obligation|allokering|försiktig|offensiv \d'
$CLOSET_AR = 3
$CLOSET_FEE = 0.7

# ---------- Hjälpfunktioner ----------

function ReadJson($name) { [System.IO.File]::ReadAllText((Join-Path $DataDir $name), [System.Text.Encoding]::UTF8) | ConvertFrom-Json }
function Save($rel, $text) {
  $path = Join-Path $Site $rel
  $dir = Split-Path $path -Parent
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  [System.IO.File]::WriteAllText($path, $text, $Utf8)
}
function Esc($s) { ([string]$s).Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace('"', "&quot;") }
# Sidtitel "Namn – beskrivning | Fondinsyn". Blir den för lång för Googles träfflista (cirka 65 tecken) används den
# korta beskrivningen, som skiljer t.ex. aktien Electrolux Professional från samma bolag som obligationsemittent.
function PageTitle($name, $what, $short) {
  foreach ($t in @("$name – $what | Fondinsyn", "$name – $short | Fondinsyn")) { if ($t.Length -le 65) { return $t } }
  return "$name – $short"
}
# Beskrivningen i träfflistan kortas vid ett ordslut till cirka 160 tecken
function ShortDesc($d) {
  $d = [string]$d
  if ($d.Length -le 160) { return $d }
  $cut = $d.Substring(0, 157)
  $sp = $cut.LastIndexOf(" ")
  if ($sp -gt 100) { $cut = $cut.Substring(0, $sp) }
  return $cut.TrimEnd(",", ";", ":", " ") + "…"
}
function J($s) { '"' + (([string]$s) -replace '[\x00-\x1f]+', ' ').Replace('\', '\\').Replace('"', '\"') + '"' }
function Num($x) { if ($null -eq $x) { return $null }; return [double]$x }

# "Atlas Copco AB ser. A" -> "atlas-copco-ab-ser-a"
function Slug($s) {
  $t = ([string]$s).ToLowerInvariant().Replace("&", " och ").Normalize([System.Text.NormalizationForm]::FormD)
  $t = [regex]::Replace($t, '\p{Mn}', '')
  $t = [regex]::Replace($t, '[^a-z0-9]+', '-').Trim('-')
  if ($t.Length -gt 70) { $t = $t.Substring(0, 70).Trim('-') }
  if (-not $t) { $t = "x" }
  return $t
}
function Uniq($used, $slug, $suffix) {
  if ($used.ContainsKey($slug)) { $slug = $slug + "-" + (Slug $suffix) }
  $used[$slug] = 1
  return $slug
}

# Samma som prettyName i app.js: "VOLVO AB SER. B" -> "Volvo AB SER. B", "ELI LILLY" -> "Eli Lilly" (Slug påverkas inte)
$NAME_WORDS = '^(INC|LTD|CORP|OYJ|BHD|TBK|AIR|OIL|ELI|OLD|OAK|LAS|SUN|NEW|NET|BIO|BOX|CAP|GAS|BUY|YUM|RIO|YES|WAN|HAI|HUA|NAN|YA|ALL|DEV|VAR|HO|HOL|PRO|FIT|TAU|ORE|COS|GO|ONE|KIA|DOW|JAP|REF|RES|INV|IND|AYA|KOC|ARM|PHA|CO)$'
$NAME_CAPS = '^(SSAB|ASML|BASF|NCAB|CTEK|RVRC|AFRY|KGHM|PCCW|BPER|MSCI|IMCD|KDDI|NMDC|NHPC|RELX|CDON|ITAB|NYAB|AGCO|NAXS|SATS|IDFC|SPIE|CMOC|IBTC|AMMB|SMTC|WFSF|NVDR|PJSC|SGPS|GMBH|MBRS)\b'
$NAME_FIX = @{ "KGAA" = "KGaA"; "SPA" = "SpA"; "OF" = "of"; "AND" = "and"; "THE" = "the"; "FOR" = "for"; "DE" = "de"; "DO" = "do"; "COM" = "com"; "JPMORGAN" = "JPMorgan"; "STMICROELECTRONICS" = "STMicroelectronics"; "OSSDSIGN" = "OssDsign"
  "BIMOBJECT" = "BIMobject"; "CELLAVISION" = "CellaVision"; "RAYSEARCH" = "RaySearch"; "ADDTECH" = "Addtech"; "SINTERCAST" = "SinterCast" }
$NAME_SV = @(@('(?i)samhallsbyggnads', 'Samhällsbyggnads'), @('(?i)lundbergforetagen', 'Lundbergföretagen'), @('(?i)fastighetsforetagen', 'Fastighetsföretagen'), @('(?i)\bforvaltning\b', 'Förvaltning'),
  @('(?i)\bwastbygg\b', 'Wästbygg'), @('(?i)\bstendorren\b', 'Stendörren'), @('(?i)\boresund\b', 'Öresund'), @('(?i)\bnilorngruppen\b', 'Nilörngruppen'),
  @('(?i)^know it\b', 'Knowit'), @('(?i)^skandinaviska enskilda ban-c$', 'SEB C'), @('(?i)^asmdee b - asmodee$', 'Asmodee Group B'),
  @('(?i)^h ?& ?m hennes & mauritz', 'Hennes & Mauritz'), @('(?i)\bi grastorp\b', 'i Grästorp'), @('(?i)\bentertai$', 'Entertainment'), @('(?i)\bholdin$', 'Holding'))
function Pretty($name) {
  $name = [string]$name
  if (-not $name) { return $name }
  if ($name -ceq $name.ToUpperInvariant()) {
    $i = 0
    $parts = foreach ($w in [regex]::Split($name, '(\s+|-|/)')) {
      if ($NAME_FIX.ContainsKey($w) -and ($i -gt 0 -or $w.Length -gt 3)) { $NAME_FIX[$w] }
      elseif ($w -cmatch $NAME_CAPS) { $w }
      elseif (($w.Length -gt 3 -or $w -cmatch $NAME_WORDS) -and $w -cmatch '^[A-ZÅÄÖÉÜ]') { $w.Substring(0, 1) + $w.Substring(1).ToLowerInvariant() }
      else { $w }
      $i++
    }
    $name = $parts -join ""
  }
  # Tekniska tillägg från depåsystemen, samma som i appen
  $name = [regex]::Replace($name, '(?i)\s*/(new|the|de|pk|cayman( isl)?)\s*$', '')
  $name = [regex]::Replace($name, '(?i)\s+(ord(inary)?\.?\s+sh(ar)?e?s?|ord\.?|reg(istered)?\.?\s+shs?|shs)\s*$', '')
  $name = [regex]::Replace([regex]::Replace($name, '\s+-\s*$', ''), '\s{2,}', ' ')
  $name = [regex]::Replace($name, '(?i)[\s-]+cl(?:ass)?[\s.]+([a-d])$', [System.Text.RegularExpressions.MatchEvaluator] { param($m) " " + $m.Groups[1].Value.ToUpperInvariant() })
  $name = [regex]::Replace([regex]::Replace($name, '\s+-([A-D])$', ' $1'), '(?i)\s+rg$', '')
  $name = [regex]::Replace($name, '(?i)\s+Aktiebolag$', ' AB')
  $name = [regex]::Replace($name, '\s+(?:AB|Aktiebolag)[\s-]+([A-D])$', ' $1')
  foreach ($x in $NAME_SV) { $name = [regex]::Replace($name, $x[0], $x[1]) }
  return [regex]::Replace($name, '\b(INC|LTD|CORP|OYJ|ABP)\b', [System.Text.RegularExpressions.MatchEvaluator] { param($m) $m.Value.Substring(0, 1) + $m.Value.Substring(1).ToLowerInvariant() })
}

# Svensk talformatering: 1 574,2 och −5,3
function Fmt($v, [int]$dec) {
  $r = [math]::Round([double]$v, $dec)
  if ($r -eq 0) { $r = 0.0 }
  $s = $r.ToString("N$dec", $Inv).Replace(",", "_").Replace(".", ",").Replace("_", $NB)
  if ($s.StartsWith("-")) { $s = $MINUS + $s.Substring(1) }
  return $s
}
function Num0($n) { Fmt $n 0 }
function Signed($s, $v) { if ($v -gt 0) { return "+" + $s }; return $s }
function Mkr($v, [switch]$Sign) {
  $m = [double]$v / 1e6
  $s = if ([math]::Abs($m) -ge 100) { Fmt $m 0 } else { Fmt $m 1 }
  if ($Sign) { return Signed $s $m }; return $s
}
function BigSek($v, [switch]$Sign) {
  if ($null -eq $v) { return "–" }
  $v = [double]$v
  $a = [math]::Abs($v)
  if ($a -eq 0) { return "0 kr" }
  # Samma som bigSek i app.js: en decimal under 100 mkr, och "<0,1 mkr" i stället för "0 mkr"
  if ($a -gt 0 -and $a -lt 5e4) { return "<0,1 mkr" }
  $s = if ($a -ge 1e12) { (Fmt ($v / 1e9) 0) + " mdkr" } elseif ($a -ge 1e9) { (Fmt ($v / 1e9) 1) + " mdkr" } elseif ($a -ge 1e8) { (Fmt ($v / 1e6) 0) + " mkr" } else { (Fmt ($v / 1e6) 1) + " mkr" }
  if ($Sign) { return Signed $s $v }; return $s
}
function PctChange($v) { if ($null -eq $v) { return "–" }; return Signed ((Fmt ($v * 100) 1) + " %") $v }
function PctPlain($v) { if ($null -eq $v) { return "–" }; return (Fmt $v 1) + " %" }
function FeeText($fi) {
  if ($null -eq $fi.feeMax) { return "–" }
  if ($null -ne $fi.feeMin -and $fi.feeMin -lt $fi.feeMax) { return (Fmt $fi.feeMin 2) + "–" + (Fmt $fi.feeMax 2) + " %" }
  return (Fmt $fi.feeMax 2) + " %"
}
function QLabel($id) { return "Q" + $id.Substring(5) + " " + $id.Substring(0, 4) }
function DateText($iso) {
  $p = ([string]$iso).Split("-")
  if ($p.Count -ne 3) { return [string]$iso }
  return "{0} {1} {2}" -f [int]$p[2], $MONTHS[[int]$p[1] - 1], $p[0]
}
function Plural($n, $one, $many) { if ($n -eq 1) { return "1 $one" }; return (Num0 $n) + " $many" }
function JoinSv($items) {
  $items = @($items)
  if ($items.Count -eq 0) { return "" }
  if ($items.Count -eq 1) { return $items[0] }
  return (($items[0..($items.Count - 2)]) -join ", ") + " och " + $items[-1]
}
function SignClass($v) { if ($null -eq $v) { return "" }; if ($v -gt 0) { return "pos" }; if ($v -lt 0) { return "neg" }; return "" }
function Colored($v, $text) { return '<span class="' + (SignClass $v) + '">' + $text + "</span>" }
function A($url, $text) { return '<a href="' + (Esc $url) + '">' + (Esc $text) + "</a>" }
function Fig($label, $value, $note) { return "<div><dt>$label</dt><dd>$value</dd>" + $(if ($note) { '<span class="fig-note">' + $note + "</span>" } else { "" }) + "</div>" }
# Brickan med initialer, samma initialer och färg som avatar() i app.js
function Avatar([string]$name) {
  $words = @(($name -replace '[()&,.\-]', ' ') -split '\s+' | Where-Object { $_ -and $_ -notmatch '^(ab|publ|ser|series|class|inc|ltd|plc|corp|co|the|sa|asa|oyj|nv|sdb|[a-d])$' })
  $ini = if ($words.Count -gt 1) { $words[0].Substring(0, 1) + $words[1].Substring(0, 1) } else { $w0 = $(if ($words.Count) { $words[0] } else { $name }); $w0.Substring(0, [math]::Min(2, $w0.Length)) }
  $h = 0
  foreach ($ch in $name.ToCharArray()) { $h = ($h * 31 + [int]$ch) % 360 }
  return '<span class="avatar" style="--h:' + $h + '" aria-hidden="true">' + (Esc $ini.ToUpperInvariant()) + "</span>"
}
# Sidhuvudet på aktie-, fond-, fondbolags- och emittentsidorna, med samma mått som när appen har tagit över, så att inget
# hoppar. Knapparna fungerar först i appen, så här håller de bara sin plats.
function PageHead($crumbs, [string]$name, $buttons, $meta) {
  return '<div class="page-head"><div class="crumbs">' + $crumbs + " / " + (Esc $name) + '</div><div class="title-row"><div class="title-main">' + (Avatar $name) + "<h1>" + (Esc $name) + "</h1></div>" +
    $(if ($buttons) { '<div class="actions wait" aria-hidden="true">' + ((@($buttons) | ForEach-Object { '<span class="btn">' + $_ + "</span>" }) -join "") + "</div>" } else { "" }) + "</div>" +
    $(if ($meta) { '<p class="meta">' + $meta + "</p>" } else { "" }) + "</div>"
}
# Emittentens namn utan kupongen, samma som issuerName i app.js
function IssuerName([string]$n) { return ($n -replace '\s+\.\d{3,4}%$', '' -replace '(?i)/The$', '' -replace '^Oresundsbro', 'Öresundsbro') }
# "Jämförelseindex saknas" och liknande i fondernas rapporter
function BenchText([string]$b) { if (-not $b -or $b -match '(?i)saknas|ej till|inget|^[\s\-–.]*$|^n/?a$') { return "" }; return $b }
function Block($title, $inner, $cls) { return '<section class="block ' + $cls + '"><div class="block-head"><h2>' + $title + "</h2></div>" + $inner + "</section>" }

# Tabell: första kolumnen är vänsterställd (namn), resten högerställda (tal)
# Kolumn fyra och framåt döljs på mobil (hide-sm), som i appens tabeller
# $Left: antal kolumner från vänster som är text och vänsterställs (resten är tal)
function Table($heads, $rows, [int]$Left = 1) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('<div class="table-wrap"><table><thead><tr>')
  # Enheten sist i rubriken bryts inte isär, samma som i appens tabeller
  $heads = @($heads | ForEach-Object { [regex]::Replace([string]$_, ' (\((?:mkr|mdkr|SEK m|%)\))$', ' <span class="th-u">$1</span>') })
  for ($i = 0; $i -lt $heads.Count; $i++) {
    [void]$sb.Append($(if ($i -lt $Left) { '<th class="l" scope="col">' } elseif ($i -ge 3) { '<th class="hide-sm" scope="col">' } else { '<th scope="col">' }) + $heads[$i] + "</th>")
  }
  [void]$sb.Append("</tr></thead><tbody>")
  foreach ($r in $rows) {
    [void]$sb.Append("<tr>")
    for ($i = 0; $i -lt $r.Count; $i++) { [void]$sb.Append($(if ($i -eq 0) { '<td class="l name">' } elseif ($i -lt $Left) { '<td class="l">' } elseif ($i -ge 3) { '<td class="hide-sm">' } else { "<td>" }) + $r[$i] + "</td>") }
    [void]$sb.Append("</tr>")
  }
  if ($rows.Count -eq 0) { [void]$sb.Append('<tr><td class="empty" colspan="' + $heads.Count + '">Inga rader.</td></tr>') }
  [void]$sb.Append("</tbody></table></div>")
  return $sb.ToString()
}
function NewList { return , (New-Object System.Collections.Generic.List[object]) }

# ---------- Data ----------

$index = ReadJson "index.json"
$qMeta = $index.quarters[0]
$Q = [string]$qMeta.id
$QL = QLabel $Q
$asOf = DateText $qMeta.curr
# Läser ett kvartal och räknar som compute() i app.js (utan att exkludera indexfonder)
# $suffix "-world" läser utländska aktier. $Light hoppar över listorna per fond och aktie (räcker för rapporterna).
function LoadQuarter($qid, $suffix = "", [switch]$Light) {
  $raw = ReadJson "$qid$suffix.json"

  $stocks = NewList
  foreach ($x in $raw.stocks) {
    $stocks.Add([pscustomobject]@{
        isin = [string]$x[0]; name = (Pretty $x[1]); raw = [string]$x[1]; sector = $(if ($x[2]) { [string]$x[2] } else { "Övrigt" })
        price = $(if ($x[3]) { [double]$x[3] } else { 0.0 })
        h2 = 0.0; f2 = 0; h1b = 0.0; h2b = 0.0; flow = 0.0; nNew = 0; nExit = 0; val2 = 0.0; chg = $null
        isNew = $false; isGone = $false; netFlow = $null; slug = $null; split = $x[4]; country = [string]$x[5]
        holders = (NewList); trades = (NewList)
      })
  }

  $funds = NewList
  $fundById = @{}
  foreach ($x in $raw.funds) {
    $f = [pscustomobject]@{
      id = [string]$x[0]; name = [string]$x[1]; co = [string]$x[2]; aum2 = $x[5]; h = $x[6]
      both = ($null -ne $x[4] -and $null -ne $x[5]); val = 0.0; nHold = 0; rows = (NewList)
    }
    $funds.Add($f)
    $fundById[$f.id] = $f
  }

  foreach ($f in $funds) {
    $has2 = $null -ne $f.aum2
    foreach ($r in $f.h) {
      $s = $stocks[[int]$r[0]]
      $s1 = if ($r[1]) { [double]$r[1] } else { 0.0 }
      $s2 = if ($r[2]) { [double]$r[2] } else { 0.0 }
      $d = ($s2 - $s1) * $s.price
      if (-not $Light) { $f.rows.Add([pscustomobject]@{ s = $s; s1 = $s1; s2 = $s2; v = $s2 * $s.price; d = $d }) }
      if ($s2 -and $has2) {
        $f.val += $s2 * $s.price; $f.nHold++
        $s.h2 += $s2; $s.f2++
        if (-not $Light) { $s.holders.Add([pscustomobject]@{ f = $f; v = $s2 * $s.price; s1 = $s1; s2 = $s2 }) }
      }
      if (-not $f.both) { continue }
      $s.h1b += $s1; $s.h2b += $s2; $s.flow += $d
      if (-not $s1 -and $s2) { $s.nNew++ }
      if ($s1 -and -not $s2) { $s.nExit++ }
      if ($s1 -ne $s2 -and -not $Light) { $s.trades.Add([pscustomobject]@{ f = $f; d = $d; s1 = $s1; s2 = $s2 }) }
    }
  }
  $tFunds = @($funds | Where-Object { $_.both }).Count
  $tHeld = 0; $tValue = 0.0; $tNet = 0.0
  foreach ($s in $stocks) {
    $s.val2 = $s.h2 * $s.price
    if ($s.h1b) { $s.chg = ($s.h2b - $s.h1b) / $s.h1b }
    $s.isNew = $s.h1b -eq 0 -and $s.h2b -gt 0
    $s.isGone = $s.h2b -eq 0 -and $s.h1b -gt 0
    if (-not ($s.isNew -or $s.isGone)) { $s.netFlow = $s.flow; $tNet += $s.flow }
    if ($s.f2) { $tHeld++ }
    $tValue += $s.val2
  }
  return [pscustomobject]@{ raw = $raw; meta = $raw.meta; stocks = $stocks; funds = $funds; fundById = $fundById; tFunds = $tFunds; tHeld = $tHeld; tValue = $tValue; tNet = $tNet }
}

Write-Host "Sidor: bygger från $QL"
$cur = LoadQuarter $Q
$raw = $cur.raw; $stocks = $cur.stocks; $funds = $cur.funds; $fundById = $cur.fundById
$tFunds = $cur.tFunds; $tHeld = $cur.tHeld; $tValue = $cur.tValue; $tNet = $cur.tNet

$infos = NewList
$infoById = @{}
foreach ($x in $raw.fundInfo) {
  $fi = [pscustomobject]@{
    id = [string]$x[0]; name = [string]$x[1]; co = [string]$x[2]; bench = [string]$x[3]; aum = (Num $x[4])
    feeMin = (Num $x[5]); feeMax = (Num $x[6]); perf = [bool]$x[7]; ar = (Num $x[8]); sd = (Num $x[9]); slug = $null; m = $fundById[[string]$x[0]]
    eq = (Num $x[10]); isIndex = ([string]$x[1] -match $INDEX_RE)
  }
  $infos.Add($fi)
  $infoById[$fi.id] = $fi
}

# Fondbolag (skiftlägeskänsliga nycklar, precis som i appen)
$companies = New-Object 'System.Collections.Generic.Dictionary[string,object]'
foreach ($fi in $infos) {
  if (-not $companies.ContainsKey($fi.co)) {
    $companies[$fi.co] = [pscustomobject]@{ name = $fi.co; funds = (NewList); aum = 0.0; feeAum = 0.0; feeBase = 0.0; se = 0.0; slug = $null }
  }
  $c = $companies[$fi.co]
  $c.funds.Add($fi)
  if ($fi.aum) { $c.aum += $fi.aum }
  if ($null -ne $fi.feeMax -and $fi.aum) { $c.feeAum += $fi.aum * $fi.feeMax; $c.feeBase += $fi.aum }
  if ($fi.m) { $c.se += $fi.m.val }
}
function CoFee($c) { if ($c.feeBase) { return (Fmt ($c.feeAum / $c.feeBase) 2) + " %" }; return "–" }

# Historik för staplarna i delningsbilden
$hist = $null; $hq = -1
try {
  $hist = ReadJson "history-se.json"
  $hq = [array]::IndexOf([string[]]@($hist.quarters), $Q)
} catch { Write-Host "  ingen historik: $($_.Exception.Message)" }
function FlowBars($isin) {
  if (-not $hist -or $hq -lt 1) { return $null }
  $e = $hist.stocks.$isin
  if (-not $e) { return $null }
  $byQ = @{}
  foreach ($r in $e[3]) { $byQ[[int]$r[0]] = $r }
  $out = @()
  for ($k = [math]::Max(1, $hq - 11); $k -le $hq; $k++) {
    $r = $byQ[$k]
    $out += [double]$(if ($r -and $null -ne $r[3]) { $r[3] } else { 0 })
  }
  return , $out
}

# ---------- Adresser ----------

$pageStocks = @($stocks | Where-Object { $_.f2 -gt 0 } | Sort-Object isin)
$used = @{}
# Adressen räknas på namnet som det står i källan, så att den inte ändras när namnen snyggas till
foreach ($s in $pageStocks) { $s.slug = Uniq $used (Slug $s.raw) $s.isin }
# Två aktieslag med samma namn (t.ex. stam- och preferensaktie) skiljs åt med ISIN i sidtiteln
$nameCount = @{}; foreach ($s in $pageStocks) { $nameCount[$s.name] = 1 + [int]$nameCount[$s.name] }
$used = @{}
foreach ($fi in @($infos | Sort-Object id)) { $fi.slug = Uniq $used (Slug $fi.name) $fi.id }
$used = @{}
$coList = @($companies.Values | Sort-Object name)
$n = 0
foreach ($c in $coList) { $n++; $c.slug = Uniq $used (Slug $c.name) $n }

function StockUrl($s) { if ($s.slug) { return "/aktie/$($s.slug)/" }; return "/#/aktie/$($s.isin)" }
function FundUrl($id) { $fi = $infoById[$id]; if ($fi) { return "/fond/$($fi.slug)/" }; return "/#/fond/" + [uri]::EscapeDataString($id) }
function CoUrl($co) { if ($companies.ContainsKey($co)) { return "/fondbolag/$($companies[$co].slug)/" }; return "/#/fondbolag/" + [uri]::EscapeDataString($co) }

# Gamla sidor tas bort så att aktier och fonder som försvunnit inte ligger kvar
foreach ($dir in @("aktie", "fond", "fondbolag", "aktier", "fonder", "ordlista", "rapport", "og", "data/fund", "data/hist", "data/csv", "oppen-data", "data/insyn", "data/rf", "data/re", "rantor", "emittent", "integritet", "dubbelsignal", "sparande", "signaler", "agarandel", "toppfonder", "backtest", "metod", "rss", "data/dataset", "insyn", "blankning", "uppkop", "avgifter", "risk")) {
  $p = Join-Path $Site $dir
  if (Test-Path $p) { Remove-Item $p -Recurse -Force }
}

# ---------- Små datafiler för appen ----------
# En fond- eller aktiesida hämtar bara det den behöver i stället för de stora filerna (se fundWorld,
# needStockHistory, needProfiles och needSearchNames i app.js):
#   data/fund/<id>.json    fondens utländska innehav
#   data/hist/<isin>.json  historiken för en svensk aktie
#   data/profiles.json     aktiv andel, tio största och antal aktier per fond
#   data/search.json       utländska aktier att söka bland

# JSON utan ConvertTo-Json, som i Windows PowerShell 5.1 gör om listor till objekt
function JVal($v) {
  if ($null -eq $v) { return "null" }
  if ($v -is [string]) { return J $v }
  if ($v -is [bool]) { if ($v) { return "true" }; return "false" }
  if ($v -is [System.Collections.IList]) {
    $parts = New-Object 'System.Collections.Generic.List[string]'
    foreach ($x in $v) { $parts.Add((JVal $x)) }
    return "[" + [string]::Join(",", $parts) + "]"
  }
  if ($v -is [int] -or $v -is [long]) { return $v.ToString($Inv) }
  return ([double]$v).ToString("R", $Inv)
}

$rawW = $null
try { $rawW = ReadJson "$Q-world.json" } catch { Write-Host "  ingen utlandsdata: $($_.Exception.Message)" }

# Alla aktieinnehav per fond med värde i kronor, som fundPositions() i app.js
$pos = @{}
function AddPos($id, $isin, $v) {
  if (-not $pos.ContainsKey($id)) { $pos[$id] = New-Object System.Collections.Generic.List[object] }
  $pos[$id].Add(@([string]$isin, [double]$v))
}
foreach ($f in $funds) {
  if ($null -eq $f.aum2) { continue }
  foreach ($r in $f.rows) { if ($r.s2 -and $r.s.price) { AddPos $f.id $r.s.isin $r.v } }
}

$fundFiles = @{}; $wF2 = @{}; $wH2 = @{}
if ($rawW) {
  $wStocks = $rawW.stocks
  foreach ($x in $rawW.funds) {
    $id = [string]$x[0]; $has2 = $null -ne $x[5]
    $idx = @{}
    $sub = New-Object System.Collections.Generic.List[object]
    $h = New-Object System.Collections.Generic.List[object]
    foreach ($r in $x[6]) {
      $i = [int]$r[0]; $st = $wStocks[$i]
      if (-not $idx.ContainsKey($i)) { $idx[$i] = $sub.Count; $sub.Add($st) }
      $h.Add(@($idx[$i], $r[1], $r[2]))
      $s2 = if ($r[2]) { [double]$r[2] } else { 0.0 }
      if ($s2 -and $has2) {
        if (-not $wF2.ContainsKey($i)) { $wF2[$i] = 0; $wH2[$i] = 0.0 }
        $wF2[$i] = $wF2[$i] + 1; $wH2[$i] = $wH2[$i] + $s2
        if ($st[3]) { AddPos $id $st[0] ($s2 * [double]$st[3]) }
      }
    }
    $fundFiles[$id] = '{"q":' + (J $Q) + ',"stocks":' + (JVal $sub) + ',"funds":[' + (JVal @($x[0], $x[1], $x[2], $x[3], $x[4], $x[5], $h)) + "]}"
  }
}

$allIds = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($fi in $infos) { [void]$allIds.Add($fi.id) }
foreach ($f in $funds) { [void]$allIds.Add($f.id) }
foreach ($k in $fundFiles.Keys) { [void]$allIds.Add($k) }
if ($rawW) {
  $empty = '{"q":' + (J $Q) + ',"stocks":[],"funds":[]}'
  foreach ($id in $allIds) { Save "data/fund/$id.json" $(if ($fundFiles.ContainsKey($id)) { $fundFiles[$id] } else { $empty }) }
}

# Vikter per fond och region (minst 80 % svenska eller utländska aktier), som stockWeights() och regionOf()
$wts = @{}
foreach ($id in @($pos.Keys)) {
  $w = @{}; $tot = 0.0; $seV = 0.0
  foreach ($o in $pos[$id]) { $tot += $o[1]; if ($o[0].StartsWith("SE")) { $seV += $o[1] } }
  $div = if ($tot) { $tot } else { 1.0 }
  foreach ($o in $pos[$id]) { $w[$o[0]] = [double]$w[$o[0]] + $o[1] / $div }
  $region = $null
  if ($tot) { $share = $seV / $tot; if ($share -ge 0.8) { $region = "se" } elseif ($share -le 0.2) { $region = "world" } }
  $wts[$id] = @{ w = $w; n = $pos[$id].Count; region = $region }
}

# Index = indexfondernas sammanlagda innehav viktat efter storlek, som indexProxy()
$proxy = @{}; $proxyTot = @{}
foreach ($reg in @("se", "world")) {
  $sum = @{}; $tot = 0.0
  foreach ($fi in $infos) {
    if (-not $fi.isIndex -or -not $fi.aum -or -not $wts.ContainsKey($fi.id) -or $wts[$fi.id].region -ne $reg) { continue }
    $fw = $wts[$fi.id].w
    foreach ($k in $fw.Keys) { $sum[$k] = [double]$sum[$k] + $fw[$k] * $fi.aum }
    $tot += $fi.aum
  }
  if ($tot) {
    $t2 = 0.0
    foreach ($k in @($sum.Keys)) { $sum[$k] = $sum[$k] / $tot; $t2 += $sum[$k] }
    $proxy[$reg] = $sum; $proxyTot[$reg] = $t2
  }
}

# Aktiv andel = halva summan av viktskillnaderna mot index, som fundProfile()
$profiles = @{}
foreach ($id in $allIds) {
  if (-not $wts.ContainsKey($id)) { continue }
  $x = $wts[$id]
  $ws = @($x.w.Values | Sort-Object -Descending)
  if (-not $ws.Count) { continue }
  $top10 = 0.0
  for ($i = 0; $i -lt [math]::Min(10, $ws.Count); $i++) { $top10 += $ws[$i] }
  $active = $null
  $px = if ($x.region) { $proxy[$x.region] } else { $null }
  $fi = $infoById[$id]
  if ($px -and -not ($fi -and $fi.isIndex)) {
    $diff = 0.0; $pIn = 0.0
    foreach ($k in $x.w.Keys) { $pv = [double]$px[$k]; $diff += [math]::Abs($x.w[$k] - $pv); $pIn += $pv }
    $active = ($diff + $proxyTot[$x.region] - $pIn) / 2
  }
  $profiles[$id] = @($active, $top10, $x.n, $x.region)
}
if ($rawW) {
  $pp = foreach ($id in $profiles.Keys) {
    $p = $profiles[$id]
    (J $id) + ":" + (JVal @($(if ($null -ne $p[0]) { [math]::Round($p[0], 5) } else { $null }), [math]::Round($p[1], 5), $p[2], $p[3]))
  }
  Save "data/profiles.json" ('{"q":' + (J $Q) + ',"p":{' + (@($pp) -join ",") + "}}")

  $names = New-Object 'System.Collections.Generic.List[string]'
  foreach ($i in $wF2.Keys) {
    $st = $wStocks[$i]
    $price = if ($st[3]) { [double]$st[3] } else { 0.0 }
    $names.Add((JVal @($st[0], $st[1], $st[2], $st[5], $wF2[$i], [math]::Round($wH2[$i] * $price))))
  }
  Save "data/search.json" ('{"q":' + (J $Q) + ',"stocks":[' + [string]::Join(",", $names) + "]}")
}

if ($hist) {
  $qs = JVal @($hist.quarters)
  foreach ($prop in $hist.stocks.PSObject.Properties) {
    Save "data/hist/$($prop.Name).json" ('{"quarters":' + $qs + ',"s":' + (JVal $prop.Value) + "}")
  }
}
Write-Host "  små datafiler: $($allIds.Count) fonder, $($profiles.Count) fondprofiler, $($wF2.Count) utländska aktier"

# ---------- Insynsarkivet: en fil per aktie och en sammanställning för tolv månader ----------
# site/data/insyn-arkiv/ fylls på av scripts/build-insider.ps1. Här delas det upp så att aktiesidan bara hämtar sin aktie.
$archDir = Join-Path $DataDir "insyn-arkiv"
if (Test-Path $archDir) {
  $byIsin = @{}
  $yearRows = New-Object System.Collections.Generic.List[string]
  $since = (Get-Date).Date.AddDays(-365).ToString("yyyy-MM-dd")
  $rx = [regex]'^\["[^"]*","([^"]*)","(?:[^"\\]|\\.)*","([^"]*)"'
  foreach ($file in (Get-ChildItem $archDir -Filter *.json | Sort-Object Name -Descending)) {
    foreach ($line in [System.IO.File]::ReadAllLines($file.FullName, [System.Text.Encoding]::UTF8)) {
      if (-not $line.StartsWith('["')) { continue }
      $row = $line.TrimEnd(",")
      $m = $rx.Match($row)
      if (-not $m.Success) { continue }
      $isin = $m.Groups[2].Value
      if (-not $isin) { continue }
      if (-not $byIsin.ContainsKey($isin)) { $byIsin[$isin] = New-Object System.Collections.Generic.List[string] }
      $byIsin[$isin].Add($row)
      if ($m.Groups[1].Value -ge $since) { $yearRows.Add($row) }
    }
  }
  foreach ($isin in $byIsin.Keys) { Save "data/insyn/$isin.json" ('{"rows":[' + ($byIsin[$isin] -join ",") + "]}") }
  $insynArchive = @{}
  foreach ($isin in $byIsin.Keys) { $insynArchive[$isin] = 1 }
  # Köp, sälj och antal köpare per aktie de senaste tolv månaderna
  $agg = @{}
  if ($yearRows.Count) {
    foreach ($r in ("[" + ($yearRows -join ",") + "]" | ConvertFrom-Json)) {
      if ($null -eq $r[11] -or ($r[7] -ne "Förvärv" -and $r[7] -ne "Avyttring")) { continue }
      $k = [string]$r[3]
      if (-not $agg.ContainsKey($k)) { $agg[$k] = @{ name = [string]$r[2]; buy = 0.0; sell = 0.0; buyers = @{} } }
      if ($r[7] -eq "Förvärv") { $agg[$k].buy += [double]$r[11]; $agg[$k].buyers[[string]$r[4]] = 1 } else { $agg[$k].sell += [double]$r[11] }
    }
  }
  $yr = foreach ($k in $agg.Keys) { "[" + (J $k) + "," + (J $agg[$k].name) + "," + [math]::Round($agg[$k].buy).ToString($Inv) + "," + [math]::Round($agg[$k].sell).ToString($Inv) + "," + $agg[$k].buyers.Count + "]" }
  Save "data/insider-year.json" ('{"from":' + (J $since) + ',"rows":[' + (@($yr) -join ",") + "]}")
  Write-Host "  insynsarkiv: $($byIsin.Count) aktier, $($yearRows.Count) affärer senaste året"
}

# ---------- Räntor: en fil per fond och per emittent ----------
# site/data/<kvartal>-rates-funds.json byggs av scripts/build-rates.ps1. Här delas den upp så att fondsidan och
# emittentsidan bara hämtar sitt: data/rf/<fond>.json och data/re/<emittent>.json, med alla kvartal som finns.
$rfParts = @{}; $reParts = @{}; $rateQs = 0; $issLatest = $null
foreach ($rq in $index.quarters) {
  $hp = Join-Path $DataDir "$($rq.id)-rates-funds.json"
  if (-not (Test-Path $hp)) { continue }
  $rateQs++
  $heavyText = [System.IO.File]::ReadAllText($hp, [System.Text.Encoding]::UTF8)
  $heavy = $heavyText | ConvertFrom-Json
  # build-rates.ps1 skriver en fond per rad: fondens del sparas som den är, utan att göras om till JSON igen
  $rawFund = @{}
  foreach ($m in [regex]::Matches($heavyText, '(?m)^"([^"]+)":(\{.*\}),?\r?$')) { $rawFund[$m.Groups[1].Value] = $m.Groups[2].Value }
  $iss = @{}
  foreach ($prop in $heavy.funds.PSObject.Properties) {
    $fid = $prop.Name; $x = $prop.Value
    if (-not $rfParts.ContainsKey($fid)) { $rfParts[$fid] = New-Object System.Collections.Generic.List[string] }
    if ($rawFund.ContainsKey($fid)) { $rfParts[$fid].Add((J $rq.id) + ":" + $rawFund[$fid]) }
    foreach ($b in $x.b) {
      $key = [string]$b[2]
      if (-not $key) { continue }
      if (-not $iss.ContainsKey($key)) { $iss[$key] = @{ f = @{}; b = @{} } }
      $e = $iss[$key]
      if (-not $e.f.ContainsKey($fid)) { $e.f[$fid] = @{ v1 = 0.0; v2 = 0.0; flow = $null } }
      $ef = $e.f[$fid]
      $ef.v1 += [double]$b[8]; $ef.v2 += [double]$b[9]
      if ($null -ne $b[11]) { $ef.flow = [double]$ef.flow + [double]$b[11] }
      $isin = [string]$b[0]
      if (-not $e.b.ContainsKey($isin)) { $e.b[$isin] = @{ name = [string]$b[1]; mat = $b[4]; fl = $b[5]; v2 = 0.0; v1 = 0.0; n = 0 } }
      $eb = $e.b[$isin]
      $eb.v1 += [double]$b[8]; $eb.v2 += [double]$b[9]
      if ([double]$b[9] -gt 0) { $eb.n++ }
    }
  }
  if ($rq.id -eq $Q) { $issLatest = $iss }
  foreach ($key in $iss.Keys) {
    $e = $iss[$key]
    $fr = foreach ($fid in $e.f.Keys) { $ef = $e.f[$fid]; "[" + (J $fid) + "," + [math]::Round($ef.v1).ToString($Inv) + "," + [math]::Round($ef.v2).ToString($Inv) + "," + $(if ($null -eq $ef.flow) { "null" } else { [math]::Round($ef.flow).ToString($Inv) }) + "]" }
    $br = foreach ($isin in $e.b.Keys) { $eb = $e.b[$isin]; "[" + (J $isin) + "," + (J $eb.name) + "," + (J $eb.mat) + "," + $(if ($null -eq $eb.fl) { "null" } else { $eb.fl }) + "," + [math]::Round($eb.v2).ToString($Inv) + "," + $eb.n + "," + [math]::Round($eb.v1).ToString($Inv) + "]" }
    if (-not $reParts.ContainsKey($key)) { $reParts[$key] = New-Object System.Collections.Generic.List[string] }
    $reParts[$key].Add((J $rq.id) + ':{"f":[' + (@($fr) -join ",") + '],"b":[' + (@($br) -join ",") + "]}")
  }
}
foreach ($fid in $rfParts.Keys) { Save "data/rf/$fid.json" ("{" + ($rfParts[$fid] -join ",") + "}") }
foreach ($key in $reParts.Keys) { Save "data/re/$key.json" ("{" + ($reParts[$key] -join ",") + "}") }
Write-Host "  räntor: $rateQs kvartal, $($rfParts.Count) fonder, $($reParts.Count) emittenter"

# ---------- Delningsbilder ----------

$HasRsvg = [bool](Get-Command rsvg-convert -ErrorAction SilentlyContinue)
function FitSize($text, $size, $min, $maxW, $factor) {
  while ($size -gt $min -and $text.Length * $size * $factor -gt $maxW) { $size -= 2 }
  return $size
}
function Clip($text, $size, $maxW, $factor) {
  $max = [math]::Floor($maxW / ($size * $factor))
  if ($text.Length -le $max) { return $text }
  return $text.Substring(0, [math]::Max(1, $max - 1)).TrimEnd(" ", ",", "·") + "…"
}
function TextEl($x, $y, $size, $color, $text, $extra, $family) {
  if (-not $family) { $family = $FONT }
  return '<text x="' + $x + '" y="' + $y + '" font-family="' + $family + '" font-size="' + $size + '" fill="' + $color + '"' + $extra + ">" + (Esc $text) + "</text>"
}

# stats: lista med @(etikett, värde, färg). bars: nettoköp per kvartal (eller $null). Annars en textrad.
function OgSvg($title, $sub, $stats, $label, $bars, $line) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="630" viewBox="0 0 1200 630">')
  [void]$sb.Append('<rect width="1200" height="630" fill="#ffffff"/><rect width="1200" height="8" fill="#0c2e23"/>')
  # Loggan: Kvartal-symbolen (fyra delar, senaste kvartalet i grönt) och namnet
  [void]$sb.Append('<g transform="translate(72,50) scale(1.3)"><path d="M17.5 2.08A14 14 0 0 1 29.92 14.5H17.5Z" fill="#0e6b4e"/><path d="M29.92 17.5A14 14 0 0 1 17.5 29.92V17.5ZM14.5 29.92A14 14 0 0 1 2.08 17.5H14.5ZM2.08 14.5A14 14 0 0 1 14.5 2.08V14.5Z" fill="#0f1a16"/></g>')
  [void]$sb.Append((TextEl 128 84 32 "#0f1a16" "Fondinsyn" ' font-weight="700"' $DISPLAY))
  $ts = FitSize $title 64 40 1056 0.6
  [void]$sb.Append((TextEl 72 205 $ts "#0f1a16" (Clip $title $ts 1056 0.6) ' font-weight="700"' $DISPLAY))
  [void]$sb.Append((TextEl 72 255 28 "#5b6862" (Clip $sub 28 1056 0.55) ""))
  for ($i = 0; $i -lt $stats.Count; $i++) {
    $x = 72 + $i * 352
    $v = [string]$stats[$i][1]
    $vs = FitSize $v 50 28 330 0.6
    [void]$sb.Append((TextEl $x 335 24 "#5b6862" $stats[$i][0] ""))
    [void]$sb.Append((TextEl $x 392 $vs $stats[$i][2] $v ' font-weight="500"'))
  }
  [void]$sb.Append('<line x1="72" y1="432" x2="1128" y2="432" stroke="#dbe1de" stroke-width="2"/>')
  [void]$sb.Append((TextEl 72 476 22 "#5b6862" $label ""))
  if ($bars) {
    $pos = 0.0; $neg = 0.0
    foreach ($b in $bars) { if ($b -gt $pos) { $pos = $b }; if (-$b -gt $neg) { $neg = -$b } }
    $span = $pos + $neg
    if ($span -le 0) { $span = 1 }
    $top = 500; $h = 92
    $base = $top + $h * $pos / $span
    $slot = 1056 / $bars.Count
    $w = [math]::Round($slot * 0.62, 1)
    for ($i = 0; $i -lt $bars.Count; $i++) {
      $b = $bars[$i]
      $bh = [math]::Max([double]2, [math]::Abs($b) / $span * $h)
      if ($b -eq 0) { $bh = 0 }
      $x = [math]::Round(72 + $i * $slot + ($slot - $w) / 2, 1)
      $y = if ($b -ge 0) { $base - $bh } else { $base }
      $color = if ($b -ge 0) { "#2f6fbf" } else { "#b8322a" }
      $op = if ($i -eq $bars.Count - 1) { "1" } else { "0.55" }
      [void]$sb.Append('<rect x="' + $x + '" y="' + [math]::Round($y, 1) + '" width="' + $w + '" height="' + [math]::Round($bh, 1) + '" rx="3" fill="' + $color + '" fill-opacity="' + $op + '"/>')
    }
    [void]$sb.Append('<line x1="72" y1="' + [math]::Round($base, 1) + '" x2="1128" y2="' + [math]::Round($base, 1) + '" stroke="#a2bcb1" stroke-width="1.5"/>')
  } elseif ($line) {
    [void]$sb.Append((TextEl 72 535 34 "#0f1a16" (Clip $line 34 1056 0.56) ' font-weight="600"'))
  }
  [void]$sb.Append("</svg>")
  return $sb.ToString()
}
function FlowColor($v) { if ($null -eq $v) { return "#0f1a16" }; if ($v -gt 0) { return "#1757a6" }; if ($v -lt 0) { return "#b8322a" }; return "#0f1a16" }
# Delningsbild för en kvartalsrapport: rubriken, nettoköpet och de fem största köpen som staplar.
# $items: lista med @(namn, nettoköp i kr)
function ReportOgSvg($kicker, $headline, $netLabel, $net, $items) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="630" viewBox="0 0 1200 630">')
  [void]$sb.Append('<rect width="1200" height="630" fill="#ffffff"/>')
  [void]$sb.Append('<g transform="translate(64,46) scale(1.15)"><path d="M17.5 2.08A14 14 0 0 1 29.92 14.5H17.5Z" fill="#0e6b4e"/><path d="M29.92 17.5A14 14 0 0 1 17.5 29.92V17.5ZM14.5 29.92A14 14 0 0 1 2.08 17.5H14.5ZM2.08 14.5A14 14 0 0 1 14.5 2.08V14.5Z" fill="#0f1a16"/></g>')
  [void]$sb.Append((TextEl 112 76 30 "#0f1a16" "Fondinsyn" ' font-weight="700"' $DISPLAY))
  [void]$sb.Append((TextEl 1136 76 24 "#0a5640" $kicker ' font-weight="500" text-anchor="end"'))
  # Rubriken på högst två rader
  $size = 50; $maxW = 1072; $factor = 0.54
  $words = ([string]$headline).Split(" "); $lines = @("");
  foreach ($w in $words) {
    $try = ($lines[-1] + " " + $w).Trim()
    if ($try.Length * $size * $factor -le $maxW -or -not $lines[-1]) { $lines[-1] = $try } elseif ($lines.Count -lt 2) { $lines += $w } else { $lines[-1] = Clip ($lines[-1] + " " + $w) $size $maxW $factor }
  }
  for ($i = 0; $i -lt $lines.Count; $i++) { [void]$sb.Append((TextEl 64 (170 + $i * 60) $size "#0f1a16" $lines[$i] ' font-weight="700"' $DISPLAY)) }
  $top = 170 + $lines.Count * 60 + 18
  # Nettoköpet till vänster
  [void]$sb.Append((TextEl 64 ($top + 40) 24 "#5b6862" $netLabel ""))
  [void]$sb.Append((TextEl 64 ($top + 112) 76 (FlowColor $net) (BigSek $net -Sign) ' font-weight="500" letter-spacing="-1"'))
  # De största köpen till höger
  $x0 = 560; $rowH = [math]::Min([double]44, (630 - 48 - ($top + 52)) / [math]::Max(1, $items.Count))
  [void]$sb.Append((TextEl $x0 ($top + 40) 22 "#5b6862" "Mest köpta aktier" ""))
  $max = 1.0
  foreach ($it in $items) { if ([double]$it[1] -gt $max) { $max = [double]$it[1] } }
  for ($i = 0; $i -lt $items.Count; $i++) {
    $y = $top + 52 + $i * $rowH
    $name = Clip ([string]$items[$i][0]) 24 225 0.55
    $w = [math]::Max([double]4, [double]$items[$i][1] / $max * 150)
    [void]$sb.Append((TextEl $x0 ($y + 28) 24 "#0f1a16" $name ' font-weight="500"'))
    [void]$sb.Append('<rect x="800" y="' + ($y + 12) + '" width="' + [math]::Round($w, 1).ToString($Inv) + '" height="18" rx="5" fill="#2f6fbf"/>')
    [void]$sb.Append((TextEl 1136 ($y + 28) 24 "#1757a6" (BigSek ([double]$items[$i][1]) -Sign) ' font-weight="700" text-anchor="end"'))
  }
  [void]$sb.Append('<rect y="606" width="1200" height="24" fill="#0c2e23"/>')
  [void]$sb.Append((TextEl 64 623 14 "#a2bcb1" "www.fondinsyn.se · Källa: Finansinspektionens fondinnehav" ""))
  [void]$sb.Append("</svg>")
  return $sb.ToString()
}

# Engelska tal och sektornamn för rapporten på engelska (/en/report/)
$EN_SECTOR = @{ "Industri" = "Industrials"; "Hälsovård" = "Health care"; "IT" = "IT"; "Sällanköpsvaror" = "Consumer discretionary"; "Fastigheter" = "Real estate"
  "Finans" = "Financials"; "Kommunikationstjänster" = "Communication services"; "Material" = "Materials"; "Dagligvaror" = "Consumer staples"; "Energi" = "Energy"; "Kraftförsörjning" = "Utilities" }
function EnSector($s) { if ($EN_SECTOR.ContainsKey([string]$s)) { return $EN_SECTOR[[string]$s] }; return [string]$s }
function EnNum($v, [int]$dec) {
  $t = ([math]::Round([double]$v, $dec)).ToString("N$dec", [System.Globalization.CultureInfo]::InvariantCulture)
  if ($t.StartsWith("-")) { $t = $MINUS + $t.Substring(1) }
  return $t
}
function EnSek($v, [switch]$Sign) {
  $v = [double]$v; $a = [math]::Abs($v)
  if ($a -eq 0) { return "SEK 0" }
  if ($a -lt 5e4) { return "<SEK 0.1m" }
  $t = if ($a -ge 1e9) { (EnNum ($a / 1e9) 1) + "bn" } elseif ($a -ge 1e8) { (EnNum ($a / 1e6) 0) + "m" } else { (EnNum ($a / 1e6) 1) + "m" }
  $sg = if ($v -lt 0) { $MINUS } elseif ($Sign) { "+" } else { "" }
  return "SEK " + $sg + $t
}
function EnMkr($v) { $m = [double]$v / 1e6; $t = if ([math]::Abs($m) -ge 100) { EnNum $m 0 } else { EnNum $m 1 }; if ($m -gt 0) { return "+" + $t }; return $t }
function EnJoin($items) {
  $items = @($items)
  if ($items.Count -eq 0) { return "" }
  if ($items.Count -eq 1) { return $items[0] }
  return (($items[0..($items.Count - 2)]) -join ", ") + " and " + $items[-1]
}
function Image($name, $svg) {
  Save "og/$name.svg" $svg
  if ($HasRsvg) { return "og/$name.png" }
  return "og/fondinsyn.png"
}

# ---------- Sidor ----------

$template = [System.IO.File]::ReadAllText((Join-Path $Site "index.html"), [System.Text.Encoding]::UTF8)
# Sidor som är avstängda tills vidare: <html data-off="rantor"> i index.html (samma strömbrytare som i app.js).
# Länkarna dit (data-part) tas bort ur mallen, och sidan byggs inte.
$OffPages = @([regex]::Match($template, '<html[^>]*\sdata-off="([^"]*)"').Groups[1].Value -split '\s+' | Where-Object { $_ })
foreach ($off in $OffPages) {
  $template = [regex]::Replace($template, '[ \t]*<(a|h2|span)\b[^>]*\sdata-part="' + [regex]::Escape($off) + '"[^>]*>.*?</\1>\n?', "")
}
$MakroOff = $OffPages -contains "rantor"
# Sidan ovanför en emittent: länken i brödsmulorna, dess text, och namn och adress till sökmotorernas brödsmulor
$IssUp = if ($MakroOff) { @("/#/fonder/rantefonder", "Räntefonder", "Fonder", "fonder/") } else { @("/rantor/", "Makro", "Makro", "rantor/") }
function TagOf($pattern) {
  $m = [regex]::Match($template, $pattern)
  if (-not $m.Success) { throw "Hittar inte $pattern i index.html" }
  return $m.Value
}
$tag = @{
  charset = TagOf '<meta charset="utf-8">'
  title = TagOf '<title>[^<]*</title>'
  desc = TagOf '<meta name="description" content="[^"]*">'
  ogTitle = TagOf '<meta property="og:title" content="[^"]*">'
  ogDesc = TagOf '<meta property="og:description" content="[^"]*">'
  ogUrl = TagOf '<meta property="og:url" content="[^"]*">'
  ogImage = TagOf '<meta property="og:image" content="[^"]*">'
  canon = TagOf '<link rel="canonical" href="[^"]*">'
  body = TagOf '<body>'
  main = TagOf '<main id="app" class="container" tabindex="-1"></main>'
}
$sitemap = NewList

# Strukturerad data (JSON-LD) som Google läser. $crumbs är namn och adress omväxlande:
# @("Aktier", "aktier/", "Volvo B", "aktie/volvo-b/"). Startsidan läggs till först.
function LdScripts($crumbs, $extra) {
  $lds = @()
  if ($crumbs) {
    $items = @('{"@type":"ListItem","position":1,"name":"Fondinsyn","item":' + (J ($BaseUrl + "/")) + "}")
    for ($i = 0; $i -lt $crumbs.Count; $i += 2) {
      $items += '{"@type":"ListItem","position":' + ($i / 2 + 2) + ',"name":' + (J $crumbs[$i]) + ',"item":' + (J ($BaseUrl + "/" + $crumbs[$i + 1])) + "}"
    }
    $lds += '{"@context":"https://schema.org","@type":"BreadcrumbList","itemListElement":[' + ($items -join ",") + "]}"
  }
  if ($extra) { $lds += $extra }
  return (@($lds | ForEach-Object { '<script type="application/ld+json">' + $_.Replace("</", "<\/") + "</script>" }) -join "`n  ")
}

# Datafilerna som sidan behöver, utöver index.json, front.json och kvartalet. Sidhuvudet börjar hämta dem direkt
# (se skriptet i site/index.html) så att de inte väntar på app.js eller på varandra.
function PreList($route) {
  $r = [string]$route
  $files = switch -regex ($r) {
    '^$' { @("data/history-se.json", "data/reports-pdf.json") }
    '^aktie/(.+)$' {
      $isin = $Matches[1]
      @("data/hist/$isin.json", "data/pages.json", "data/shares.json", "data/insider.json", "data/offers.json", "data/shorts.json", "data/bolag/_index.json") +
        @($(if ($insynArchive -and $insynArchive.ContainsKey($isin)) { "data/insyn/$isin.json" })) +
        @($(if (Test-Path (Join-Path $Site "data/bolag/$isin.json")) { "data/bolag/$isin.json" }))
    }
    '^fond/(.+)$' { @("data/fund/$($Matches[1]).json", "data/pages.json", "data/flows.json", "data/perf.json", "data/profiles.json", "data/$Q-rates.json") }
    '^rapport$' { @("data/history-se.json", "data/reports-pdf.json", "data/offers.json") }
    '^rapport/(\d{4}Q\d)$' { @("data/history-se.json", "data/reports-pdf.json", "data/offers.json") + @($(if ($Matches[1] -ne $Q) { "data/$($Matches[1]).json" })) }
    '^rapport/(\d{4}Q\d)/utland$' { @("data/history-world.json", "data/reports-pdf.json", "data/$($Matches[1])-world.json") + @($(if ($Matches[1] -ne $Q) { "data/$($Matches[1]).json" })) }
    '^(rantor|emittent)' { @("data/$Q-rates.json", "data/rates-market.json") }
    '^sparande' { @("data/flows.json") }
    '^insyn$' { @("data/insider.json", "data/insider-year.json") }
    '^blankning$' { @("data/shorts.json") }
    '^uppkop$' { @("data/offers.json", "data/history-se.json") }
    '^avgifter$' { @("data/profiles.json", "data/perf.json") }
    '^risk$' { @("data/perf.json") }
    default { @() }
  }
  return ((@($files | Where-Object { $_ }) | ForEach-Object { ", " + (J $_) }) -join "")
}

# $rel: "aktie/volvo-b/" (sparas som index.html) eller ett filnamn som "404.html"
function Page($rel, $route, $title, $desc, $image, $content, $Crumbs, $Ld, [switch]$NoIndex, [switch]$Keep, $Lang = "sv", $Alt) {
  $url = $BaseUrl + "/" + $(if ($rel.EndsWith("/")) { $rel } else { "" })
  $head = $tag.charset + "`n  <base href=`"/`">" + $(if ($NoIndex) { "`n  <meta name=`"robots`" content=`"noindex`">" } else { "" })
  $t = $template.Replace($tag.charset, $head)
  $t = $t.Replace($tag.title, "<title>" + (Esc $title) + "</title>")
  $desc = ShortDesc $desc
  $t = $t.Replace($tag.desc, '<meta name="description" content="' + (Esc $desc) + '">')
  $t = $t.Replace($tag.ogTitle, '<meta property="og:title" content="' + (Esc $title) + '">')
  $t = $t.Replace($tag.ogDesc, '<meta property="og:description" content="' + (Esc $desc) + '">')
  $t = $t.Replace($tag.ogUrl, '<meta property="og:url" content="' + (Esc $url) + '">')
  $t = $t.Replace($tag.ogImage, '<meta property="og:image" content="' + (Esc ($BaseUrl + "/" + $image)) + '">')
  $t = $t.Replace($tag.canon, '<link rel="canonical" href="' + (Esc $url) + '">')
  # Sidor på engelska, och länkar mellan språkversionerna (hreflang) när $Alt är den andra versionens adress
  if ($Lang -eq "en") { $t = $t.Replace('<html lang="sv"', '<html lang="en"').Replace('<meta property="og:locale" content="sv_SE">', '<meta property="og:locale" content="en_GB">') }
  if ($Alt) {
    $svUrl = if ($Lang -eq "en") { $BaseUrl + "/" + $Alt } else { $url }; $enUrl = if ($Lang -eq "en") { $url } else { $BaseUrl + "/" + $Alt }
    $canonNow = '<link rel="canonical" href="' + (Esc $url) + '">'
    $t = $t.Replace($canonNow, $canonNow + "`n  <link rel=`"alternate`" hreflang=`"sv`" href=`"" + (Esc $svUrl) + "`">`n  <link rel=`"alternate`" hreflang=`"en`" href=`"" + (Esc $enUrl) + "`">")
  }
  if ($route) { $t = $t.Replace($tag.body, '<body data-route="' + (Esc $route) + '"' + $(if ($Keep) { " data-keep" } else { "" }) + '>') }
  # Pilarna mellan leden i länkstigen, som i appen
  $content = [regex]::Replace([string]$content, '<div class="crumbs">.*?</div>', { param($m) $m.Value.Replace(" / ", '<span class="crumb-sep" aria-hidden="true"></span>') })
  $t = $t.Replace($tag.main, '<main id="app" class="container" tabindex="-1">' + $content + "</main>")
  $t = $t.Replace('"__LATEST__"', (J $Q)).Replace('/*PRE*/', (PreList $route))
  $ldHtml = LdScripts $Crumbs $Ld
  if ($ldHtml) { $t = $t.Replace("</head>", "  " + $ldHtml + "`n</head>") }
  if ($rel -eq "" -or $rel.EndsWith("/")) { Save ($rel + "index.html") $t } else { Save $rel $t }
  if (-not $NoIndex) { $script:sitemap.Add($url) }
}
function Source($appHref, $linkText) {
  return '<p class="desc section-gap">Källa: Finansinspektionens fondinnehav per kvartal, ' + $asOf + ". " + (A $appHref $linkText) + "</p>"
}
function ChangeText($h) {
  if (-not $h.f.both) { return "–" }
  if (-not $h.s1) { return '<span class="pos">Ny</span>' }
  $c = ($h.s2 - $h.s1) / $h.s1
  return Colored $c (PctChange $c)
}

# "Känn bolaget" i den fasta aktiesidan, för sökmotorer och läsare utan JavaScript: beskrivning, fakta, senaste
# kvartalsrapporten, affärsområdena och nästa rapport, ur data/bolag/<ISIN>.json (scripts/build-companies.py).
$KnowMon = @("jan", "feb", "mar", "apr", "maj", "jun", "jul", "aug", "sep", "okt", "nov", "dec")
function KnowMoney($v, $cur) {
  if ($null -eq $v) { return "–" }
  if (-not $cur -or $cur -eq "SEK") { return BigSek $v }
  $unit = @{ EUR = "euro"; USD = "dollar"; NOK = "norska kronor"; DKK = "danska kronor" }[[string]$cur]
  if (-not $unit) { $unit = $cur }
  $a = [math]::Abs([double]$v)
  if ($a -ge 1e9) { return (Fmt ([double]$v / 1e9) 1) + " md $unit" }
  if ($a -ge 1e6) { return (Fmt ([double]$v / 1e6) 0) + " mn $unit" }
  return (Fmt $v 0) + " $unit"
}
# "2026-09" och 3 månader: "jul–sep 2026"
function KnowPeriod($p, $m) {
  # en rapport vars period inte gick att avgöra (siffrorna gick inte att läsa): "kvartalet"
  if (-not $p -or [string]$p -notmatch '^\d{4}-\d\d') { return "kvartalet" }
  $mo = [int]$p.Substring(5, 2)
  if (-not $m) { $m = 3 }
  $start = ((($mo - [int]$m) % 12) + 12) % 12
  return $KnowMon[$start] + "–" + $KnowMon[$mo - 1] + " " + $p.Substring(0, 4)
}
# "VOLVO AB SER. B" blir "Volvo", som i appen
function KnowShort($name) {
  $n = [regex]::Replace([string]$name, '(?i)\s*\(publ\)', '')
  $n = [regex]::Replace($n, '(?i)[\s-]+(ser\.?|series|class)?\s*[A-D](\s+shs)?$', '')
  $n = [regex]::Replace($n, '(?i)\s+(AB|ASA|Oyj|AS|plc|SDB)$', '')
  # "HENNES & MAURITZ" blir "Hennes & Mauritz", korta ord ("SEB", "ABB") behålls
  if ($n -ceq $n.ToUpper()) {
    $n = (@($n.Trim().Split(" ") | ForEach-Object { if ($_.Length -gt 3) { $_.Substring(0, 1) + $_.Substring(1).ToLower() } else { $_ } }) -join " ")
  }
  return $n.Trim()
}
function KnowBlocks($s) {
  $path = Join-Path $DataDir "bolag/$($s.isin).json"
  if (-not (Test-Path $path)) { return $null }
  $k = [System.IO.File]::ReadAllText($path, $Utf8) | ConvertFrom-Json
  $name = KnowShort $s.name
  $finance = $s.sector -eq "Finans"
  $html = ""
  # Om bolaget
  $inner = ""
  if ($k.about) { $inner += '<p class="lead">' + (Esc $k.about.text) + "</p>" }
  $f = $k.facts
  $figs = ""
  if ($f) {
    if ($f.founded) { $figs += Fig "Grundat" ([string]$f.founded) }
    if ($f.hq) { $figs += Fig "Huvudkontor" (Esc $f.hq) }
    if ($f.employees) { $figs += Fig "Anställda" ("ca " + (Num0 $f.employees[0])) }
    if ($f.ceo) { $figs += Fig "Vd" (Esc $f.ceo) }
    if ($f.industry) { $figs += Fig "Bransch" (Esc $f.industry) }
    if ($f.list) { $figs += Fig "Handlas på" (Esc $f.list) }
  }
  if ($figs) { $inner += '<dl class="figures">' + $figs + "</dl>" }
  if ($inner) { $html += Block ("Lär känna " + (Esc $name)) $inner "section-gap" }
  # Senaste kvartalsrapporten
  $kr = $k.q
  $sentence = $null
  if ($kr) {
    $cur = $kr.cur
    $per = KnowPeriod $kr.p $kr.m
    $txt = @()
    if (-not $finance -and $kr.rev -and $null -ne $kr.rev[0]) {
      $t = "Under $per sålde $name för " + (KnowMoney $kr.rev[0] $cur)
      if ($null -ne $kr.rev[1] -and [double]$kr.rev[1] -gt 0) {
        $g = [double]$kr.rev[0] / [double]$kr.rev[1] - 1
        $t += ", " + (Fmt ([math]::Abs($g) * 100) 0) + " % " + $(if ($g -ge 0) { "mer" } else { "mindre" }) + " än samma period året innan"
      }
      $txt += $t + "."
      $sentence = $txt[0]
    }
    if ($kr.ebit -and $null -ne $kr.ebit[0]) {
      $txt += "Rörelseresultatet blev " + (KnowMoney $kr.ebit[0] $cur) + $(if ($null -ne $kr.ebit[1]) { " (" + (KnowMoney $kr.ebit[1] $cur) + " ett år tidigare)" } else { "" }) + "."
    }
    if ($kr.net -and $null -ne $kr.net[0]) {
      $txt += $(if ([double]$kr.net[0] -ge 0) { "Vinsten" } else { "Förlusten" }) + " efter skatt blev " + (KnowMoney ([math]::Abs([double]$kr.net[0])) $cur) + "."
    }
    if ($kr.eps -and $null -ne $kr.eps[0]) { $txt += "Resultat per aktie: " + (Fmt $kr.eps[0] 2) + " " + $(if ($cur -eq "SEK") { "kr" } else { $cur }) + "." }
    if ($kr.orders -and $kr.orders.'in') { $txt += "Nya order (orderingång): " + (KnowMoney $kr.orders.'in'[0] $cur) + "." }
    if ($null -ne $kr.react) {
      $rv = [double]$kr.react
      $txt += "Aktien " + $(if ($rv -ge 0) { "steg " } else { "föll " }) + (Fmt ([math]::Abs($rv)) 1) + " % den dag rapporten kom."
    }
    $inner = ""
    $hl = [string]$kr.headline
    if ($hl -and ([regex]::Matches($hl, '\d+')).Count -lt 2 -and $hl -notmatch '(?i)\b(AB|Abp|ASA|Oyj|plc|publ|Group|Holding)\b|^sammanfattning') {
      $rq = [string][char]0x201D  # citattecknet ” skrivet som tecken, PowerShell läser det annars som ett vanligt "
      $inner += '<p class="lead">' + $rq + (Esc $hl) + $rq + "</p>"
    }
    if ($txt.Count) { $inner += "<p>" + (Esc ($txt -join " ")) + "</p>" }
    if ($kr.events) { $inner += "<h3>Viktigt i kvartalet</h3><ul>" + ((@($kr.events) | ForEach-Object { "<li>" + (Esc $_) + "</li>" }) -join "") + "</ul>" }
    if ($kr.outlook -and $kr.outlook -cnotmatch '^[a-zåäö]') { $inner += "<h3>Bolaget om framtiden</h3><p>" + (Esc $kr.outlook) + "</p>" }
    $inner += '<p class="desc">Publicerad ' + (DateText $kr.date) + ". " + '<a href="' + (Esc $kr.url) + '" target="_blank" rel="noopener">Läs rapporten: ' + (Esc $kr.title) + "</a></p>"
    $html += Block ("Senaste kvartalsrapporten, " + $per) $inner "section-gap"
  }
  # Affärsområdena: senaste kvartalet om det finns, annars helåret
  $seg = $null; $segWhen = $null; $segCur = "SEK"
  if ($k.qseg -and $kr) { $seg = $k.qseg; $segWhen = KnowPeriod $k.qseg.p $k.qseg.m; $segCur = $kr.cur }
  elseif ($k.report -and $k.report.seg) { $seg = $k.report.seg; $segWhen = "helåret " + $k.report.fy; $segCur = $k.report.cur }
  if ($seg -and -not $finance) {
    $items = @($seg.items | Sort-Object { [double]$_[3] } -Descending)
    $rows = @($items | ForEach-Object {
        $line = "<li><strong>" + (Esc $_[0]) + "</strong>: " + (Fmt ([double]$_[3] * 100) 0) + " % av försäljningen"
        if ($null -ne $_[1]) { $line += ", " + (KnowMoney $_[1] $segCur) }
        if ($null -ne $_[4]) { $line += ", vinstmarginal " + (Fmt ([double]$_[4] * 100) 0) + " %" }
        $line + "</li>"
      })
    $html += Block ("Så tjänar " + (Esc $name) + " pengar") ('<p class="desc">Affärsområdena under ' + $segWhen + ".</p><ul>" + ($rows -join "") + "</ul>") "section-gap"
  }
  # Ett bolag i strukturerade data
  $ld = '{"@context":"https://schema.org","@type":"Corporation","name":' + (J $name)
  if ($k.about) { $ld += ',"description":' + (J $k.about.text) }
  if ($f -and $f.founded) { $ld += ',"foundingDate":' + (J ([string]$f.founded)) }
  if ($f -and $f.web) { $ld += ',"url":' + (J $f.web) }
  if ($f -and $f.hq) { $ld += ',"address":{"@type":"PostalAddress","addressLocality":' + (J $f.hq) + ',"addressCountry":"SE"}' }
  if ($f -and $f.employees) { $ld += ',"numberOfEmployees":{"@type":"QuantitativeValue","value":' + [int]$f.employees[0] + "}" }
  $ld += ',"identifier":' + (J $s.isin) + "}"
  if ($html) {
    $html += '<p class="desc section-gap">' + $(if ($k.cal -and $k.cal.next) { "Nästa rapport från " + (Esc $name) + ": " + (DateText $k.cal.next[0]) + ". " } else { "" }) +
      "Källor: bolagets egna rapporter och pressmeddelanden via MFN och årsredovisningen (ESEF).</p>"
  }
  return @{ html = $html; ld = $ld; sentence = $sentence }
}

# Aktier
foreach ($s in $pageStocks) {
  $holders = @($s.holders | Sort-Object v -Descending)
  $buys = @($s.trades | Where-Object { $_.d -gt 0 } | Sort-Object d -Descending | Select-Object -First 10)
  $sells = @($s.trades | Where-Object { $_.d -lt 0 } | Sort-Object d | Select-Object -First 10)
  $fundsText = Plural $s.f2 "svensk fond" "svenska fonder"

  $lead = "$($s.name) ägs av $fundsText med ett sammanlagt innehav på $(BigSek $s.val2) den $asOf."
  if ($null -ne $s.netFlow -and [math]::Abs($s.flow) -ge 1e6) {
    $lead += $(if ($s.flow -gt 0) { " Under $QL nettoköpte fonderna aktier för $(BigSek $s.flow)" } else { " Under $QL nettosålde fonderna aktier för $(BigSek (-$s.flow))" })
    $extra = @()
    if ($s.nNew) { $extra += (Plural $s.nNew "fond" "fonder") + " köpte in sig för första gången" }
    if ($s.nExit) { $extra += (Plural $s.nExit "fond" "fonder") + " sålde hela sitt innehav" }
    $lead += $(if ($extra.Count) { ", och " + (JoinSv $extra) + "." } else { "." })
  }
  if ($holders.Count) { $lead += " Största ägare är " + (JoinSv @($holders | Select-Object -First 3 | ForEach-Object { $_.f.name })) + "." }

  $metaParts = @((Esc $s.sector), $s.isin)
  if ($s.price) { $metaParts += "Kurs vid kvartalsslutet " + $asOf + ": " + (Fmt $s.price 1) + " kr" }
  $flowText = if ($null -eq $s.netFlow) { "–" } else { Colored $s.flow (BigSek $s.flow -Sign) }

  $holderRows = NewList
  foreach ($h in ($holders | Select-Object -First 25)) { $holderRows.Add(@((A (FundUrl $h.f.id) $h.f.name), (Mkr $h.v), (ChangeText $h))) }
  $buyRows = NewList; foreach ($t in $buys) { $buyRows.Add(@((A (FundUrl $t.f.id) $t.f.name), (Colored $t.d (Mkr $t.d -Sign)))) }
  $sellRows = NewList; foreach ($t in $sells) { $sellRows.Add(@((A (FundUrl $t.f.id) $t.f.name), (Colored $t.d (Mkr $t.d -Sign)))) }

  $kb = KnowBlocks $s
  $content = (PageHead '<a href="/aktier/">Aktier</a>' $s.name @("Bevaka", "Dela") ($metaParts -join " · ")) +
    '<dl class="figures">' + (Fig "Fonder som äger" (Num0 $s.f2)) + (Fig "Fondernas innehav" $(if ($s.price) { BigSek $s.val2 } else { "–" })) + (Fig "Nettoköp $QL" $flowText) +
    (Fig "Δ antal aktier" (Colored $s.chg (PctChange $s.chg))) + (Fig "Nya fonder" (Num0 $s.nNew)) + (Fig "Avvecklat" (Num0 $s.nExit)) + "</dl>" +
    '<p class="lead">' + (Esc $lead) + "</p>" +
    $(if ($kb) { $kb.html } else { "" }) +
    (Block "Största fondägare" (Table @("Fond", "Innehav (mkr)", "Förändring") $holderRows) "section-gap") +
    '<div class="grid-2 section-gap">' + (Block "Köpte mest $QL" (Table @("Fond", "Netto (mkr)") $buyRows) "") + (Block "Sålde mest $QL" (Table @("Fond", "Netto (mkr)") $sellRows) "") + "</div>" +
    (Source "/#/aktie/$($s.isin)" "Visa historik sedan 2018 och alla affärer")

  $bars = FlowBars $s.isin
  $stats = @(@("Fonder som äger", (Num0 $s.f2), "#0f1a16"), @("Fondernas innehav", (BigSek $s.val2), "#0f1a16"),
    @("Nettoköp $QL", $(if ($null -eq $s.netFlow) { "–" } else { BigSek $s.flow -Sign }), (FlowColor $s.netFlow)))
  $svg = if ($bars) { OgSvg $s.name "$($s.sector) · svenska fonders ägande · $QL" $stats "Fondernas nettoköp per kvartal, senaste $($bars.Count) kvartalen" $bars $null }
         else { OgSvg $s.name "$($s.sector) · svenska fonders ägande · $QL" $stats "Största fondägare" $null (JoinSv @($holders | Select-Object -First 3 | ForEach-Object { $_.f.name })) }
  $img = Image "aktie-$($s.slug)" $svg

  Page "aktie/$($s.slug)/" "aktie/$($s.isin)" (PageTitle $(if ($nameCount[$s.name] -gt 1) { "$($s.name) ($($s.isin))" } else { $s.name }) "vilka fonder äger aktien?" "fondägare") `
    "$fundsText äger $($s.name)$(if ($s.val2 -gt 0) { ' för ' + (BigSek $s.val2) }) ($asOf). Se vilka fonder som köper och säljer, största ägare och historik." $img $content `
    -Crumbs @("Aktier", "aktier/", $s.name, "aktie/$($s.slug)/") -Ld $(if ($kb) { $kb.ld } else { $null })
}
Write-Host "  $($pageStocks.Count) aktiesidor"

# Fonder
foreach ($fi in $infos) {
  $m = $fi.m
  $held = if ($m) { @($m.rows | Where-Object { $_.s2 -gt 0 } | Sort-Object v -Descending) } else { @() }
  $trades = if ($m -and $m.both) { @($m.rows | Where-Object { $_.s1 -ne $_.s2 -and -not $_.s.isNew -and -not $_.s.isGone }) } else { @() }
  $buys = @($trades | Where-Object { $_.d -gt 0 } | Sort-Object d -Descending | Select-Object -First 10)
  $sells = @($trades | Where-Object { $_.d -lt 0 } | Sort-Object d | Select-Object -First 10)
  $top3 = @($held | Select-Object -First 3 | ForEach-Object { $_.s.name })
  $fee = FeeText $fi
  $seVal = if ($m) { $m.val } else { 0.0 }

  $lead = "$($fi.name) förvaltas av $($fi.co) och har en fondförmögenhet på $(BigSek $fi.aum). Förvaltningsavgiften är $fee."
  if ($held.Count) { $lead += " Fonden äger " + (Plural $held.Count "svensk aktie" "svenska aktier") + " för $(BigSek $seVal), störst är " + (JoinSv $top3) + "." }
  if ($buys.Count -and $sells.Count) { $lead += " Under $QL köpte fonden mest $($buys[0].s.name) och sålde mest $($sells[0].s.name)." }

  $heldRows = NewList
  foreach ($r in ($held | Select-Object -First 30)) {
    $chg = if (-not $m.both) { "–" } elseif (-not $r.s1) { '<span class="pos">Ny</span>' } else { $c = ($r.s2 - $r.s1) / $r.s1; Colored $c (PctChange $c) }
    $heldRows.Add(@((A (StockUrl $r.s) $r.s.name), (Mkr $r.v), (PctPlain ($r.v / [math]::Max([double]1, [double]$seVal) * 100)), $chg))
  }
  $buyRows = NewList; foreach ($t in $buys) { $buyRows.Add(@((A (StockUrl $t.s) $t.s.name), (Colored $t.d (Mkr $t.d -Sign)))) }
  $sellRows = NewList; foreach ($t in $sells) { $sellRows.Add(@((A (StockUrl $t.s) $t.s.name), (Colored $t.d (Mkr $t.d -Sign)))) }

  $benchT = BenchText $fi.bench
  $content = (PageHead '<a href="/fonder/">Fonder</a>' $fi.name @("Bevaka", "Jämför", "Dela", "+ Min portfölj") ((A (CoUrl $fi.co) $fi.co) + $(if ($benchT) { " · Jämförelseindex: " + (Esc $benchT) } else { "" }))) +
    '<dl class="figures">' + (Fig "Fondförmögenhet" (BigSek $fi.aum)) + (Fig "Förvaltningsavgift" $fee $(if ($fi.perf) { "+ prestationsbaserad avgift" } else { "" })) + (Fig "Aktiv risk" (PctPlain $fi.ar) "Avvikelse mot index, 24 mån") +
    (Fig "Standardavvikelse" (PctPlain $fi.sd) "24 månader") + (Fig "Svenska aktier" (BigSek $seVal)) + "</dl>" +
    '<p class="lead">' + (Esc $lead) + "</p>"
  if ($held.Count) {
    $content += (Block "Svenska innehav" (Table @("Aktie", "Innehav (mkr)", "Andel", "Förändring") $heldRows) "section-gap")
    if ($m.both) { $content += '<div class="grid-2 section-gap">' + (Block "Köpt $QL" (Table @("Aktie", "Netto (mkr)") $buyRows) "") + (Block "Sålt $QL" (Table @("Aktie", "Netto (mkr)") $sellRows) "") + "</div>" }
  } else {
    $content += '<p class="desc">Fonden har inga svenska aktier i sin senaste rapport till Finansinspektionen.</p>'
  }
  $content += Source ("/#/fond/" + [uri]::EscapeDataString($fi.id)) "Visa utländska innehav, avkastning och jämförelser"

  $stats = @(@("Fondförmögenhet", (BigSek $fi.aum), "#0f1a16"), @("Avgift", $fee, "#0f1a16"), @("Svenska aktier", (BigSek $seVal), "#0f1a16"))
  $svg = if ($top3.Count) { OgSvg $fi.name "$($fi.co) · $QL" $stats "Största svenska innehav" $null ($top3 -join " · ") }
         else { OgSvg $fi.name "$($fi.co) · $QL" $stats "Jämförelseindex" $null $(if ($benchT) { $benchT } else { "Saknas" }) }
  $img = Image "fond-$($fi.slug)" $svg

  Page "fond/$($fi.slug)/" ("fond/" + [uri]::EscapeDataString($fi.id)) (PageTitle $fi.name "innehav, avgift och affärer" "fond") `
    "Vad äger $($fi.name)? Se fondens svenska innehav, vilka aktier den köpt och sålt under $QL, avgift ($fee) och fondförmögenhet ($(BigSek $fi.aum))." $img $content -Crumbs @("Fonder", "fonder/", $fi.co, "fondbolag/$($companies[$fi.co].slug)/", $fi.name, "fond/$($fi.slug)/")
}
Write-Host "  $($infos.Count) fondsidor"

# Fondbolag
foreach ($c in $coList) {
  $cf = @($c.funds | Sort-Object { [double]$(if ($_.aum) { $_.aum } else { 0 }) } -Descending)
  $agg = @{}
  foreach ($fi in $cf) {
    if (-not $fi.m) { continue }
    foreach ($r in $fi.m.rows) {
      if (-not $r.s2) { continue }
      if (-not $agg.ContainsKey($r.s.isin)) { $agg[$r.s.isin] = [pscustomobject]@{ s = $r.s; v = 0.0; n = 0 } }
      $agg[$r.s.isin].v += $r.v; $agg[$r.s.isin].n++
    }
  }
  $topStocks = @($agg.Values | Sort-Object v -Descending | Select-Object -First 15)
  $fee = CoFee $c

  $lead = "$($c.name) förvaltar " + (Plural $cf.Count "svensk värdepappersfond" "svenska värdepappersfonder") + " med en sammanlagd fondförmögenhet på $(BigSek $c.aum)."
  if ($c.feeBase) { $lead += " Snittavgiften, viktad efter fondernas storlek, är $fee." }
  if ($topStocks.Count) { $lead += " Fondernas största svenska innehav är " + (JoinSv @($topStocks | Select-Object -First 3 | ForEach-Object { $_.s.name })) + "." }

  $fundRows = NewList
  foreach ($fi in $cf) { $fundRows.Add(@((A (FundUrl $fi.id) $fi.name), (BigSek $fi.aum), (FeeText $fi))) }
  $stockRows = NewList
  foreach ($t in $topStocks) { $stockRows.Add(@((A (StockUrl $t.s) $t.s.name), (Mkr $t.v), (Num0 $t.n))) }

  $content = (PageHead '<a href="/fonder/">Fonder</a> / <a href="/fondbolag/">Fondbolag</a>' $c.name @("Dela") ($QL + $(if ($qMeta.prevId) { " jämfört med " + (QLabel ([string]$qMeta.prevId)) } else { "" }) + ". Affärerna avser svenska aktier.")) +
    '<dl class="figures">' + (Fig "Fonder" (Num0 $cf.Count)) + (Fig "Fondförmögenhet" (BigSek $c.aum)) + (Fig "Snittavgift" $fee) + (Fig "Svenska aktier" (BigSek $c.se)) + "</dl>" +
    '<p class="lead">' + (Esc $lead) + "</p>" +
    (Block "Fonder" (Table @("Fond", "Förmögenhet", "Avgift") $fundRows) "section-gap")
  if ($stockRows.Count) { $content += Block "Största svenska innehav" (Table @("Aktie", "Innehav (mkr)", "Fonder") $stockRows) "section-gap" }
  $content += Source ("/#/fondbolag/" + [uri]::EscapeDataString($c.name)) "Visa bolagets köp och sälj"

  $stats = @(@("Fonder", (Num0 $cf.Count), "#0f1a16"), @("Fondförmögenhet", (BigSek $c.aum), "#0f1a16"), @("Snittavgift", $fee, "#0f1a16"))
  $svg = OgSvg $c.name "Fondbolag · $QL" $stats "Största fonder" $null (@($cf | Select-Object -First 3 | ForEach-Object { $_.name }) -join " · ")
  $img = Image "fondbolag-$($c.slug)" $svg

  Page "fondbolag/$($c.slug)/" ("fondbolag/" + [uri]::EscapeDataString($c.name)) (PageTitle $c.name "fonder, avgifter och innehav" "fondbolag") `
    "Alla $($cf.Count) fonder från $($c.name) med avgifter, fondförmögenhet och största innehav. Data från Finansinspektionen, $QL." $img $content -Crumbs @("Fondbolag", "fondbolag/", $c.name, "fondbolag/$($c.slug)/")
}
Write-Host "  $($coList.Count) fondbolagssidor"

# Standardbilden (startsidan och sidor utan egen bild)
$homeStats = @(@("Fonder", (Num0 $tFunds), "#0f1a16"), @("Svenska aktier", (Num0 $tHeld), "#0f1a16"), @("Nettoköp $QL", (BigSek $tNet -Sign), (FlowColor $tNet)))
$null = Image "fondinsyn" (OgSvg "Vad köper och säljer fonderna?" "Svenska fonders innehav, $QL" $homeStats "Öppen data från Finansinspektionen" $null "Innehav, köp och sälj, avgifter, blankning och uppköp")
$defaultImg = "og/fondinsyn.png"

# Översiktssidor med länkar till alla sidor
$rows = NewList
foreach ($s in @($pageStocks | Sort-Object val2 -Descending)) {
  $rows.Add(@((A (StockUrl $s) $s.name), (Num0 $s.f2), (Mkr $s.val2), $(if ($null -eq $s.netFlow) { "–" } else { Colored $s.flow (Mkr $s.flow -Sign) })))
}
Page "aktier/" "aktier" "Aktier som svenska fonder äger | Fondinsyn" "Alla $($pageStocks.Count) svenska aktier som fonderna äger, med antal fondägare, innehav och nettoköp under $QL." $defaultImg -Crumbs @("Aktier", "aktier/") (
  '<div class="page-head"><h1>Aktier som svenska fonder äger</h1><p class="meta">' + $QL + ", innehav den " + $asOf + "</p></div>" +
  '<p class="lead">Här är alla svenska aktier som ägs av minst en svensk värdepappersfond, sorterade efter hur mycket fonderna äger. Nettoköp är förändringen i antal aktier gånger kursen vid kvartalets slut.</p>' +
  (Table @("Aktie", "Fonder", "Innehav (mkr)", "Nettoköp (mkr)") $rows))

$rows = NewList
foreach ($fi in @($infos | Sort-Object { [double]$(if ($_.aum) { $_.aum } else { 0 }) } -Descending)) {
  $rows.Add(@((A (FundUrl $fi.id) $fi.name), (A (CoUrl $fi.co) $fi.co), (BigSek $fi.aum), (FeeText $fi)))
}
Page "fonder/" "fonder" "Alla svenska fonder – innehav och avgifter | Fondinsyn" "Alla $($infos.Count) svenska värdepappersfonder med fondbolag, fondförmögenhet och avgift. Se vad varje fond äger och har köpt och sålt." $defaultImg -Crumbs @("Fonder", "fonder/") (
  '<div class="page-head"><h1>Fonder</h1><p class="meta">' + $QL + ", innehav den " + $asOf + "</p></div>" +
  '<p class="lead">Alla svenska värdepappersfonder som rapporterar sina innehav till Finansinspektionen, sorterade efter fondförmögenhet.</p>' +
  (Table @("Fond", "Fondbolag", "Förmögenhet", "Avgift") $rows -Left 2))

$rows = NewList
foreach ($c in @($coList | Sort-Object aum -Descending)) { $rows.Add(@((A (CoUrl $c.name) $c.name), (Num0 $c.funds.Count), (BigSek $c.aum), (CoFee $c))) }
Page "fondbolag/" "fondbolag" "Fondbolag – fonder, avgifter och innehav | Fondinsyn" "Alla $($coList.Count) fondbolag med svenska värdepappersfonder, med antal fonder, fondförmögenhet och snittavgift." $defaultImg -Crumbs @("Fondbolag", "fondbolag/") (
  '<div class="page-head"><h1>Fondbolag</h1><p class="meta">' + $QL + "</p></div>" +
  '<p class="lead">Fondbolagen bakom de svenska värdepappersfonderna. Snittavgiften är viktad efter fondernas storlek.</p>' +
  (Table @("Fondbolag", "Fonder", "Förmögenhet", "Snittavgift") $rows))

# ---------- Kategorier och köpsviter (samma regler som i app.js) ----------

function Category($fi) {
  if ($fi.isIndex) { return "index" }
  if ($null -eq $fi.eq -or $fi.eq -lt 0.8 -or $fi.name -match $MIXED_RE) { return "other" }
  if ($fi.ar -eq 0) { return "other" } # 0,0 betyder i praktiken att uppgiften saknas
  if ($null -ne $fi.ar -and $fi.ar -lt $CLOSET_AR -and $null -ne $fi.feeMax -and $fi.feeMax -ge $CLOSET_FEE) { return "closet" }
  return "active"
}
function InfoObj($x) {
  return [pscustomobject]@{ id = [string]$x[0]; name = [string]$x[1]; co = [string]$x[2]; aum = (Num $x[4]); feeMin = (Num $x[5]); feeMax = (Num $x[6])
    ar = (Num $x[8]); sd = (Num $x[9]); eq = (Num $x[10]); isIndex = ([string]$x[1] -match $INDEX_RE) }
}
# Antal kvartal i rad med nettoköp (eller nettosälj) fram till kvartal $qi, som streak() i app.js
function Streak($isin, $qi) {
  if (-not $hist) { return $null }
  $e = $hist.stocks.$isin
  if (-not $e) { return $null }
  $byQ = @{}
  foreach ($r in $e[3]) { $byQ[[int]$r[0]] = $r }
  $first = if ($byQ[$qi]) { $byQ[$qi][3] } else { $null }
  if ($null -eq $first -or [math]::Abs($first) -lt 0.5) { return $null }
  $sign = if ($first -gt 0) { 1 } else { -1 }
  $n = 0; $sum = 0.0
  for ($k = $qi; $k -ge 0; $k--) {
    $v = if ($byQ[$k]) { $byQ[$k][3] } else { $null }
    if ($null -eq $v -or [math]::Abs($v) -lt 0.5 -or $(if ($v -gt 0) { 1 } else { -1 }) -ne $sign) { break }
    $n++; $sum += $v
  }
  return [pscustomobject]@{ n = $n; sign = $sign; sum = $sum }
}
function StreakList($stockList, $qi, $sign) {
  $out = @()
  foreach ($s in $stockList) {
    if ($s.val2 -lt 100e6 -or $s.isNew -or $s.isGone) { continue }
    $st = Streak $s.isin $qi
    if ($st -and $st.sign -eq $sign -and $st.n -ge 2) { $out += [pscustomobject]@{ s = $s; n = $st.n; sum = $st.sum } }
  }
  return @($out | Sort-Object @{ Expression = "n"; Descending = $true }, @{ Expression = { [math]::Abs($_.sum) }; Descending = $true })
}
function LcWord($s) { if ($s -ceq $s.ToUpperInvariant()) { return $s }; return $s.ToLowerInvariant() }
# Kvartalets rubrik, samma som quarterHeadline() i app.js
function QuarterHeadline($cont, $buys, $sells) {
  $by = @{}
  foreach ($s in $cont) { if ($s.sector -and $s.sector -ne "Övrigt") { $by[$s.sector] = [double]$by[$s.sector] + $s.flow } }
  $secs = @($by.Keys | Sort-Object { $by[$_] } -Descending)
  if (-not $secs.Count) { return "Fondernas affärer" }
  if ($by[$secs[0]] -gt 0) { return "Fonderna köpte " + (LcWord $secs[0]) + $(if ($buys.Count) { " och mest av allt " + $buys[0].name } else { "" }) }
  return "Fonderna sålde " + (LcWord $secs[-1]) + $(if ($sells.Count) { " och mest av allt " + $sells[0].name } else { "" })
}
$slugByIsin = @{}
foreach ($s in $pageStocks) { $slugByIsin[$s.isin] = $s.slug }
function IsinUrl($isin) { if ($slugByIsin.ContainsKey($isin)) { return "/aktie/$($slugByIsin[$isin])/" }; return "/#/aktie/$isin" }

# ---------- Ordlista ----------
# En sida per begrepp med förklaringen och, där det går, aktuella exempel ur datan. Sidorna behåller sitt
# innehåll när appen startar (data-keep), eftersom exemplen inte finns i appens ordlista.

$gl = $null
try { $gl = ReadJson "glossary.json" } catch { Write-Host "  ingen ordlista: $($_.Exception.Message)" }
$perf = $null
try { $perf = ReadJson "perf.json" } catch { }
$insider = $null
try { $insider = ReadJson "insider.json" } catch { }

$eqFunds = @($infos | Where-Object { (Category $_) -ne "other" })
$activeFunds = @($infos | Where-Object { $c = Category $_; ($c -eq "active" -or $c -eq "closet") -and $_.aum -ge 500e6 })
function FundTable($list, $heads, $cells) {
  $rows = NewList
  foreach ($fi in $list) { $rows.Add(@(@((A (FundUrl $fi.id) $fi.name)) + @(& $cells $fi))) }
  return Table $heads $rows
}
function TwoBlocks($t1, $h1, $t2, $h2) { return '<div class="grid-2 section-gap">' + (Block $t1 $h1 "") + (Block $t2 $h2 "") + "</div>" }
function AppLink($href, $text) { return '<p class="section-gap">' + (A $href $text) + "</p>" }

function TermExample($slug) {
  switch ($slug) {
    "nettokop" {
      $top = @($pageStocks | Where-Object { $null -ne $_.netFlow -and $_.price -and $_.flow -gt 0 } | Sort-Object flow -Descending | Select-Object -First 10)
      $rows = NewList; foreach ($s in $top) { $rows.Add(@((A (StockUrl $s) $s.name), (Colored $s.flow (Mkr $s.flow -Sign)), (Num0 $s.f2))) }
      return Block "Mest nettoköpta aktier $QL" (Table @("Aktie", "Nettoköp (mkr)", "Fonder") $rows) "section-gap"
    }
    "aktiv-risk" {
      $l = @($activeFunds | Where-Object { $_.ar -gt 0 })
      return TwoBlocks "Lägst aktiv risk" (FundTable @($l | Sort-Object ar | Select-Object -First 10) @("Aktiv fond", "Aktiv risk", "Avgift") { param($f) @((PctPlain $f.ar), (FeeText $f)) }) `
        "Högst aktiv risk" (FundTable @($l | Sort-Object ar -Descending | Select-Object -First 10) @("Aktiv fond", "Aktiv risk", "Avgift") { param($f) @((PctPlain $f.ar), (FeeText $f)) })
    }
    "indexnara" {
      $l = @($infos | Where-Object { (Category $_) -eq "closet" -and $_.aum -ge 100e6 } | Sort-Object aum -Descending)
      if (-not $l.Count) { return "" }
      $cost = 0.0; foreach ($f in $l) { $cost += $f.aum * $f.feeMax / 100 }
      return '<p class="section-gap">Just nu är ' + (Plural $l.Count "aktiefond" "aktiefonder") + " med minst 100 mkr indexnära enligt den här definitionen. Tillsammans tar de ut ungefär <b>" +
        (BigSek $cost) + " per år</b> i avgifter från sina sparare.</p>" +
        (Block "Indexnära fonder $QL" (FundTable $l @("Fond", "Aktiv risk", "Avgift", "Förmögenhet") { param($f) @((PctPlain $f.ar), (FeeText $f), (BigSek $f.aum)) }) "section-gap")
    }
    "indexfond" {
      $l = @($infos | Where-Object { $_.isIndex -and $_.aum } | Sort-Object aum -Descending | Select-Object -First 15)
      return Block "Största indexfonderna" (FundTable $l @("Fond", "Avgift", "Förmögenhet") { param($f) @((FeeText $f), (BigSek $f.aum)) }) "section-gap"
    }
    "avgift" {
      $l = @($eqFunds | Where-Object { $null -ne $_.feeMax -and $_.aum -ge 100e6 })
      return TwoBlocks "Lägst avgift bland aktiefonder" (FundTable @($l | Sort-Object feeMax | Select-Object -First 10) @("Fond", "Avgift", "Förmögenhet") { param($f) @((FeeText $f), (BigSek $f.aum)) }) `
        "Högst avgift bland aktiefonder" (FundTable @($l | Sort-Object feeMax -Descending | Select-Object -First 10) @("Fond", "Avgift", "Förmögenhet") { param($f) @((FeeText $f), (BigSek $f.aum)) })
    }
    "standardavvikelse" {
      $l = @($eqFunds | Where-Object { $_.sd -gt 0 -and $_.aum -ge 500e6 })
      return TwoBlocks "Minst svängningar" (FundTable @($l | Sort-Object sd | Select-Object -First 10) @("Aktiefond", "Standardavvikelse") { param($f) @((PctPlain $f.sd)) }) `
        "Störst svängningar" (FundTable @($l | Sort-Object sd -Descending | Select-Object -First 10) @("Aktiefond", "Standardavvikelse") { param($f) @((PctPlain $f.sd)) })
    }
    "fondformogenhet" {
      $l = @($infos | Where-Object { $_.aum } | Sort-Object aum -Descending | Select-Object -First 15)
      return Block "Största fonderna" (FundTable $l @("Fond", "Fondbolag", "Förmögenhet") { param($f) @((A (CoUrl $f.co) $f.co), (BigSek $f.aum)) }) "section-gap"
    }
    "kopsvit" {
      if ($hq -lt 0) { return "" }
      $rows = NewList
      foreach ($x in @(StreakList $pageStocks $hq 1 | Select-Object -First 10)) { $rows.Add(@((A (StockUrl $x.s) $x.s.name), (Num0 $x.n), (Colored $x.sum (Fmt $x.sum 0)))) }
      return Block "Längsta köpsviterna just nu" (Table @("Aktie", "Kvartal i rad", "Summa (mkr)") $rows) "section-gap"
    }
    "sektorrotation" {
      $by = @{}
      foreach ($s in $pageStocks) { if ($null -ne $s.netFlow -and $s.sector -ne "Övrigt") { $by[$s.sector] = [double]$by[$s.sector] + $s.netFlow } }
      $rows = NewList
      foreach ($k in @($by.Keys | Sort-Object { $by[$_] } -Descending)) { $rows.Add(@((Esc $k), (Colored $by[$k] (BigSek $by[$k] -Sign)))) }
      return Block "Fondernas nettoköp per sektor $QL" (Table @("Sektor", "Nettoköp") $rows) "section-gap"
    }
    "aktiv-andel" {
      $l = @($activeFunds | Where-Object { $profiles.ContainsKey($_.id) -and $null -ne $profiles[$_.id][0] })
      $cells = { param($f) @((Fmt ($profiles[$f.id][0] * 100) 0) + " %", (FeeText $f)) }
      return TwoBlocks "Högst aktiv andel" (FundTable @($l | Sort-Object { $profiles[$_.id][0] } -Descending | Select-Object -First 10) @("Aktiv fond", "Aktiv andel", "Avgift") $cells) `
        "Lägst aktiv andel" (FundTable @($l | Sort-Object { $profiles[$_.id][0] } | Select-Object -First 10) @("Aktiv fond", "Aktiv andel", "Avgift") $cells)
    }
    "koncentration" {
      $l = @($activeFunds | Where-Object { $profiles.ContainsKey($_.id) } | Sort-Object { $profiles[$_.id][1] } -Descending | Select-Object -First 10)
      return Block "Mest koncentrerade aktiva fonderna" (FundTable $l @("Fond", "Tio största", "Antal aktier") { param($f) @((Fmt ($profiles[$f.id][1] * 100) 0) + " %", (Num0 $profiles[$f.id][2])) }) "section-gap"
    }
    "avkastning" {
      if (-not $perf) { return "" }
      $l = @($infos | Where-Object { $p = $perf.funds.($_.id); $p -and $null -ne $p[3] } | Sort-Object { $perf.funds.($_.id)[3] } -Descending | Select-Object -First 10)
      return (Block "Högst avkastning, fem år" (FundTable $l @("Fond", "Per år (CAGR)", "Totalt, ca") { param($f) $r = [double]$perf.funds.($f.id)[3]; @((PctPlain $r), ((Fmt ((([math]::Pow(1 + $r / 100, 5)) - 1) * 100) 0) + " %")) }) "section-gap") +
        '<p class="desc">Avkastning efter avgifter enligt Pensionsmyndigheten, beräknad ' + (Esc $perf.calculated) + ". Historisk avkastning är ingen garanti för framtida avkastning.</p>"
    }
    "split" {
      $l = @($stocks | Where-Object { $_.split -and $_.f2 } | Sort-Object name)
      if (-not $l.Count) { return "" }
      $rows = NewList; foreach ($s in $l) { $rows.Add(@((A (StockUrl $s) $s.name), ("×" + (Fmt $s.split 1)))) }
      return Block "Splitjusterade aktier $QL" (Table @("Aktie", "Kvot") $rows) "section-gap"
    }
    "isin" {
      $rows = NewList
      foreach ($s in @($pageStocks | Sort-Object f2 -Descending | Select-Object -First 10)) { $rows.Add(@((A (StockUrl $s) $s.name), $s.isin)) }
      return Block "Exempel: de mest ägda aktierna" (Table @("Aktie", "ISIN") $rows) "section-gap"
    }
    "insynshandel" {
      if (-not $insider) { return AppLink "/#/insyn" "Se all insynshandel" }
      $net = @{}; $name = @{}
      foreach ($r in $insider.rows) {
        if ($null -eq $r[11]) { continue }
        $v = if ($r[7] -eq "Förvärv") { [double]$r[11] } elseif ($r[7] -eq "Avyttring") { - [double]$r[11] } else { 0 }
        $net[$r[3]] = [double]$net[$r[3]] + $v; $name[$r[3]] = $r[2]
      }
      $rows = NewList
      foreach ($k in @($net.Keys | Where-Object { $net[$_] -gt 0 } | Sort-Object { $net[$_] } -Descending | Select-Object -First 10)) {
        $link = if ($slugByIsin.ContainsKey($k)) { A (IsinUrl $k) $name[$k] } else { Esc $name[$k] }
        $rows.Add(@($link, (Colored $net[$k] (BigSek $net[$k] -Sign))))
      }
      return (Block "Mest köpt av insiders, $($insider.days) dagar" (Table @("Bolag", "Köp minus sälj") $rows) "section-gap") + (AppLink "/#/insyn" "Se all insynshandel")
    }
    "kvartalsrapport" { return "" } # länkarna till rapporterna läggs till efter att de byggts
    { $_ -in "blankning", "kort-position" } { return AppLink "/#/blankning" "Se vilka aktier som blankas och vilka som blankar dem" }
    { $_ -in "uppkopserbjudande", "budpremie" } { return AppLink "/#/uppkop" "Se alla uppköpserbjudanden och vilka fonder som ägde bolagen" }
    "overlapp" { return AppLink "/#/jamfor" "Jämför två fonder och se hur lika de är" }
  }
  return ""
}

$termPages = @()
if ($gl) {
  $terms = @($gl.terms | Sort-Object { $_[1] })
  foreach ($t in $terms) {
    $slug = [string]$t[0]; $name = [string]$t[1]; $text = [string]$t[2]
    $others = (@($terms | Where-Object { $_[0] -ne $slug } | ForEach-Object { A "/ordlista/$($_[0])/" $_[1] }) -join "")
    $content = '<div class="page-head"><div class="crumbs"><a href="/ordlista/">Ordlista</a> / ' + (Esc $name) + "</div><h1>" + (Esc $name) + "</h1></div>" +
      '<p class="lead">' + (Esc $text) + "</p>" + (TermExample $slug) +
      '<section class="block section-gap"><div class="block-head"><h2>Fler begrepp</h2></div><div class="glossary-index">' + $others + "</div></section>" +
      '<p class="desc section-gap">Data från Finansinspektionens fondinnehav, ' + $QL + ". Inte investeringsrådgivning.</p>"
    $desc = if ($text.Length -gt 155) { $text.Substring(0, 152).TrimEnd() + "…" } else { $text }
    $termPages += [pscustomobject]@{ slug = $slug; name = $name; text = $text; content = $content; desc = $desc }
  }
}

# ---------- Kvartalsrapporter ----------

function ReportSlug($qid) { return $qid.Substring(0, 4) + "-q" + $qid.Substring(5) }
$reportQs = @($index.quarters | ForEach-Object { [string]$_.id })
$reportList = @()
$enList = @()
for ($ri = 0; $ri -lt $reportQs.Count; $ri++) {
  $qid = $reportQs[$ri]
  $qd = if ($qid -eq $Q) { $cur } else { LoadQuarter $qid }
  $m = $qd.meta; $repQL = QLabel $qid; $repPL = QLabel ([string]$m.prevId)
  $cont = @($qd.stocks | Where-Object { $_.price -and $null -ne $_.netFlow })
  $buys = @($cont | Where-Object { $_.flow -gt 0 } | Sort-Object flow -Descending)
  $sells = @($cont | Where-Object { $_.flow -lt 0 } | Sort-Object flow)
  $news = @($cont | Where-Object { $_.nNew -gt 0 } | Sort-Object nNew -Descending)
  $net = $qd.tNet
  $by = @{}
  foreach ($s in $cont) { if ($s.sector -ne "Övrigt") { $by[$s.sector] = [double]$by[$s.sector] + $s.flow } }
  $sectors = @($by.Keys | Sort-Object { $by[$_] } -Descending)
  $topLinks = { param($list) JoinSv @($list | Select-Object -First 3 | ForEach-Object { (A (IsinUrl $_.isin) $_.name) + " (" + (BigSek $_.flow -Sign) + ")" }) }

  $headline = QuarterHeadline $cont $buys $sells
  $paras = @("Svenska fonder " + $(if ($net -ge 0) { "nettoköpte" } else { "nettosålde" }) + " svenska aktier för <b>" + (BigSek ([math]::Abs($net))) + "</b> under " + $repQL +
    ". Jämförelsen gäller " + (Num0 $qd.tFunds) + " fonder som rapporterade både " + $repPL + " och " + $repQL + ".")
  if ($buys.Count) { $paras += "Mest köpte fonderna " + (& $topLinks $buys) + "." }
  if ($sells.Count) { $paras += "Mest såldes " + (& $topLinks $sells) + "." }

  $rowsB = NewList; foreach ($s in @($buys | Select-Object -First 10)) { $rowsB.Add(@((A (IsinUrl $s.isin) $s.name), (Colored $s.flow (Mkr $s.flow -Sign)), (Num0 $s.f2))) }
  $rowsS = NewList; foreach ($s in @($sells | Select-Object -First 10)) { $rowsS.Add(@((A (IsinUrl $s.isin) $s.name), (Colored $s.flow (Mkr $s.flow -Sign)), (Num0 $s.f2))) }
  $content = '<article class="report"><div class="page-head"><div class="crumbs"><a href="/rapport/">Kvartalsrapporter</a> / ' + $repQL + " jämfört med " + $repPL + "</div>" +
    "<h1>" + (Esc $headline) + "</h1></div>" + '<div class="prose">' + (($paras | ForEach-Object { "<p>$_</p>" }) -join "") + "</div>" +
    '<div class="grid-2 section-gap">' + (Block "Kvartalets största köp" (Table @("Aktie", "Nettoköp (mkr)", "Fonder") $rowsB) "") +
    (Block "Kvartalets största sälj" (Table @("Aktie", "Nettoköp (mkr)", "Fonder") $rowsS) "") + "</div>"
  if ($sectors.Count) {
    $rows = NewList; foreach ($k in $sectors) { $rows.Add(@((Esc $k), (Colored $by[$k] (BigSek $by[$k] -Sign)))) }
    $content += Block "Sektorer" (Table @("Sektor", "Nettoköp") $rows) "section-gap"
  }
  $qiR = if ($hist) { [array]::IndexOf([string[]]@($hist.quarters), $qid) } else { -1 }
  if ($qiR -ge 0) {
    $bs = @(StreakList $qd.stocks $qiR 1); $ss = @(StreakList $qd.stocks $qiR -1)
    if ($bs.Count -or $ss.Count) {
      $p = ""
      if ($bs.Count) { $p += (A (IsinUrl $bs[0].s.isin) $bs[0].s.name) + " har nettoköpts <b>" + $bs[0].n + " kvartal i rad</b>" + $(if ($bs.Count -gt 1) { ", och " + (Esc $bs[1].s.name) + " " + $bs[1].n + " kvartal i rad" } else { "" }) + ". " }
      if ($ss.Count) { $p += (A (IsinUrl $ss[0].s.isin) $ss[0].s.name) + " har nettosålts " + $ss[0].n + " kvartal i rad." }
      $content += Block "Trender" "<p>$p</p>" "section-gap"
    }
  }
  if ($news.Count) {
    $content += Block "Nya favoriter" ("<p><b>" + $news[0].nNew + " fonder</b> köpte in sig i " + (A (IsinUrl $news[0].isin) $news[0].name) + " för första gången" +
      $(if ($news.Count -gt 1) { ", och " + $news[1].nNew + " i " + (Esc $news[1].name) } else { "" }) + ".</p>") "section-gap"
  }
  $closet = @($qd.raw.fundInfo | ForEach-Object { InfoObj $_ } | Where-Object { $null -ne $_.ar -and $null -ne $_.feeMax -and $_.aum -ge 100e6 -and (Category $_) -eq "closet" })
  if ($closet.Count) {
    $cost = 0.0; foreach ($f in $closet) { $cost += $f.aum * $f.feeMax / 100 }
    $content += Block "Avgifter" ("<p>" + $closet.Count + " aktiefonder har låg aktiv risk men tar ut minst " + (Fmt $CLOSET_FEE 1) + " % i avgift. Tillsammans tar de ut ungefär <b>" +
      (BigSek $cost) + ' per år</b> av sina sparare. <a href="/ordlista/indexnara/">Vad betyder indexnära?</a></p>') "section-gap"
  }
  $nav = @()
  if (Test-Path (Join-Path $DataDir "$qid-world.json")) { $nav += A "/rapport/$(ReportSlug $qid)/utland/" ("Globala aktier " + $repQL) }
  if ($ri + 1 -lt $reportQs.Count) { $nav += A "/rapport/$(ReportSlug $reportQs[$ri + 1])/" ("← " + (QLabel $reportQs[$ri + 1])) }
  if ($ri -gt 0) { $nav += A "/rapport/$(ReportSlug $reportQs[$ri - 1])/" ((QLabel $reportQs[$ri - 1]) + " →") }
  $content += '<p class="desc section-gap">' + ($nav -join " · ") + " · Källa: Finansinspektionens fondinnehav per kvartal.</p></article>"

  $top3 = @($buys | Select-Object -First 3 | ForEach-Object { $_.name })
  $desc = "Svenska fonder " + $(if ($net -ge 0) { "nettoköpte" } else { "nettosålde" }) + " svenska aktier för " + (BigSek ([math]::Abs($net))) + " under $repQL." +
    $(if ($top3.Count) { " Mest köpte de " + (JoinSv $top3) + "." } else { "" }) +
    $(if ($sells.Count) { " Mest sålde de " + (JoinSv @($sells | Select-Object -First 3 | ForEach-Object { $_.name })) + "." } else { "" })
  $stats = @(@("Fonder", (Num0 $qd.tFunds), "#0f1a16"), @("Nettoköp", (BigSek $net -Sign), (FlowColor $net)), @("Största köp", $(if ($buys.Count) { BigSek $buys[0].flow -Sign } else { "–" }), "#1757a6"))
  $rs = ReportSlug $qid
  $img = Image "rapport-$rs" (ReportOgSvg "Kvartalsrapport $repQL" $headline "Nettoköp svenska aktier" $net @($buys | Select-Object -First 5 | ForEach-Object { ,@($_.name, $_.flow) }))
  $article = '{"@context":"https://schema.org","@type":"Article","headline":' + (J "Fondernas köp och sälj $repQL") + ',"description":' + (J $desc) +
    ',"datePublished":' + (J ([string]$m.built)) + ',"dateModified":' + (J ([string]$m.built)) + ',"inLanguage":"sv-SE","image":' + (J "$BaseUrl/$img") +
    ',"author":{"@type":"Organization","name":"Fondinsyn","url":' + (J "$BaseUrl/") + '},"publisher":{"@type":"Organization","name":"Fondinsyn","url":' + (J "$BaseUrl/") + "}}"
  Page "rapport/$rs/" "rapport/$qid" "Fondernas köp och sälj $repQL – kvartalsrapport | Fondinsyn" $desc $img $content -Crumbs @("Kvartalsrapporter", "rapport/", $repQL, "rapport/$rs/") -Ld $article -Alt "en/report/$rs/"
  # Samma kvartal på engelska (/en/report/<kvartal>/): kortare, för utländska läsare och delning
  $enHead = if ($sectors.Count -and $by[$sectors[0]] -gt 0) { "Swedish funds bought " + (LcWord (EnSector $sectors[0])) + $(if ($buys.Count) { ", led by " + $buys[0].name } else { "" }) }
            elseif ($sectors.Count) { "Swedish funds sold " + (LcWord (EnSector $sectors[-1])) + $(if ($sells.Count) { ", led by " + $sells[0].name } else { "" }) }
            else { "What Swedish funds traded in $repQL" }
  $enTop = { param($list) EnJoin @($list | Select-Object -First 3 | ForEach-Object { (A (IsinUrl $_.isin) $_.name) + " (" + (EnSek $_.flow -Sign) + ")" }) }
  $enParas = @("Swedish mutual funds were <b>net " + $(if ($net -ge 0) { "buyers" } else { "sellers" }) + "</b> of Swedish equities in $repQL, at <b>" + (EnSek ([math]::Abs($net))) +
    "</b>. The figures cover " + (EnNum $qd.tFunds 0) + " funds that reported holdings for both $repPL and $repQL.")
  if ($buys.Count) { $enParas += "The most bought stocks were " + (& $enTop $buys) + "." }
  if ($sells.Count) { $enParas += "The most sold were " + (& $enTop $sells) + "." }
  $enRowsB = NewList; foreach ($s in @($buys | Select-Object -First 10)) { $enRowsB.Add(@((A (IsinUrl $s.isin) $s.name), (Colored $s.flow (EnMkr $s.flow)), (EnNum $s.f2 0))) }
  $enRowsS = NewList; foreach ($s in @($sells | Select-Object -First 10)) { $enRowsS.Add(@((A (IsinUrl $s.isin) $s.name), (Colored $s.flow (EnMkr $s.flow)), (EnNum $s.f2 0))) }
  $en = '<article class="report" lang="en"><div class="page-head"><div class="crumbs"><a href="/en/">Reports in English</a> / ' + $repQL + " vs " + $repPL + "</div>" +
    "<h1>" + (Esc $enHead) + "</h1></div>" + '<div class="prose">' + (($enParas | ForEach-Object { "<p>$_</p>" }) -join "") + "</div>" +
    '<div class="grid-2 section-gap">' + (Block "Most bought" (Table @("Stock", "Net buying (SEK m)", "Funds") $enRowsB) "") +
    (Block "Most sold" (Table @("Stock", "Net buying (SEK m)", "Funds") $enRowsS) "") + "</div>"
  if ($sectors.Count) {
    $rows = NewList; foreach ($k in $sectors) { $rows.Add(@((Esc (EnSector $k)), (Colored $by[$k] (EnSek $by[$k] -Sign)))) }
    $en += Block "Sectors" (Table @("Sector", "Net buying") $rows) "section-gap"
  }
  if ($qiR -ge 0) {
    $bsE = @(StreakList $qd.stocks $qiR 1); $ssE = @(StreakList $qd.stocks $qiR -1)
    if ($bsE.Count -or $ssE.Count) {
      $p = ""
      if ($bsE.Count) { $p += "Funds have been net buyers of " + (A (IsinUrl $bsE[0].s.isin) $bsE[0].s.name) + " for <b>" + $bsE[0].n + " quarters in a row</b>. " }
      if ($ssE.Count) { $p += "They have been net sellers of " + (A (IsinUrl $ssE[0].s.isin) $ssE[0].s.name) + " for " + $ssE[0].n + " quarters in a row." }
      $en += Block "Trends" "<p>$p</p>" "section-gap"
    }
  }
  if ($news.Count) {
    $en += Block "New favourites" ("<p><b>" + $news[0].nNew + " funds</b> bought " + (A (IsinUrl $news[0].isin) $news[0].name) + " for the first time" +
      $(if ($news.Count -gt 1) { ", and " + $news[1].nNew + " bought " + (Esc $news[1].name) } else { "" }) + ".</p>") "section-gap"
  }
  $enNav = @((A "/rapport/$rs/" "Full report in Swedish"))
  if ($ri + 1 -lt $reportQs.Count) { $enNav += A "/en/report/$(ReportSlug $reportQs[$ri + 1])/" ("← " + (QLabel $reportQs[$ri + 1])) }
  if ($ri -gt 0) { $enNav += A "/en/report/$(ReportSlug $reportQs[$ri - 1])/" ((QLabel $reportQs[$ri - 1]) + " →") }
  $en += '<p class="desc section-gap">Net buying is the change in the number of shares held by funds that reported both quarters, valued at the share price at the end of the quarter. Not investment advice.</p>' +
    '<p class="desc">' + ($enNav -join " · ") + " · Source: quarterly fund holdings reported to Finansinspektionen, the Swedish financial supervisory authority.</p></article>"
  $enDesc = "Swedish funds were net " + $(if ($net -ge 0) { "buyers" } else { "sellers" }) + " of Swedish stocks for " + (EnSek ([math]::Abs($net))) + " in $repQL." +
    $(if ($top3.Count) { " Most bought: " + (EnJoin $top3) + "." } else { "" })
  $enArticle = '{"@context":"https://schema.org","@type":"Article","headline":' + (J $enHead) + ',"description":' + (J $enDesc) +
    ',"datePublished":' + (J ([string]$m.built)) + ',"dateModified":' + (J ([string]$m.built)) + ',"inLanguage":"en","image":' + (J "$BaseUrl/$img") +
    ',"author":{"@type":"Organization","name":"Fondinsyn","url":' + (J "$BaseUrl/") + '},"publisher":{"@type":"Organization","name":"Fondinsyn","url":' + (J "$BaseUrl/") + "}}"
  Page "en/report/$rs/" "en/report/$qid" "What Swedish funds bought and sold in $repQL | Fondinsyn" $enDesc $img $en -Crumbs @("Reports in English", "en/", $repQL, "en/report/$rs/") -Ld $enArticle -Keep -Lang "en" -Alt "rapport/$rs/"
  $enList += [pscustomobject]@{ label = $repQL; slug = $rs; headline = $enHead }
  $reportList += [pscustomobject]@{ q = $qid; label = $repQL; slug = $rs; headline = $headline; desc = $desc }
}

# ---------- Kvartalsrapporter för utländska aktier (/rapport/<kvartal>/utland/) ----------

$COUNTRY = @{ US = "USA"; GB = "Storbritannien"; DE = "Tyskland"; FR = "Frankrike"; DK = "Danmark"; NO = "Norge"; FI = "Finland"; NL = "Nederländerna"
  CH = "Schweiz"; JP = "Japan"; CN = "Kina"; TW = "Taiwan"; KR = "Sydkorea"; IN = "Indien"; CA = "Kanada"; IE = "Irland"; ES = "Spanien"; IT = "Italien"
  BE = "Belgien"; LU = "Luxemburg"; AU = "Australien"; HK = "Hongkong"; BR = "Brasilien"; MX = "Mexiko"; ZA = "Sydafrika"; SG = "Singapore"; IL = "Israel"
  AT = "Österrike"; PT = "Portugal"; PL = "Polen"; IS = "Island"; EE = "Estland"; LT = "Litauen"; LV = "Lettland"; ID = "Indonesien"; TH = "Thailand"
  MY = "Malaysia"; PH = "Filippinerna"; VN = "Vietnam"; SA = "Saudiarabien"; AE = "Förenade Arabemiraten"; TR = "Turkiet"; GR = "Grekland"; CL = "Chile"
  NZ = "Nya Zeeland"; JE = "Jersey"; BM = "Bermuda"; KY = "Caymanöarna"; CZ = "Tjeckien"; HU = "Ungern"; QA = "Qatar"; KW = "Kuwait"; PE = "Peru"
  CO = "Colombia"; AR = "Argentina"; GG = "Guernsey"; CY = "Cypern"; MT = "Malta"; FO = "Färöarna"; IM = "Isle of Man"; VG = "Brittiska Jungfruöarna"
  PA = "Panama"; UY = "Uruguay"; CW = "Curaçao"; MU = "Mauritius"; EG = "Egypten"; RO = "Rumänien"; HR = "Kroatien"; SI = "Slovenien"; GI = "Gibraltar" }
function CountryName($c) { if ($c -and $COUNTRY.ContainsKey($c)) { return $COUNTRY[$c] }; if ($c) { return $c }; return "Okänt" }

$worldReports = @{}
for ($ri = 0; $ri -lt $reportQs.Count; $ri++) {
  $qid = $reportQs[$ri]
  if (-not (Test-Path (Join-Path $DataDir "$qid-world.json"))) { continue }
  $wq = LoadQuarter $qid "-world" -Light
  $repQL = QLabel $qid; $repPL = QLabel ([string]$index.quarters[$ri].prevId); $rs = ReportSlug $qid
  $cont = @($wq.stocks | Where-Object { $_.price -and $null -ne $_.netFlow })
  $buys = @($cont | Where-Object { $_.flow -gt 0 } | Sort-Object flow -Descending)
  $sells = @($cont | Where-Object { $_.flow -lt 0 } | Sort-Object flow)
  $news = @($cont | Where-Object { $_.nNew -gt 0 } | Sort-Object nNew -Descending)
  $net = $wq.tNet
  $bySec = @{}; $byCountry = @{}
  foreach ($s in $cont) {
    if ($s.sector -ne "Övrigt") { $bySec[$s.sector] = [double]$bySec[$s.sector] + $s.flow }
    $byCountry[(CountryName $s.country)] = [double]$byCountry[(CountryName $s.country)] + $s.flow
  }
  $sectors = @($bySec.Keys | Sort-Object { $bySec[$_] } -Descending)
  $countries = @($byCountry.Keys | Sort-Object { $byCountry[$_] } -Descending)
  $wLink = { param($s) (A "/#/aktie/$($s.isin)" $s.name) + " (" + (BigSek $s.flow -Sign) + ")" }

  $headline = QuarterHeadline $cont $buys $sells
  $paras = @("Svenska fonder " + $(if ($net -ge 0) { "nettoköpte" } else { "nettosålde" }) + " globala aktier för <b>" + (BigSek ([math]::Abs($net))) + "</b> under " + $repQL +
    ". Jämförelsen gäller " + (Num0 $wq.tFunds) + " fonder som rapporterade både " + $repPL + " och " + $repQL + ".")
  if ($buys.Count) { $paras += "Mest köpte fonderna " + (JoinSv @($buys | Select-Object -First 3 | ForEach-Object { & $wLink $_ })) + "." }
  if ($sells.Count) { $paras += "Mest såldes " + (JoinSv @($sells | Select-Object -First 3 | ForEach-Object { & $wLink $_ })) + "." }
  $cPos = @($countries | Where-Object { $byCountry[$_] -gt 0 } | Select-Object -First 3)
  if ($cPos.Count) { $paras += "Mest pengar gick till aktier från " + (JoinSv @($cPos | ForEach-Object { (Esc $_) + " (" + (BigSek $byCountry[$_] -Sign) + ")" })) + "." }

  $tradeRows = { param($list) $rows = NewList; foreach ($s in @($list | Select-Object -First 10)) { $rows.Add(@((A "/#/aktie/$($s.isin)" $s.name), (Esc (CountryName $s.country)), (Colored $s.flow (Mkr $s.flow -Sign)))) }; , $rows }
  $content = '<article class="report"><div class="page-head"><div class="crumbs"><a href="/rapport/">Kvartalsrapporter</a> / ' + $repQL + " · globala aktier</div>" +
    "<h1>" + (Esc $headline) + "</h1></div>" + '<div class="prose">' + (($paras | ForEach-Object { "<p>$_</p>" }) -join "") + "</div>" +
    '<div class="grid-2 section-gap">' + (Block "Kvartalets största köp" (Table @("Aktie", "Land", "Nettoköp (mkr)") (& $tradeRows $buys) -Left 2) "") +
    (Block "Kvartalets största sälj" (Table @("Aktie", "Land", "Nettoköp (mkr)") (& $tradeRows $sells) -Left 2) "") + "</div>"
  $rows = NewList; foreach ($k in @($countries | Select-Object -First 15)) { $rows.Add(@((Esc $k), (Colored $byCountry[$k] (BigSek $byCountry[$k] -Sign)))) }
  $content += Block "Länder" (Table @("Land", "Nettoköp") $rows) "section-gap"
  if ($sectors.Count) {
    $rows = NewList; foreach ($k in $sectors) { $rows.Add(@((Esc $k), (Colored $bySec[$k] (BigSek $bySec[$k] -Sign)))) }
    $content += Block "Sektorer" (Table @("Sektor", "Nettoköp") $rows) "section-gap"
  }
  if ($news.Count) {
    $content += Block "Nya favoriter" ("<p><b>" + $news[0].nNew + " fonder</b> köpte in sig i " + (A "/#/aktie/$($news[0].isin)" $news[0].name) + " för första gången" +
      $(if ($news.Count -gt 1) { ", och " + $news[1].nNew + " i " + (Esc $news[1].name) } else { "" }) + ".</p>") "section-gap"
  }
  $nav = @((A "/rapport/$rs/" "Svenska aktier $repQL"))
  if ($ri + 1 -lt $reportQs.Count) { $nav += A "/rapport/$(ReportSlug $reportQs[$ri + 1])/utland/" ("← " + (QLabel $reportQs[$ri + 1])) }
  if ($ri -gt 0) { $nav += A "/rapport/$(ReportSlug $reportQs[$ri - 1])/utland/" ((QLabel $reportQs[$ri - 1]) + " →") }
  $content += '<p class="desc section-gap">' + ($nav -join " · ") + " · Källa: Finansinspektionens fondinnehav per kvartal.</p></article>"

  $top3 = @($buys | Select-Object -First 3 | ForEach-Object { $_.name })
  $desc = "Svenska fonder " + $(if ($net -ge 0) { "nettoköpte" } else { "nettosålde" }) + " globala aktier för " + (BigSek ([math]::Abs($net))) + " under $repQL." +
    $(if ($top3.Count) { " Mest köpte de " + (JoinSv $top3) + "." } else { "" }) +
    $(if ($cPos.Count) { " Mest pengar gick till aktier från " + (JoinSv $cPos) + "." } else { "" })
  $stats = @(@("Fonder", (Num0 $wq.tFunds), "#0f1a16"), @("Nettoköp", (BigSek $net -Sign), (FlowColor $net)), @("Största köp", $(if ($buys.Count) { BigSek $buys[0].flow -Sign } else { "–" }), "#1757a6"))
  $img = Image "rapport-$rs-utland" (ReportOgSvg "Kvartalsrapport $repQL · globala aktier" $headline "Nettoköp globala aktier" $net @($buys | Select-Object -First 5 | ForEach-Object { ,@($_.name, $_.flow) }))
  $article = '{"@context":"https://schema.org","@type":"Article","headline":' + (J "Fondernas köp och sälj av globala aktier $repQL") + ',"description":' + (J $desc) +
    ',"datePublished":' + (J ([string]$qMeta.built)) + ',"dateModified":' + (J ([string]$qMeta.built)) + ',"inLanguage":"sv-SE","image":' + (J "$BaseUrl/$img") +
    ',"author":{"@type":"Organization","name":"Fondinsyn","url":' + (J "$BaseUrl/") + '},"publisher":{"@type":"Organization","name":"Fondinsyn","url":' + (J "$BaseUrl/") + "}}"
  Page "rapport/$rs/utland/" "rapport/$qid/utland" "Globala aktier $repQL – vad fonderna köpte och sålde | Fondinsyn" $desc $img $content `
    -Crumbs @("Kvartalsrapporter", "rapport/", "$repQL globala aktier", "rapport/$rs/utland/") -Ld $article
  $worldReports[$qid] = $headline
}
Write-Host "  $($worldReports.Count) rapporter för globala aktier"

$rows = NewList
foreach ($r in $reportList) {
  $w = if ($worldReports.ContainsKey($r.q)) { A "/rapport/$($r.slug)/utland/" "Rapporten" } else { "–" }
  $rows.Add(@((A "/rapport/$($r.slug)/" $r.headline), (Esc $r.label), $w))
}
Page "rapport/" "rapport" "Kvartalsrapporter – vad fonderna köpte och sålde | Fondinsyn" "Varje kvartal: vilka svenska aktier fonderna köpte och sålde mest, sektorerna de flyttade pengar till och de längsta köpsviterna." $defaultImg -Crumbs @("Kvartalsrapporter", "rapport/") -Keep (
  '<div class="page-head"><h1>Kvartalsrapporter</h1><p class="meta lead">En sammanfattning per kvartal av vad svenska fonder köpte och sålde, både svenska och globala aktier. Byggd på innehaven som fondbolagen rapporterar till Finansinspektionen.</p></div>' +
  '<div class="section-gap full-names">' + (Table @("Svenska aktier", "Kvartal", "Globala aktier") $rows) + "</div>")
$rows = NewList
foreach ($r in $enList) { $rows.Add(@((A "/en/report/$($r.slug)/" $r.headline), (Esc $r.label))) }
Page "en/" "en" "Fondinsyn in English – what Swedish funds buy and sell" "Quarterly reports in English on what Swedish mutual funds bought and sold, based on the holdings funds report to Finansinspektionen." $defaultImg -Crumbs @("Reports in English", "en/") -Keep -Lang "en" (
  '<div lang="en"><div class="page-head"><h1>Reports in English</h1><p class="meta lead">Every quarter, Swedish mutual funds report their full holdings to Finansinspektionen, the Swedish financial supervisory authority. Fondinsyn compares them with the previous quarter to show what the funds bought and sold. These are short English summaries; the full reports, stock pages and fund pages are in Swedish.</p></div>' +
  '<div class="section-gap full-names">' + (Table @("Report", "Quarter") $rows) + "</div></div>")
Write-Host "  $($reportList.Count) kvartalsrapporter"

# ---------- Sektorsidor (/sektor/<sektor>/): vad fonderna köper och äger inom varje bransch ----------

$secOrder = @{}
foreach ($s in $pageStocks) { if ($s.sector -ne "Övrigt") { $secOrder[$s.sector] = 1 } }
# Nettoköp per sektor och kvartal ur historiken, samma regel som appen: nya och avvecklade innehav räknas inte
$secHist = @{}
if ($hist) {
  foreach ($p in $hist.stocks.PSObject.Properties) {
    if (-not $p.Name.StartsWith("SE")) { continue }
    $e = $p.Value; $sn = [string]$e[1]
    if (-not $sn -or $sn -eq "Övrigt") { continue }
    if (-not $secHist.ContainsKey($sn)) { $secHist[$sn] = @{} }
    $byQh = @{}; foreach ($r in $e[3]) { $byQh[[int]$r[0]] = $r }
    foreach ($r in $e[3]) {
      $prevR = $byQh[[int]$r[0] - 1]
      if (-not $prevR -or -not ($prevR[1] -gt 0) -or -not ($r[1] -gt 0) -or $null -eq $r[3]) { continue }
      $secHist[$sn][[int]$r[0]] = [double]$secHist[$sn][[int]$r[0]] + [double]$r[3]
    }
  }
}
$secList = NewList
foreach ($sn in @($secOrder.Keys | Sort-Object)) {
  $inSec = @($pageStocks | Where-Object { $_.sector -eq $sn })
  $contS = @($inSec | Where-Object { $_.price -and $null -ne $_.netFlow })
  $flowS = 0.0; foreach ($s in $contS) { $flowS += $s.flow }
  $valS = 0.0; foreach ($s in $inSec) { $valS += $s.val2 }
  $fundIds = @{}; foreach ($s in $inSec) { foreach ($h in $s.holders) { $fundIds[$h.f.id] = 1 } }
  $secList.Add([pscustomobject]@{ name = $sn; slug = (Slug $sn); stocks = $inSec; cont = $contS; flow = $flowS; val = $valS; nFunds = $fundIds.Count })
}
$secTotalVal = 0.0; foreach ($x in $secList) { $secTotalVal += $x.val }

function SectorNav($skip) {
  return '<p class="desc section-gap">Fler sektorer: ' + ((@($secList | Where-Object { $_.name -ne $skip }) | ForEach-Object { A "/sektor/$($_.slug)/" $_.name }) -join " · ") + "</p>"
}

foreach ($x in $secList) {
  $sn = $x.name
  $buysS = @($x.cont | Where-Object { $_.flow -gt 0 } | Sort-Object flow -Descending)
  $sellsS = @($x.cont | Where-Object { $_.flow -lt 0 } | Sort-Object flow)
  $bigS = @($x.stocks | Sort-Object val2 -Descending)
  $newS = @($x.cont | Where-Object { $_.nNew -gt 0 } | Sort-Object nNew -Descending)
  $share = if ($secTotalVal) { $x.val / $secTotalVal * 100 } else { 0 }
  $lc = LcWord $sn

  $paras = @("Svenska fonder äger aktier inom $lc för <b>" + (BigSek $x.val) + "</b>, fördelat på " + (Plural $x.stocks.Count "bolag" "bolag") + " och " + (Num0 $x.nFunds) + " fonder. Det är " +
    (Fmt $share 1) + " % av fondernas svenska aktier.")
  $paras += "Under $QL " + $(if ($x.flow -ge 0) { "nettoköpte" } else { "nettosålde" }) + " fonderna aktier inom $lc för <b>" + (BigSek ([math]::Abs($x.flow))) + "</b>." +
    $(if ($buysS.Count) { " Mest köptes " + (JoinSv @($buysS | Select-Object -First 3 | ForEach-Object { (A (StockUrl $_) $_.name) + " (" + (BigSek $_.flow -Sign) + ")" })) + "." } else { "" }) +
    $(if ($sellsS.Count) { " Mest såldes " + (JoinSv @($sellsS | Select-Object -First 2 | ForEach-Object { (A (StockUrl $_) $_.name) + " (" + (BigSek $_.flow -Sign) + ")" })) + "." } else { "" })
  if ($newS.Count) { $paras += "Flest nya ägare fick " + (A (StockUrl $newS[0]) $newS[0].name) + ": " + (Plural $newS[0].nNew "fond" "fonder") + " köpte in sig för första gången." }

  # Nettoköp per kvartal, de senaste åtta kvartalen
  $barsS = @(); $histHtml = ""
  if ($hist -and $hq -ge 1 -and $secHist.ContainsKey($sn)) {
    $qs = @(); for ($k = [math]::Max(1, $hq - 7); $k -le $hq; $k++) { $qs += $k }
    $maxH = [math]::Max(1.0, [math]::Abs($x.flow / 1e6)); foreach ($k in $qs) { if ($k -ne $hq) { $maxH = [math]::Max($maxH, [math]::Abs([double]$secHist[$sn][$k])) } }
    $li = ""
    foreach ($k in $qs) {
      # Senaste kvartalet tas ur samma uträkning som texten, så att stapeln och texten visar samma tal
      $v = if ($k -eq $hq) { $x.flow / 1e6 } else { [double]$secHist[$sn][$k] }; $barsS += $v
      $w = [math]::Abs($v) / $maxH * 50
      $li += '<li><span class="db-label">' + (QLabel ([string]$hist.quarters[$k])) + '</span><span class="db-track"><i class="' + $(if ($v -ge 0) { "pos" } else { "neg" }) + '" style="width:' +
        $w.ToString("0.0", [System.Globalization.CultureInfo]::InvariantCulture) + "%;" + $(if ($v -ge 0) { "left:50%" } else { "right:50%" }) + '"></i></span><span class="db-val ' + (SignClass $v) + '">' + (BigSek ($v * 1e6) -Sign) + "</span></li>"
    }
    $histHtml = Block "Nettoköp per kvartal" ('<ul class="divbars">' + $li + "</ul>") "section-gap"
  }

  $rowsB = NewList; foreach ($s in @($buysS | Select-Object -First 10)) { $rowsB.Add(@((A (StockUrl $s) $s.name), (Colored $s.flow (Mkr $s.flow -Sign)), (Num0 $s.f2))) }
  $rowsS = NewList; foreach ($s in @($sellsS | Select-Object -First 10)) { $rowsS.Add(@((A (StockUrl $s) $s.name), (Colored $s.flow (Mkr $s.flow -Sign)), (Num0 $s.f2))) }
  $rowsH = NewList; foreach ($s in @($bigS | Select-Object -First 20)) { $rowsH.Add(@((A (StockUrl $s) $s.name), (Mkr $s.val2), (Num0 $s.f2), $(if ($null -ne $s.netFlow) { Colored $s.flow (Mkr $s.flow -Sign) } else { "–" }))) }

  $content = '<div class="page-head"><div class="crumbs"><a href="/sektor/">Sektorer</a> / ' + (Esc $sn) + "</div><h1>Vad köper fonderna inom " + (Esc $lc) + "?</h1></div>" +
    '<div class="prose">' + (($paras | ForEach-Object { "<p>$_</p>" }) -join "") + "</div>" +
    '<div class="grid-2 section-gap">' + (Block "Mest köpta $QL" (Table @("Aktie", "Nettoköp (mkr)", "Fonder") $rowsB) "") +
    (Block "Mest sålda $QL" (Table @("Aktie", "Nettoköp (mkr)", "Fonder") $rowsS) "") + "</div>" +
    $histHtml +
    (Block "Fondernas största innehav inom $lc" (Table @("Aktie", "Innehav (mkr)", "Fonder", "Nettoköp $QL (mkr)") $rowsH) "section-gap") +
    (SectorNav $sn) + (Source "/#/aktier" "Alla aktier")

  $desc = "Svenska fonder " + $(if ($x.flow -ge 0) { "nettoköpte" } else { "nettosålde" }) + " aktier inom $lc för " + (BigSek ([math]::Abs($x.flow))) + " under $QL." +
    $(if ($buysS.Count) { " Mest köpte de " + (JoinSv @($buysS | Select-Object -First 3 | ForEach-Object { $_.name })) + "." } else { "" }) +
    " Se fondernas största innehav, köp och sälj inom $lc."
  $statsS = @(@("Bolag", (Num0 $x.stocks.Count), "#0f1a16"), @("Innehav", (BigSek $x.val), "#0f1a16"), @("Nettoköp $QL", (BigSek $x.flow -Sign), (FlowColor $x.flow)))
  $img = if ($barsS.Count) { Image "sektor-$($x.slug)" (OgSvg $sn "Svenska fonders köp och sälj · $QL" $statsS "Fondernas nettoköp per kvartal, senaste $($barsS.Count) kvartalen" $barsS $null) } else { $defaultImg }
  Page "sektor/$($x.slug)/" "sektor/$($x.slug)" "Vad köper fonderna inom ${lc}? $QL | Fondinsyn" $desc $img $content -Crumbs @("Sektorer", "sektor/", $sn, "sektor/$($x.slug)/") -Keep
}

$rows = NewList
foreach ($x in @($secList | Sort-Object flow -Descending)) {
  $topB = @($x.cont | Where-Object { $_.flow -gt 0 } | Sort-Object flow -Descending | Select-Object -First 1)
  $rows.Add(@((A "/sektor/$($x.slug)/" $x.name).Replace("Kommunikationstj", "Kommunikations&shy;tj"), (Colored $x.flow (Mkr $x.flow -Sign)), (Fmt ($x.val / 1e9) 1), $(if ($topB.Count) { A (StockUrl $topB[0]) $topB[0].name } else { "–" })))
}
Page "sektor/" "sektor" "Sektorer – vad köper fonderna i varje bransch? | Fondinsyn" "Svenska fonders köp, sälj och innehav per sektor ${QL}: industri, finans, fastigheter, hälsovård, IT och fler." $defaultImg -Crumbs @("Sektorer", "sektor/") -Keep (
  '<div class="page-head"><h1>Sektorer</h1><p class="meta lead">Vad svenska fonder köpte och sålde inom varje bransch under ' + $QL + ', och hur mycket de äger. Sektorn är den som fonderna själva anger (GICS).</p></div>' +
  '<div class="section-gap">' + (Table @("Sektor", "Nettoköp $QL (mkr)", "Innehav (mdkr)", "Mest köpt") $rows) + "</div>" + (Source "/#/oversikt" "Sektorrotation över tid"))
Write-Host "  $($secList.Count) sektorsidor"

# Ordlistans sidor (efter rapporterna, så att begreppet kvartalsrapport kan länka till dem)
foreach ($tp in $termPages) {
  $extra = ""
  if ($tp.slug -eq "kvartalsrapport" -and $reportList.Count) {
    $extra = Block "Fondinsyns kvartalsrapporter" ("<ul>" + (($reportList | ForEach-Object { "<li>" + (A "/rapport/$($_.slug)/" $_.label) + " – " + (Esc $_.headline) + "</li>" }) -join "") + "</ul>") "section-gap"
  }
  $content = $tp.content.Replace('<section class="block section-gap"><div class="block-head"><h2>Fler begrepp', $extra + '<section class="block section-gap"><div class="block-head"><h2>Fler begrepp')
  $term = '{"@context":"https://schema.org","@type":"DefinedTerm","name":' + (J $tp.name) + ',"description":' + (J $tp.text) + ',"inDefinedTermSet":' + (J "$BaseUrl/ordlista/") + "}"
  Page "ordlista/$($tp.slug)/" "ordlista/$($tp.slug)" "$($tp.name) – vad betyder det? | Fondinsyn" $tp.desc $defaultImg $content -Crumbs @("Ordlista", "ordlista/", $tp.name, "ordlista/$($tp.slug)/") -Ld $term -Keep
}
if ($gl) {
  $faq = (@($gl.faq | ForEach-Object { "<details><summary>" + (Esc $_[0]) + "</summary><p>" + (Esc $_[1]) + "</p></details>" }) -join "")
  $list = (@($termPages | ForEach-Object { '<div class="g-item"><dt>' + (A "/ordlista/$($_.slug)/" $_.name) + "</dt><dd>" + (Esc $_.text) + "</dd></div>" }) -join "")
  Page "ordlista/" "ordlista" "Ordlista och vanliga frågor om fonder | Fondinsyn" "Vad betyder aktiv andel, indexnära, nettoköp och blankning? Förklaringar av begreppen på Fondinsyn och svar på vanliga frågor om fonddatan." $defaultImg -Crumbs @("Ordlista", "ordlista/") (
    '<div class="page-head"><h1>Vanliga frågor och ordlista</h1><p class="meta lead">Svar på vanliga frågor och förklaringar av begreppen på Fondinsyn.</p></div>' +
    '<section class="block"><div class="block-head"><h2>Vanliga frågor</h2></div><div class="faq">' + $faq + '</div></section>' +
    '<section class="block section-gap"><div class="block-head"><h2>Ordlista</h2><span class="note">' + $termPages.Count + ' begrepp</span></div><dl class="glossary">' + $list + "</dl></section>")
  Write-Host "  $($termPages.Count) sidor i ordlistan"
}

# ---------- Räntor: /rantor/ och en sida per större emittent ----------
$ratesLight = if (Test-Path (Join-Path $DataDir "$Q-rates.json")) { ReadJson "$Q-rates.json" } else { $null }
if ($ratesLight -and $issLatest) {
  $RateCat = [ordered]@{ bostad = "Bostadsobligationer"; stat = "Svenska staten"; kommun = "Kommuner och regioner"; bank = "Banker"; fastighet = "Fastighetsbolag"; foretag = "Övriga företag"; utland = "Utländska stater och utvecklingsbanker" }
  $rIss = @($ratesLight.issuers | ForEach-Object { [pscustomobject]@{ key = [string]$_[0]; name = (IssuerName ([string]$_[1])); cat = [string]$_[2]; v1 = [double]$_[5]; v2 = [double]$_[6]; flow = [double]$_[7]; f1 = [int]$_[9]; f2 = [int]$_[10]; n = [int]$_[11] } })
  $rTot = [double]$ratesLight.totals[1]; $rFlow = [double]$ratesLight.totals[2]
  $issPages = @($rIss | Where-Object { $_.v2 -ge 300e6 } | Sort-Object v2 -Descending)
  $issUrl = @{}; foreach ($i in $issPages) { $issUrl[$i.key] = "/emittent/$($i.key)/" }
  function IssuerUrl($key) { if ($issUrl.ContainsKey($key)) { return $issUrl[$key] }; return "/#/emittent/" + [uri]::EscapeDataString($key) }

  # En sida per emittent med minst 300 mkr i fondernas innehav
  foreach ($i in $issPages) {
    $e = $issLatest[$i.key]
    if (-not $e) { continue }
    $holders = @($e.f.GetEnumerator() | Where-Object { $_.Value.v2 -gt 0 } | Sort-Object { $_.Value.v2 } -Descending)
    $hRows = foreach ($h in ($holders | Select-Object -First 15)) {
      $fi = $infoById[$h.Key]
      $nm = if ($fi) { A (FundUrl $h.Key) $fi.name } else { Esc $h.Key }
      ,@($nm, (Mkr $h.Value.v2), $(if ($null -eq $h.Value.flow) { "–" } else { Colored $h.Value.flow (Mkr $h.Value.flow -Sign) }))
    }
    $bRows = foreach ($b in (@($e.b.GetEnumerator() | Where-Object { $_.Value.v2 -gt 0 } | Sort-Object { $_.Value.v2 } -Descending) | Select-Object -First 15)) {
      ,@((Esc $b.Value.name), (Mkr $b.Value.v2), (Num0 $b.Value.n))
    }
    $top = @($holders | Select-Object -First 3 | ForEach-Object { $fi = $infoById[$_.Key]; if ($fi) { $fi.name } })
    $catName = $RateCat[$i.cat]
    $lead = "Svenska fonder äger obligationer och certifikat från $($i.name) för $(BigSek $i.v2) ($asOf), fördelat på $(Plural $i.f2 'fond' 'fonder')."
    if ([math]::Abs($i.flow) -ge 1e6) { $lead += $(if ($i.flow -gt 0) { " Under $QL nettoköpte fonderna för $(BigSek $i.flow)." } else { " Under $QL nettosålde fonderna för $(BigSek (-$i.flow))." }) }
    if ($top.Count) { $lead += " Största ägare är " + (JoinSv $top) + "." }
    $content = (PageHead (A $IssUp[0] $IssUp[1]) $i.name @() (Esc $catName)) +
      '<p class="lead">' + (Esc $lead) + "</p>" +
      '<dl class="figures">' + (Fig "Fondernas innehav" (BigSek $i.v2)) + (Fig "Nettoköp $QL" (Colored $i.flow (BigSek $i.flow -Sign))) + (Fig "Fonder som äger" (Num0 $i.f2)) + (Fig "Värdepapper" (Num0 $i.n)) + "</dl>" +
      '<div class="grid-2 section-gap">' + (Block "Fonder som äger" (Table @("Fond", "Innehav (mkr)", "Nettoköp (mkr)") @($hRows)) "") + (Block "Värdepapper" (Table @("Värdepapper", "Innehav (mkr)", "Fonder") @($bRows)) "") + "</div>" +
      (Source ("/#/emittent/" + [uri]::EscapeDataString($i.key)) "Se alla fonder och värdepapper")
    $stats = @(@("Fondernas innehav", (BigSek $i.v2), "#0f1a16"), @("Nettoköp $QL", (BigSek $i.flow -Sign), (FlowColor $i.flow)), @("Fonder som äger", (Num0 $i.f2), "#0f1a16"))
    $img = Image "emittent-$($i.key)" (OgSvg $i.name "$catName · obligationer som svenska fonder äger" $stats "Största ägare" $null (($top | Select-Object -First 3) -join " · "))
    Page "emittent/$($i.key)/" "emittent/$($i.key)" (PageTitle $i.name "obligationer som fonderna äger" "obligationer") `
      "$($i.name): svenska fonder äger obligationer för $(BigSek $i.v2) ($asOf). Se vilka fonder som äger, köper och säljer bolagets obligationer och certifikat." `
      $img $content -Crumbs @($IssUp[2], $IssUp[3], $i.name, "emittent/$($i.key)/")
  }

  # Översikten /rantor/ (är sidan avstängd leder adressen till startsidan, se RedirectPage längre ner)
  if (-not $MakroOff) {
  $catRows = foreach ($c in $RateCat.Keys) {
    $row = @($ratesLight.cats | Where-Object { $_[0] -eq $c })[0]
    if (-not $row -or [double]$row[2] -le 0) { continue }
    ,@((Esc $RateCat[$c]), (BigSek ([double]$row[2])), (Colored ([double]$row[3]) (BigSek ([double]$row[3]) -Sign)), (PctPlain ([double]$row[2] / $rTot * 100)))
  }
  $flowRows = { param($list) foreach ($i in $list) { ,@((A (IssuerUrl $i.key) $i.name), (Colored $i.flow (Mkr $i.flow -Sign)), (Mkr $i.v2)) } }
  $rBuys = @($rIss | Where-Object { $_.flow -gt 0 } | Sort-Object flow -Descending | Select-Object -First 10)
  $rSells = @($rIss | Where-Object { $_.flow -lt 0 } | Sort-Object flow | Select-Object -First 10)
  $topIss = @($rIss | Sort-Object v2 -Descending | Select-Object -First 25)
  $content = '<div class="page-head"><h1>Makro</h1><p class="meta lead">Marknadsräntorna, inflationen, kronan och statens lån, och vilka räntepapper svenska fonder äger, köper och säljer.</p></div>' +
    '<dl class="figures">' + (Fig "Fondernas räntepapper" (BigSek $rTot)) + (Fig "Nettoköp $QL" (Colored $rFlow (BigSek $rFlow -Sign))) + (Fig "Emittenter" (Num0 @($rIss | Where-Object { $_.v2 -gt 0 }).Count)) + "</dl>" +
    (Block "Vad fonderna äger, $QL" (Table @("Emittent", "Innehav", "Nettoköp", "Andel") @($catRows)) "section-gap") +
    '<div class="grid-2 section-gap">' + (Block "Köpte mest" (Table @("Emittent", "Netto (mkr)", "Innehav (mkr)") @(& $flowRows $rBuys)) "") + (Block "Sålde mest" (Table @("Emittent", "Netto (mkr)", "Innehav (mkr)") @(& $flowRows $rSells)) "") + "</div>" +
    (Block "Största emittenterna" (Table @("Emittent", "Netto (mkr)", "Innehav (mkr)") @(& $flowRows $topIss)) "section-gap") +
    (Source "/#/rantor" "Se marknadsräntor och alla emittenter")
  $stats = @(@("Fondernas räntepapper", (BigSek $rTot), "#0f1a16"), @("Nettoköp $QL", (BigSek $rFlow -Sign), (FlowColor $rFlow)), @("Emittenter", (Num0 @($rIss | Where-Object { $_.v2 -gt 0 }).Count), "#0f1a16"))
  $img = Image "rantor" (OgSvg "Makro" "Räntorna, inflationen, kronan och fondernas räntepapper" $stats "Mest köpta emittenter" $null ((@($rBuys | Select-Object -First 3 | ForEach-Object { $_.name })) -join " · "))
  Page "rantor/" "rantor" "Makro: räntorna, inflationen och kronan | Fondinsyn" "Styrräntan och marknadsräntorna, inflationen, kronan och statens lån, och vilka obligationer svenska fonder äger, köper och säljer." `
    $img $content -Crumbs @("Makro", "rantor/")
  }
  Write-Host "  räntesidor: $(if ($MakroOff) { 'Makro är avstängd, ' } else { '/rantor/ och ' })$($issPages.Count) emittenter"
}
# ---------- Öppen data: CSV-filer och sidan /oppen-data/ ----------
# CSV med semikolon och decimalkomma så att filerna öppnas rätt i svenska Excel.

function CsvCell($v) {
  if ($null -eq $v) { return "" }
  if ($v -is [double] -or $v -is [single] -or $v -is [decimal] -or $v -is [int] -or $v -is [long]) { return ([double]$v).ToString("0.####", $Inv).Replace(".", ",") }
  $s = [string]$v
  if ($s -match '[;"\r\n]') { return '"' + $s.Replace('"', '""') + '"' }
  return $s
}
function SaveCsv($rel, $heads, $rows) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append(($heads -join ";") + "`r`n")
  foreach ($r in $rows) {
    $cells = New-Object string[] $r.Count
    for ($i = 0; $i -lt $r.Count; $i++) { $cells[$i] = CsvCell $r[$i] }
    [void]$sb.Append([string]::Join(";", $cells) + "`r`n")
  }
  $path = Join-Path $Site $rel
  $dir = Split-Path $path -Parent
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  [System.IO.File]::WriteAllText($path, $sb.ToString(), (New-Object System.Text.UTF8Encoding $true))
  return [pscustomobject]@{ rel = $rel; rows = $rows.Count; kb = [math]::Round((Get-Item $path).Length / 1024) }
}

$csvRows = NewList
foreach ($s in @($pageStocks | Sort-Object val2 -Descending)) {
  $csvRows.Add(@($s.isin, $s.name, $s.sector, $s.f2, [math]::Round($s.val2), $(if ($null -ne $s.netFlow) { [math]::Round($s.flow) } else { $null }),
    $(if ($null -ne $s.chg) { [math]::Round($s.chg * 100, 2) } else { $null }), $s.nNew, $s.nExit))
}
$fileStocks = SaveCsv "data/csv/aktier-$Q.csv" @("ISIN", "Aktie", "Sektor", "Fonder som äger", "Fondernas innehav (kr)", "Nettoköp (kr)", "Förändring antal aktier (%)", "Nya fonder", "Avvecklat") $csvRows

$csvRows = NewList
foreach ($fi in @($infos | Sort-Object { [double]$(if ($_.aum) { $_.aum } else { 0 }) } -Descending)) {
  $p = if ($profiles.ContainsKey($fi.id)) { $profiles[$fi.id] } else { $null }
  $csvRows.Add(@($fi.id, $fi.name, $fi.co, $(if ($fi.aum) { [math]::Round($fi.aum) } else { $null }), $fi.feeMin, $fi.feeMax, $fi.ar, $fi.sd,
    $(if ($fi.m) { [math]::Round($fi.m.val) } else { 0 }), $(if ($p -and $null -ne $p[0]) { [math]::Round($p[0] * 100, 1) } else { $null }),
    $(if ($p) { [math]::Round($p[1] * 100, 1) } else { $null }), $(if ($p) { $p[2] } else { $null })))
}
$fileFunds = SaveCsv "data/csv/fonder-$Q.csv" @("FI-nummer", "Fond", "Fondbolag", "Fondförmögenhet (kr)", "Lägsta avgift (%)", "Högsta avgift (%)", "Aktiv risk (%)", "Standardavvikelse (%)", "Svenska aktier (kr)", "Aktiv andel (%)", "Tio största (%)", "Antal aktier") $csvRows

$csvRows = NewList
foreach ($f in $funds) {
  foreach ($r in $f.rows) {
    if (-not $r.s1 -and -not $r.s2) { continue }
    $csvRows.Add(@($f.id, $f.name, $f.co, $r.s.isin, $r.s.name, $r.s2, $(if ($f.both) { $r.s1 } else { $null }), [math]::Round($r.v), $(if ($f.both) { [math]::Round($r.d) } else { $null })))
  }
}
$fileHold = SaveCsv "data/csv/innehav-$Q.csv" @("FI-nummer", "Fond", "Fondbolag", "ISIN", "Aktie", "Antal aktier", "Antal förra kvartalet", "Värde (kr)", "Förändring (kr)") $csvRows

$prevQL = QLabel ([string]$qMeta.prevId)
$srcRows = NewList
$srcRows.Add(@("Fondernas innehav", (A "https://www.fi.se/sv/vara-register/fondinnehav/fondinnehav-per-kvartal/" "Finansinspektionen, fondinnehav per kvartal"), "Varje kvartal, ungefär tolv veckor efter kvartalsslut", "$QL (innehav $asOf)"))
$srcRows.Add(@("Avgifter och risk", "Samma kvartalsrapporter till FI", "Varje kvartal", $QL))
$srcRows.Add(@("Räntepapper och fondandelar", "Samma kvartalsrapporter till FI", "Varje kvartal", $QL))
if (-not $MakroOff) { $srcRows.Add(@("Marknadsräntor", (A "https://www.riksbank.se/sv/statistik/rantor-och-valutakurser/" "Riksbanken"), "Varje bankdag", "Hämtas tre gånger om dagen")) }
$srcRows.Add(@("Blankning", (A "https://www.fi.se/sv/vara-register/fis-marknadsregister/blankning/register/" "Finansinspektionen, blankningsregistret"), "Varje dag", "Hämtas tre gånger om dagen"))
$srcRows.Add(@("Insynshandel", (A "https://marknadssok.fi.se/publiceringsklient" "Finansinspektionen, insynsregistret"), "Varje dag, arkiv sedan 2019", "Hämtas tre gånger om dagen"))
$srcRows.Add(@("Uppköpserbjudanden", (A "https://www.fi.se/sv/vara-register/fis-marknadsregister/prospekt/register/" "Finansinspektionen, prospektregistret"), "Varje dag", "Hämtas tre gånger om dagen"))
$srcRows.Add(@("Avkastning", (A "https://www.pensionsmyndigheten.se/" "Pensionsmyndighetens fonddata"), "Varje vecka", "Fonder på premiepensionens fondtorg"))

$dlRows = NewList
foreach ($x in @(@($fileStocks, "Aktier: fondägare, innehav och nettoköp"), @($fileFunds, "Fonder: avgift, risk, aktiv andel och storlek"), @($fileHold, "Alla fonders svenska aktieinnehav, rad för rad"))) {
  $dlRows.Add(@((A "/$($x[0].rel)" (Split-Path $x[0].rel -Leaf)), (Esc $x[1]), (Num0 $x[0].rows), ((Num0 $x[0].kb) + " kB")))
}
$apiRows = NewList
foreach ($x in @(@("data/index.json", "Vilka kvartal som finns"), @("data/$Q.json", "Svenska aktier, fondernas innehav och nyckeltal för alla fonder"),
    @("data/$Q-world.json", "Globala aktier och innehav"), @("data/history-se.json", "Ägande och nettoköp per svensk aktie sedan 2018"),
    @("data/profiles.json", "Aktiv andel, tio största och antal aktier per fond"), @("data/shorts.json", "Blankning per bolag och innehavare"),
    @("data/insider.json", "Insynshandel i aktier, senaste 90 dagarna"), @("data/offers.json", "Uppköpserbjudanden och budpremier"), @("data/perf.json", "Avkastning per fond"),
    @("data/$Q-rates.json", "Räntepapper: emittenter, kategorier, löptider och nyckeltal per fond"), @("data/rates-market.json", "Marknadsräntor från Riksbanken, en notering per vecka"))) {
  if ($MakroOff -and $x[0] -eq "data/rates-market.json") { continue }
  $apiRows.Add(@(('<code>/' + $x[0] + '</code>'), (Esc $x[1])))
}
# ---------- Inbäddning, RSS-flöden och öppet dataset ----------

# Nettoköp av insiders per bolag, de senaste 90 dagarna
$insNet = @{}
$insCloseNet = @{}  # den del av nettot som närstående (familj eller bolag) stod för
if ($insider) {
  foreach ($r in $insider.rows) {
    $k = [string]$r[3]
    if (-not $k -or $null -eq $r[11]) { continue }
    $v = if ($r[7] -eq "Förvärv") { [double]$r[11] } elseif ($r[7] -eq "Avyttring") { -[double]$r[11] } else { 0.0 }
    if ($v -eq 0) { continue }
    $insNet[$k] = [double]$insNet[$k] + $v
    if ($r[6]) { $insCloseNet[$k] = [double]$insCloseNet[$k] + $v }
  }
}
$shareCount = @{}
try { if (Test-Path (Join-Path $DataDir "shares.json")) { foreach ($pr in (ReadJson "shares.json").shares.PSObject.Properties) { $shareCount[$pr.Name] = [double]$pr.Value[0] } } } catch { }
$shortPct = @{}
try { foreach ($a in (ReadJson "shorts.json").aggregate) { if ($a[1]) { $shortPct[[string]$a[1]] = [double]$a[2] } } } catch { }

# 1. data/embed.json: nyckeltal per svensk aktie för den inbäddningsbara rutan (site/embed.html)
#    [namn, slug, fonder, nettoköp kr, förändring antal aktier, ägarandel, insiders netto 90 d kr, blankning %, varav närstående kr]
$embParts = foreach ($s in $pageStocks) {
  $own = if ($shareCount[$s.isin]) { ([math]::Min([double]1, [double]$s.h2 / $shareCount[$s.isin])).ToString("0.####", $Inv) } else { "null" }
  $fl = if ($null -ne $s.netFlow -and $s.price) { [math]::Round([double]$s.flow).ToString($Inv) } else { "null" }
  $ch = if ($null -ne $s.chg) { ([double]$s.chg).ToString("0.####", $Inv) } else { "null" }
  $iv = if ($insNet.ContainsKey($s.isin)) { [math]::Round($insNet[$s.isin]).ToString($Inv) } else { "null" }
  $sp = if ($shortPct.ContainsKey($s.isin)) { $shortPct[$s.isin].ToString("0.##", $Inv) } else { "null" }
  $ic = if ($insCloseNet.ContainsKey($s.isin)) { [math]::Round($insCloseNet[$s.isin]).ToString($Inv) } else { "0" }
  (J $s.isin) + ":[" + (J $s.name) + "," + (J $s.slug) + "," + $s.f2 + "," + $fl + "," + $ch + "," + $own + "," + $iv + "," + $sp + "," + $ic + "]"
}
Save "data/embed.json" ('{"q":' + (J $Q) + ',"ql":' + (J $QL) + ',"built":' + (J (Get-Date -Format "yyyy-MM-dd")) + ',"stocks":{' + (@($embParts) -join ",") + "}}")
Write-Host "  inbäddning: $(@($embParts).Count) aktier"

# 2. RSS-flöden: kvartalsrapporter, större insynshandel och insynshandel per aktie
function XmlEsc($t) { return ([string]$t).Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace('"', "&quot;") }
function RssDate($d) { try { return ([datetime]::ParseExact([string]$d, "yyyy-MM-dd", $Inv)).ToString("ddd, dd MMM yyyy 07:00:00 '+0000'", $Inv) } catch { return "" } }
# $items: lista med @{ title; link; desc; date; guid }
function SaveRss($rel, $title, $link, $desc, $items) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('<?xml version="1.0" encoding="UTF-8"?>' + "`n" + '<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom"><channel>')
  [void]$sb.Append("<title>" + (XmlEsc $title) + "</title><link>" + (XmlEsc ($BaseUrl + $link)) + "</link><description>" + (XmlEsc $desc) + "</description><language>sv-se</language>")
  [void]$sb.Append('<atom:link href="' + (XmlEsc "$BaseUrl/$rel") + '" rel="self" type="application/rss+xml"/>')
  foreach ($it in $items) {
    [void]$sb.Append("<item><title>" + (XmlEsc $it.title) + "</title><link>" + (XmlEsc ($BaseUrl + $it.link)) + "</link><description>" + (XmlEsc $it.desc) + "</description>")
    [void]$sb.Append('<guid isPermaLink="false">' + (XmlEsc $it.guid) + "</guid><pubDate>" + (RssDate $it.date) + "</pubDate></item>")
  }
  [void]$sb.Append("</channel></rss>")
  Save $rel $sb.ToString()
}
$qEndOf = @{ "1" = "03-31"; "2" = "06-30"; "3" = "09-30"; "4" = "12-31" }
$repItems = foreach ($r in $reportList) {
  @{ title = "Kvartalsrapport $($r.label): $($r.headline)"; link = "/rapport/$($r.slug)/"; desc = $r.desc
     date = ([string]$r.q).Substring(0, 4) + "-" + $qEndOf[([string]$r.q).Substring(5)]; guid = "rapport-$($r.q)" }
}
SaveRss "rss/rapporter.xml" "Fondinsyn – kvartalsrapporter" "/rapport/" "Vad svenska fonder köpte och sålde, varje kvartal." @($repItems)

$slugOf = @{}; foreach ($s in $pageStocks) { $slugOf[$s.isin] = $s.slug }
function InsItem($r) {
  $kind = if ($r[7] -eq "Förvärv") { "köpte" } elseif ($r[7] -eq "Avyttring") { "sålde" } else { [string]$r[7] }
  $who = ([string]$r[4] -replace '\s+', ' ').Trim()
  # Närstående (familj eller bolag som personen kontrollerar eller företräder) gjorde affären, inte personen själv
  if ($r[6]) { $who = "Närstående till $who" }
  $amt = if ($null -ne $r[11]) { BigSek ([double]$r[11]) } else { "–" }
  $link = if ($slugOf.ContainsKey([string]$r[3])) { "/aktie/" + $slugOf[[string]$r[3]] + "/" } else { "/#/insyn" }
  return @{ title = "$($r[2]): $who $kind för $amt"; link = $link
    desc = "$who ($(([string]$r[5]) -replace '\s+', ' ')) $kind aktier i $($r[2]) för $amt. Affärsdag $($r[0]), publicerad $($r[1]). Källa: Finansinspektionens insynsregister."
    date = [string]$r[1]; guid = "insyn-" + [string]$r[3] + "-" + $who + "-" + [string]$r[0] + "-" + [string]$r[8] }
}
if ($insider) {
  $big = @($insider.rows | Where-Object { $null -ne $_[11] -and [double]$_[11] -ge 500000 -and ($_[7] -eq "Förvärv" -or $_[7] -eq "Avyttring") } | Sort-Object { [string]$_[1] } -Descending | Select-Object -First 100)
  SaveRss "rss/insyn.xml" "Fondinsyn – insynshandel" "/#/insyn" "Insiders köp och sälj för minst 500 000 kr i svenska bolag, från Finansinspektionens insynsregister." @($big | ForEach-Object { InsItem $_ })
  $rssByIsin = @{}
  foreach ($r in $insider.rows) { $k = [string]$r[3]; if ($slugOf.ContainsKey($k)) { if (-not $rssByIsin.ContainsKey($k)) { $rssByIsin[$k] = New-Object System.Collections.Generic.List[object] }; $rssByIsin[$k].Add($r) } }
  foreach ($k in $rssByIsin.Keys) {
    $rows = @($rssByIsin[$k] | Sort-Object { [string]$_[1] } -Descending | Select-Object -First 50)
    $nm = [string]$rows[0][2]
    SaveRss "rss/insyn/$($slugOf[$k]).xml" "Fondinsyn – insynshandel i $nm" "/aktie/$($slugOf[$k])/" "Insiders köp och sälj i $nm, från Finansinspektionens insynsregister." @($rows | ForEach-Object { InsItem $_ })
  }
  Write-Host "  rss: rapporter, insyn och $($rssByIsin.Count) aktier"
}

# 3. Öppet dataset (data/dataset/): hela historiken per aktie och kvartal, fondsparandet per månad och en beskrivning.
#    Standard-CSV (komma, punkt som decimaltecken, UTF-8) så att den fungerar i Python, R och på Kaggle.
function CsvField($v) { if ($null -eq $v) { return "" }; $t = [string]$v; if ($t -match '[",\n]') { return '"' + $t.Replace('"', '""') + '"' }; return $t }
$dsDir = Join-Path $Site "data/dataset"
New-Item -ItemType Directory -Force $dsDir | Out-Null
$dsLines = New-Object System.Collections.Generic.List[string]
$dsLines.Add("market,isin,name,sector,country,quarter,funds,holdings_msek,net_buy_msek,net_buy_active_msek,price_return")
$dsRows = 0
foreach ($part in @("se", "world")) {
  $hh = $null; try { $hh = ReadJson "history-$part.json" } catch { }
  if (-not $hh) { continue }
  $dsQuarters = @($hh.quarters)
  foreach ($pr in $hh.stocks.PSObject.Properties) {
    $v = $pr.Value
    # Textfälten citeras vid behov en gång per aktie. Tal skrivs med punkt (PowerShell använder invariant format vid +).
    $pre = $part + "," + $pr.Name + "," + (CsvField $v[0]) + "," + (CsvField $v[1]) + "," + (CsvField $v[2]) + ","
    foreach ($r in $v[3]) {
      $ret = if ($r.Count -gt 5) { $r[5] } else { $null }
      $dsLines.Add($pre + $dsQuarters[[int]$r[0]] + "," + $r[1] + "," + $r[2] + "," + $r[3] + "," + $r[4] + "," + $ret)
      $dsRows++
    }
  }
}
[System.IO.File]::WriteAllText((Join-Path $dsDir "stock_quarters.csv"), ($dsLines -join "`n") + "`n", (New-Object System.Text.UTF8Encoding $false))
$flLines = New-Object System.Collections.Generic.List[string]
$flLines.Add("month,group,category,net_flow_msek,assets_msek")
try {
  $fd = ReadJson "flows.json"
  $fm = @($fd.months)
  foreach ($grp in @(@("fund_type", $fd.types), @("equity_focus", $fd.focus))) {
    foreach ($pr in $grp[1].PSObject.Properties) {
      $vals = @($pr.Value)
      for ($i = 0; $i -lt $fm.Count; $i++) { if ($null -ne $vals[$i]) { $flLines.Add(((@($fm[$i], $grp[0], $pr.Name, $vals[$i][0], $vals[$i][1]) | ForEach-Object { CsvField $_ }) -join ",")) } }
    }
  }
} catch { }
[System.IO.File]::WriteAllText((Join-Path $dsDir "fund_flows_monthly.csv"), ($flLines -join "`n") + "`n", (New-Object System.Text.UTF8Encoding $false))
$firstQ = if ($hist) { [string]$hist.quarters[0] } else { $Q }
$readme = @"
# Fondinsyn dataset – Swedish mutual fund holdings and flows

What Swedish mutual funds own, buy and sell, quarter by quarter since $firstQ, built from the holdings every Swedish fund
company reports to Finansinspektionen (the Swedish FSA). Maintained by Fondinsyn ($BaseUrl) and updated automatically.
Latest quarter: $QL. Generated $(Get-Date -Format "yyyy-MM-dd").

## Files

**stock_quarters.csv** – one row per stock and quarter ($dsRows rows).

| Column | Description |
|---|---|
| market | se = Swedish stocks, world = foreign stocks (foreign stocks with smaller fund holdings are left out) |
| isin, name, sector, country | Stock identity. Sector is GICS as reported by the funds |
| quarter | Quarter, e.g. 2026Q2 (holdings at quarter end) |
| funds | Number of Swedish funds that own the stock |
| holdings_msek | Total value of the funds' holdings, million SEK |
| net_buy_msek | Net buying during the quarter: change in shares x quarter-end price, summed over funds that reported both quarters, split adjusted |
| net_buy_active_msek | Same, excluding index funds |
| price_return | Price change since the previous quarter (median of the funds' reported prices, split adjusted, excluding dividends). Empty when unreliable, e.g. at a change of share class |

Net buying is empty for share classes that appear or disappear (listings, ISIN changes at splits, takeovers).

**fund_flows_monthly.csv** – savers' net flows into Swedish funds per month from the Swedish Investment Fund Association
(Fondbolagens förening), by fund type (fund_type) and by investment focus for equity funds (equity_focus), million SEK.

## Method

See the method report: $BaseUrl/metod/ (in Swedish). Key points: prices are the median of reported prices, splits are
detected from the share-count ratios across funds, and quarters where most funds stop holding a share class are excluded
from price returns.

## Sources and licence

Source data: Finansinspektionen (fund holdings) and Fondbolagens förening (fund flows), published as open data.
Fondinsyn's compilation may be used freely with attribution: "Fondinsyn ($BaseUrl), source: Finansinspektionen" (CC BY 4.0).
Nothing here is investment advice.
"@
[System.IO.File]::WriteAllText((Join-Path $dsDir "README.md"), $readme, (New-Object System.Text.UTF8Encoding $false))
$zipName = "fondinsyn-dataset-$Q.zip"
$zipPath = Join-Path $dsDir $zipName
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
Compress-Archive -Path (Join-Path $dsDir "stock_quarters.csv"), (Join-Path $dsDir "fund_flows_monthly.csv"), (Join-Path $dsDir "README.md") -DestinationPath $zipPath
# Samma fil med fast namn, för tjänster som hämtar senaste versionen automatiskt (t.ex. Kaggle)
Copy-Item $zipPath (Join-Path $dsDir "fondinsyn-dataset-latest.zip") -Force
$zipKb = [math]::Round((Get-Item $zipPath).Length / 1024)
Write-Host "  dataset: $dsRows rader, $zipKb kB"

$odContent = '<div class="page-head"><h1>Data och API</h1></div>' +
  '<p class="lead">Allt på Fondinsyn bygger på öppna data från Finansinspektionen och Pensionsmyndigheten. Här ser du var datan kommer ifrån, hur ofta den uppdateras, och hur du laddar ner den.</p>' +
  (Block "Källor och uppdatering" (Table @("Data", "Källa", "Uppdateras", "Senast") $srcRows -Left 3) "section-gap") +
  '<p class="desc">Fondinsyn hämtar alla källor automatiskt tre gånger om dagen. Köp och sälj räknas som förändringen i antal aktier gånger kursen vid kvartalets slut, jämfört med ' + $prevQL + ". " + (A "/#/om" "Mer om metoden") + "</p>" +
  (Block "Ladda ner för Excel" (Table @("Fil", "Innehåll", "Rader", "Storlek") $dlRows -Left 2) "section-gap") +
  '<p class="desc">CSV med semikolon och decimalkomma, ' + $QL + ". Öppnas direkt i svenska Excel och Google Kalkylark.</p>" +
  (Block "JSON för utvecklare" (Table @("Adress", "Innehåll") $apiRows -Left 2) "section-gap") +
  '<p class="desc">Filerna ligger på https://www.fondinsyn.se och kan hämtas fritt utan nyckel, även från andra webbplatser. Formatet kan ändras. Ange gärna Fondinsyn och Finansinspektionen som källa.</p>' +
  (Block "Öppet dataset för analys" ('<p>Hela historiken per aktie och kvartal sedan ' + (QLabel $firstQ) + ' (' + (Num0 $dsRows) + ' rader: fonder, innehav, nettoköp och kursförändring) och spararnas fondflöden per månad. ' +
    'Standard-CSV för Python, R, Excel och Kaggle, med beskrivning av varje kolumn. Uppdateras automatiskt med varje nytt kvartal.</p>' +
    '<p><a class="btn" href="/data/dataset/' + $zipName + '">Ladda ner datasetet (' + $zipKb + ' kB)</a> <a href="/data/dataset/README.md">Beskrivning av kolumnerna</a></p>') "section-gap") +
  (Block "RSS-flöden" ('<p>Prenumerera i valfri RSS-läsare, utan konto:</p><ul>' +
    '<li><a href="/rss/rapporter.xml">Kvartalsrapporter</a>: en notis när ett nytt kvartal har kommit.</li>' +
    '<li><a href="/rss/insyn.xml">Insynshandel</a>: insiders köp och sälj för minst 500 000 kr.</li>' +
    '<li>Insynshandel i en viss aktie: på varje aktiesida, till exempel <code>/rss/insyn/volvo-b.xml</code>.</li></ul>') "section-gap") +
  (Block "Bädda in på din sajt" ('<p>Visa fondernas köp och sälj, ägarandel, insynshandel och blankning för en aktie på din blogg eller i ditt forum. ' +
    'Gå till aktiens sida och tryck på Bädda in, eller använd koden nedan med aktiens namn i adressen.</p>' +
    '<p class="md-formula">&lt;iframe src="' + $BaseUrl + '/embed.html?aktie=volvo-b" width="100%" height="260" style="border:0" loading="lazy" title="Fondinsyn"&gt;&lt;/iframe&gt;</p>' +
    '<p>Kvartalets mest köpta eller sålda aktier: byt adressen mot <code>embed.html?lista=kopta</code> eller <code>?lista=salda</code> och höjden mot 300. ' +
    'Rutan följer besökarens ljusa eller mörka läge, eller lägg till <code>&amp;tema=ljust</code> eller <code>&amp;tema=morkt</code>.</p>') "section-gap") +
  (Block "Villkor" "<p>Uppgifterna kommer från myndigheternas öppna register och får användas fritt. Fondinsyns uträkningar får också användas om du anger källan (CC BY 4.0). Inget här är investeringsrådgivning.</p>" "section-gap")
# ---------- Sidor för sökmotorer: /insyn/, /blankning/, /uppkop/, /avgifter/ och /risk/ ----------
# Appen ritar sidorna som vanligt (data-route). Här skrivs innehållet ut som HTML så att Google och Bing kan
# läsa och indexera det; adresser med # indexeras inte.
function IssuerLink($isin, $name) { if ($slugOf.ContainsKey([string]$isin)) { return A "/aktie/$($slugOf[[string]$isin])/" ([string]$name) }; return Esc ([string]$name) }
function Plain($s) { return (([string]$s) -replace '\s+', ' ').Trim() }

# Insynshandel: största köpen och försäljningarna de senaste dagarna
if ($insider) {
  $insTrades = @($insider.rows | Where-Object { $null -ne $_[11] -and ($_[7] -eq "Förvärv" -or $_[7] -eq "Avyttring") })
  $insBuyList = @($insTrades | Where-Object { $_[7] -eq "Förvärv" })
  $insSellList = @($insTrades | Where-Object { $_[7] -eq "Avyttring" })
  $insBuySum = 0.0; foreach ($r in $insBuyList) { $insBuySum += [double]$r[11] }
  $insSellSum = 0.0; foreach ($r in $insSellList) { $insSellSum += [double]$r[11] }
  $insTable = {
    param($list)
    $t = NewList
    foreach ($r in @($list | Sort-Object { -[double]$_[11] } | Select-Object -First 20)) {
      $who = if ($r[6]) { "Närstående till " + (Plain $r[4]) } else { Plain $r[4] }
      $t.Add(@((IssuerLink $r[3] $r[2]), (Esc $who), (BigSek ([double]$r[11])), (Esc ([string]$r[0])), (Esc (Plain $r[5]))))
    }
    , $t
  }
  $content = '<div class="page-head"><h1>Insynshandel</h1><p class="meta lead">Köp och sälj som vd:ar, styrelseledamöter och andra i ledande ställning har gjort i sina egna bolag ' +
    "de senaste $($insider.days) dagarna, enligt Finansinspektionens insynsregister. Uppdateras tre gånger om dagen.</p></div>" +
    '<dl class="figures">' + (Fig "Insiderköp" (BigSek $insBuySum)) + (Fig "Insidersälj" (BigSek $insSellSum)) + (Fig "Köpaffärer" (Num0 $insBuyList.Count)) + (Fig "Säljaffärer" (Num0 $insSellList.Count)) + "</dl>" +
    (Block "Största köpen" (Table @("Bolag", "Person", "Värde", "Affärsdag", "Befattning") (& $insTable $insBuyList) -Left 2) "section-gap") +
    (Block "Största försäljningarna" (Table @("Bolag", "Person", "Värde", "Affärsdag", "Befattning") (& $insTable $insSellList) -Left 2) "section-gap") +
    '<p class="desc section-gap">Insiders kan sälja av många skäl, till exempel skatt, lån eller en bostad. Ett köp med egna pengar säger ofta mer. ' +
    'Närstående är familjemedlemmar eller bolag som personen kontrollerar eller företräder, till exempel ett investmentbolag där personen är vd, och deras affärer kan vara mycket större än personens egna. ' +
    (A "/rss/insyn.xml" "Följ insynshandeln via RSS") + ".</p>"
  Page "insyn/" "insyn" "Insynshandel – insiders köp och sälj i svenska bolag | Fondinsyn" `
    "Vd:ar, styrelseledamöter och andra insiders köp och sälj i sina egna bolag de senaste $($insider.days) dagarna, från Finansinspektionens insynsregister. Uppdateras tre gånger om dagen." `
    $defaultImg $content -Crumbs @("Insynshandel", "insyn/")
}

# Blankning: mest blankade aktier och de största blankarna
try { $shortsSeo = ReadJson "shorts.json" } catch { $shortsSeo = $null }
if ($shortsSeo -and $shortsSeo.aggregate) {
  $shTopRows = NewList
  foreach ($a in @($shortsSeo.aggregate | Sort-Object { -[double]$_[2] } | Select-Object -First 25)) {
    $ch = if ($null -ne $a[4]) { [double]$a[4] } else { 0.0 }
    $shTopRows.Add(@((IssuerLink $a[1] $a[0]), ((Fmt ([double]$a[2]) 2) + " %"), $(if ([math]::Abs($ch) -lt 0.005) { "oförändrat" } else { Colored (-$ch) ((Fmt $ch 2) + " p.e.") }), (Esc ([string]$a[3]))))
  }
  $byHolder = @{}
  foreach ($c in $shortsSeo.current) { $hk = [string]$c[0]; if (-not $byHolder.ContainsKey($hk)) { $byHolder[$hk] = NewList }; $byHolder[$hk].Add($c) }
  $holderRows = NewList
  foreach ($hk in @($byHolder.Keys | Sort-Object { -$byHolder[$_].Count } | Select-Object -First 15)) {
    $holderRows.Add(@((A ("/#/blankare/" + [uri]::EscapeDataString($hk.ToLowerInvariant())) $hk), (Num0 $byHolder[$hk].Count)))
  }
  $content = '<div class="page-head"><h1>Blankning</h1><p class="meta lead">Vilka aktier på Stockholmsbörsen och First North som blankas mest, och vem som blankar. ' +
    "Från Finansinspektionens blankningsregister, där positioner från 0,5 % av aktierna redovisas. Uppdateras tre gånger om dagen.</p></div>" +
    (Block "Mest blankade aktier" (Table @("Bolag", "Blankat", "Förändring 30 dagar", "Senast ändrad") $shTopRows) "section-gap") +
    (Block "Största blankarna" (Table @("Blankare", "Antal aktier") $holderRows) "section-gap") +
    '<p class="desc section-gap">Blankning betyder att någon har lånat aktier och sålt dem för att köpa tillbaka billigare. Hög blankning visar att många tror på en nedgång, men kan också vara del av en annan affär. ' +
    (A "/ordlista/blankning/" "Vad är blankning?") + "</p>"
  Page "blankning/" "blankning" "Blankning – mest blankade aktier på Stockholmsbörsen | Fondinsyn" `
    "De mest blankade aktierna på Stockholmsbörsen och First North och de största blankarna, från Finansinspektionens blankningsregister. Uppdateras tre gånger om dagen." `
    $defaultImg $content -Crumbs @("Blankning", "blankning/")
}

# Uppköp: de senaste budet på börsbolag
try { $offersSeo = ReadJson "offers.json" } catch { $offersSeo = $null }
if ($offersSeo -and $offersSeo.offers) {
  $offerRows = NewList
  foreach ($o in @($offersSeo.offers | Sort-Object { [string]$_.date } -Descending | Select-Object -First 30)) {
    $tgt = if ($o.target) { [string]$o.target } else { "Okänt målbolag" }
    $name = if ($o.isins -and @($o.isins).Count) { IssuerLink @($o.isins)[0] $tgt } else { Esc $tgt }
    $price = if ($null -ne $o.price) { (Fmt ([double]$o.price) 2) + " " + $(if ($o.currency -eq "SEK") { "kr" } else { [string]$o.currency }) } elseif ($o.type -eq "Aktiebud") { "Aktier" } else { "–" }
    $prem = if ($null -ne $o.premium) { (Fmt ([double]$o.premium) 1) + " %" } else { "–" }
    $offerRows.Add(@($name, (Esc ([string]$o.date)), $price, $prem, (Esc ([string]$o.bidder))))
  }
  $content = '<div class="page-head"><h1>Uppköp</h1><p class="meta lead">Offentliga uppköpserbjudanden på svenska börsbolag som godkänts av Finansinspektionen, ' +
    "med pris, budpremie och vilka svenska fonder som ägde bolagen när budet kom.</p></div>" +
    (Block "Senaste buden" (Table @("Bolag", "Datum", "Pris per aktie", "Premie", "Budgivare") $offerRows) "section-gap") +
    '<p class="desc section-gap">Källa: Finansinspektionens prospektregister. Premien är mot stängningskursen dagen före budet.</p>'
  Page "uppkop/" "uppkop" "Uppköp – bud på svenska börsbolag | Fondinsyn" `
    "Uppköpserbjudanden på svenska börsbolag med pris, budpremie och vilka fonder som ägde bolagen när budet kom. Från Finansinspektionens prospektregister." `
    $defaultImg $content -Crumbs @("Uppköp", "uppkop/")
}

# Bolagens rapporter, börsens reaktion och börslistorna (site/data/stocklist.json från scripts/build-stocklists.py).
# Appen ritar de fullständiga sidorna. De fasta sidorna får tabeller ur samma data, för sökmotorer och läsare utan JavaScript.
$stockList = $null
try { if (Test-Path (Join-Path $DataDir "stocklist.json")) { $stockList = ReadJson "stocklist.json" } } catch { Write-Host "  stocklist.json kunde inte läsas: $($_.Exception.Message)" }
$sByIsin = @{}; foreach ($s in $stocks) { $sByIsin[$s.isin] = $s }
# "2026-11-20" blir "20 nov"
function ShortDay($iso) {
  $d = [string]$iso
  if ($d -notmatch '^\d{4}-\d\d-\d\d') { return $d }
  return [string][int]$d.Substring(8, 2) + " " + $KnowMon[[int]$d.Substring(5, 2) - 1]
}
# Det aktieslag som fonderna äger mest av (ett bolag kan ha flera ISIN)
function OwnedOf($isins) {
  $best = $null
  foreach ($i in @($isins)) { $s = $sByIsin[[string]$i]; if ($s -and $s.f2 -gt 0 -and (-not $best -or $s.val2 -gt $best.val2)) { $best = $s } }
  return $best
}
# Förändring mot samma kvartal året innan ([i år, året innan]), bara när båda är positiva
function GrowthText($pair) {
  if (-not $pair -or $null -eq $pair[0] -or $null -eq $pair[1] -or [double]$pair[0] -le 0 -or [double]$pair[1] -le 0) { return "–" }
  $g = [double]$pair[0] / [double]$pair[1] - 1
  if ($g -gt 3) { return Colored 1 "över +300 %" }
  return Colored $g (PctChange $g)
}
# Rörelseresultatet: procent när båda åren gick med vinst, annars i ord (som i appen)
function ResultText($pair) {
  if (-not $pair -or $null -eq $pair[0] -or $null -eq $pair[1]) { return "–" }
  $a = [double]$pair[0]; $b = [double]$pair[1]
  if ($a -gt 0 -and $b -gt 0) { return GrowthText $pair }
  if ($a -gt 0) { return Colored 1 "Till vinst" }
  if ($b -gt 0) { return Colored -1 "Till förlust" }
  if ($a -ge $b) { return Colored 1 "Mindre förlust" }
  return Colored -1 "Större förlust"
}
function ReactText($v) { $v = [double]$v; return Colored $v (Signed ((Fmt $v 1) + " %") $v) }
$slSource = '<p class="desc section-gap">Källa: bolagens egna kvartalsrapporter och pressmeddelanden (via MFN), för de bolag som svenska fonder äger. ' +
  'Förändringen jämförs med samma kvartal året innan. ' + (A "/#/om" "Mer om datan") + "</p>"

$brHead = '<div class="page-head"><h1>Bolagens rapporter</h1><p class="meta lead">Den senaste kvartalsrapporten från varje bolag som svenska fonder äger, med siffrorna ur bolagens egna rapporter.</p></div>'
$rxHead = '<div class="page-head"><h1>Börsens reaktion på rapporterna</h1><p class="meta lead">Hur aktien rörde sig den dag bolaget kom med sin kvartalsrapport.</p></div>'
$brBody = ""; $rxBody = ""
if ($stockList) {
  $rows = NewList
  foreach ($r in @($stockList.reports)) {
    if ($rows.Count -ge 50) { break }
    if ($r[8]) { continue }
    $s = OwnedOf $r[0]
    if (-not $s) { continue }
    $rows.Add(@((A (StockUrl $s) (KnowShort $s.name)), (Esc ((ShortDay $r[1]) + " · " + (KnowPeriod $r[2] $r[3]))), (GrowthText $r[5]), (ResultText $r[6])))
  }
  if ($rows.Count) { $brBody += Block "Senaste rapporterna" (Table @("Bolag", "Rapport", "Försäljning", "Rörelseresultat") $rows -Left 2) "section-gap" }
  $limit = (Get-Date).Date.AddDays(30).ToString("yyyy-MM-dd")
  $rows = NewList
  foreach ($r in @($stockList.next | Where-Object { [string]$_[1] -le $limit })) {
    if ($rows.Count -ge 60) { break }
    $s = OwnedOf $r[0]
    if (-not $s) { continue }
    $rows.Add(@((A (StockUrl $s) (KnowShort $s.name)), (Esc (ShortDay $r[1])), (Esc ([string]$r[2]))))
  }
  if ($rows.Count) { $brBody += Block "Kommande rapporter" (Table @("Bolag", "Datum", "Rapport") $rows -Left 3) "section-gap" }
  if ($brBody) { $brBody += $slSource }

  $moves = @($stockList.reports | Where-Object { $null -ne $_[9] } | ForEach-Object { [pscustomobject]@{ r = $_; s = (OwnedOf $_[0]); v = [double]$_[9] } } | Where-Object { $_.s })
  $moveRows = {
    param($list)
    $t = NewList
    foreach ($x in $list) { $t.Add(@((A (StockUrl $x.s) (KnowShort $x.s.name)), (Esc (ShortDay $x.r[1])), (ReactText $x.v))) }
    , $t
  }
  $ups = @($moves | Where-Object { $_.v -gt 0 } | Sort-Object v -Descending | Select-Object -First 15)
  $downs = @($moves | Where-Object { $_.v -lt 0 } | Sort-Object v | Select-Object -First 15)
  if ($ups.Count -or $downs.Count) {
    $rxBody = TwoBlocks "Steg mest på rapportdagen" (Table @("Bolag", "Rapportdag", "Aktien") (& $moveRows $ups) -Left 2) "Föll mest på rapportdagen" (Table @("Bolag", "Rapportdag", "Aktien") (& $moveRows $downs) -Left 2)
    $rxBody += '<p class="desc section-gap">Källa: kursuppgiften på bolagets pressmeddelande hos MFN. Bara rapporter som kom före börsöppning räknas, och rörelsen gäller hela dagen. ' + (A "/bolagsrapporter/" "Alla rapporter och rapportkalendern") + "</p>"
  }
}
Page "bolagsrapporter/" "bolagsrapporter" "Bolagens rapporter – kvartalssiffror och rapportkalender | Fondinsyn" `
  "Senaste kvartalsrapporten från bolagen som svenska fonder äger: försäljning, resultat och marginal mot samma kvartal i fjol, och vilka bolag som rapporterar de närmaste 30 dagarna." `
  $defaultImg ($brHead + $brBody) -Crumbs @("Bolagens rapporter", "bolagsrapporter/")
Page "reaktioner/" "reaktioner" "Börsens reaktion på bolagens rapporter | Fondinsyn" `
  "Hur aktien rörde sig den dag bolaget kom med sin kvartalsrapport, för bolagen som svenska fonder äger: största rörelserna och vilka bolag börsen brukar belöna." `
  $defaultImg ($rxHead + $rxBody) -Crumbs @("Börsens reaktion", "reaktioner/")

$listOf = @{}
if ($stockList -and $stockList.lists) { foreach ($p in $stockList.lists.PSObject.Properties) { $listOf[$p.Name] = [string]$p.Value } }
foreach ($bl in @(@("large-cap", "Large Cap Stockholm", "de största bolagen på Stockholmsbörsen", "large"), @("mid-cap", "Mid Cap Stockholm", "de medelstora bolagen på Stockholmsbörsen", "mid"),
    @("small-cap", "Small Cap Stockholm", "de mindre bolagen på Stockholmsbörsen", "small"), @("first-north", "First North Stockholm", "tillväxtbolagen på First North", "fn"))) {
  $inList = @($pageStocks | Where-Object { $listOf[$_.isin] -eq $bl[3] } | Sort-Object val2 -Descending)
  $lead = "Vad svenska fonder köper och säljer i " + $bl[2] + "."
  if ($inList.Count) { $lead += " " + $inList.Count + " aktier på listan ägs av svenska fonder; nettoköpet gäller " + $QL + "." }
  $content = '<div class="page-head"><h1>' + $bl[1] + '</h1><p class="meta lead">' + $lead + '</p></div>'
  if ($inList.Count) {
    $rows = NewList
    foreach ($s in @($inList | Select-Object -First 80)) {
      $rows.Add(@((A (StockUrl $s) $s.name), (Num0 $s.f2), (Mkr $s.val2), $(if ($null -eq $s.netFlow) { "–" } else { Colored $s.flow (Mkr $s.flow -Sign) })))
    }
    $content += (Block "Aktierna, efter fondernas innehav" (Table @("Aktie", "Fonder", "Innehav (mkr)", "Nettoköp (mkr)") $rows) "section-gap") +
      '<p class="desc section-gap">Källa: Finansinspektionens fondinnehav per kvartal, ' + $asOf + ". Börslistan enligt MFN. " + (A "/aktier/" "Alla aktier") + "</p>"
  }
  Page "lista/$($bl[0])/" "lista/$($bl[0])" "$($bl[1]) – vad köper fonderna? | Fondinsyn" `
    "Vad svenska fonder köper och säljer i $($bl[2]), med insynshandel de senaste 90 dagarna och blankning." `
    $defaultImg $content -Crumbs @($bl[1], "lista/$($bl[0])/")
}

# Återköp och nyemissioner (scripts/build-news.py). Appen ritar de fullständiga listorna; de fasta sidorna får
# tabeller ur samma data, för sökmotorer och läsare utan JavaScript.
function NewsJson($name) {
  try { if (Test-Path (Join-Path $DataDir $name)) { return ReadJson $name } } catch { Write-Host "  $name kunde inte läsas: $($_.Exception.Message)" }
  return $null
}
# Belopp i bolagets valuta, som i appen: kronor som "52,6 mkr", euro som "4,1 MEUR"
function CurAmount($v, $cur) { if ([string]$cur -eq "EUR") { return (Fmt ([double]$v / 1e6) 1) + " MEUR" }; return BigSek $v }
function NameLink($isins, $fallback) {
  foreach ($i in @($isins)) { if ($slugOf.ContainsKey([string]$i)) { return A "/aktie/$($slugOf[[string]$i])/" $sByIsin[[string]$i].name } }
  return Esc (KnowShort $fallback)
}
$newsSource = '<p class="desc section-gap">Källa: bolagens egna pressmeddelanden via MFN. ' + (A "/#/om" "Mer om datan") + "</p>"

$bbContent = '<div class="page-head"><h1>Återköp av egna aktier</h1><p class="meta lead">Bolag som köper tillbaka sina egna aktier, ur bolagens veckovisa pressmeddelanden.</p></div>'
$bb = NewsJson "buybacks.json"
if ($bb -and @($bb.rows).Count) {
  $rows = NewList
  foreach ($r in @($bb.rows | Where-Object { [double]$_[3] -gt 0 } | Sort-Object { -[double]$_[4] } | Select-Object -First 40)) {
    $rows.Add(@((NameLink @($r[0]) $r[1]), (CurAmount $r[4] $r[2]), (CurAmount $r[6] $r[2]), (Esc (ShortDay $r[7]))))
  }
  if ($rows.Count) {
    $bbContent += Block "Störst återköp de senaste 30 dagarna" (Table @("Bolag", "30 dagar", "90 dagar", "Senast") $rows) "section-gap"
    $bbContent += $newsSource
  }
}
Page "aterkop/" "aterkop" "Återköp av egna aktier – vilka bolag köper tillbaka aktier? | Fondinsyn" `
  "Svenska börsbolag som köper tillbaka sina egna aktier: belopp senaste 30 och 90 dagarna, snittpris och nya återköpsprogram. Ur bolagens egna pressmeddelanden." `
  $defaultImg $bbContent -Crumbs @("Återköp", "aterkop/")

$isContent = '<div class="page-head"><h1>Nyemissioner</h1><p class="meta lead">Börsbolag som tar in nya pengar genom att ge ut nya aktier.</p></div>'
$iss = NewsJson "issues.json"
$issueKind = @{ riktad = "Riktad emission"; foretrade = "Företrädesemission"; ny = "Nyemission" }
if ($iss -and @($iss.rows).Count) {
  $rows = NewList
  foreach ($r in @($iss.rows | Sort-Object { [string]$_[0] } -Descending)) {
    if ($rows.Count -ge 40) { break }
    # bara bolag med egen aktiesida (annars finns inget kort namn, bara pressmeddelandets rubrik)
    if (-not @(@($r[1]) | Where-Object { $slugOf.ContainsKey([string]$_) }).Count) { continue }
    $kind = $issueKind[[string]$r[2]]
    if (-not $kind) { $kind = "Nyemission" }
    $rows.Add(@((NameLink $r[1] $r[6]), (Esc (ShortDay $r[0])), $kind, $(if ($r[3]) { CurAmount $r[3] $r[4] } else { "–" })))
  }
  if ($rows.Count) {
    $isContent += Block "Senaste nyemissionerna" (Table @("Bolag", "Datum", "Typ", "Belopp") $rows -Left 3) "section-gap"
    $isContent += $newsSource
  }
}
Page "emissioner/" "emissioner" "Nyemissioner – börsbolag som tar in nya pengar | Fondinsyn" `
  "Riktade emissioner och företrädesemissioner i bolag som svenska fonder äger, med belopp, teckningskurs och vilka fonder som köpte. Ur bolagens egna pressmeddelanden." `
  $defaultImg $isContent -Crumbs @("Nyemissioner", "emissioner/")

# Stora ägare (flaggningar till FI, scripts/build-flags.py) och Vem äger börsen (SCB och Euroclear, scripts/build-owners.py)
$flContent = '<div class="page-head"><h1>Stora ägare</h1><p class="meta lead">Ägare som passerar 5, 10, 15, 20, 25, 30, 50, 66 eller 90 procent av rösterna eller aktierna i ett börsbolag måste flagga det till Finansinspektionen.</p></div>'
$fl = NewsJson "flags.json"
if ($fl -and @($fl.rows).Count) {
  $rows = NewList
  foreach ($r in @($fl.rows | Sort-Object { [string]$_[1] } -Descending | Select-Object -First 40)) {
    $ev = $(if ([int]$r[9] -gt 0) { "Över " } else { "Under " }) + (Fmt ([double]$r[7]) $(if ([double]$r[7] -eq [math]::Round([double]$r[7])) { 0 } else { 1 })) + " %"
    $rows.Add(@((NameLink @($r[3]) $r[4]), (Esc $r[5]), $ev, (Esc (ShortDay $r[2]))))
  }
  $flContent += Block "Senaste flaggningarna" (Table @("Bolag", "Ägare", "Händelse", "Datum") $rows -Left 2) "section-gap"
  $flContent += '<p class="desc section-gap">Källa: Finansinspektionens flaggningsregister. ' + (A "/#/om" "Mer om datan") + "</p>"
}
Page "flaggningar/" "flaggningar" "Stora ägare – flaggningar i svenska börsbolag | Fondinsyn" `
  "Vilka ägare har passerat 5, 10 eller fler procent i ett svenskt börsbolag? Alla flaggningar till Finansinspektionen det senaste året, per bolag och ägare." `
  $defaultImg $flContent -Crumbs @("Stora ägare", "flaggningar/")

$owContent = '<div class="page-head"><h1>Vem äger börsen?</h1><p class="meta lead">Hushåll, fonder och utländska ägare i svenska börsbolag, och bolagen med flest aktieägare.</p></div>'
$ow = NewsJson "owners.json"
if ($ow -and $ow.euroclear -and @($ow.euroclear.reports).Count) {
  $topRep = @($ow.euroclear.reports | Where-Object { $_.top } | Select-Object -Last 1)
  if ($topRep.Count) {
    $rows = NewList
    foreach ($r in @($topRep[0].top)) { $rows.Add(@([string]$r[0], (NameLink @($r[4]) $r[2]), (Fmt ([double]$r[3]) 0))) }
    $owContent += Block "Folkaktierna" (Table @("Nr", "Bolag", "Aktieägare") $rows -Left 2) "section-gap"
  }
  $owContent += '<p class="desc section-gap">Källor: SCB:s aktieägarstatistik och Euroclear Swedens kvartalsstatistik över aktieägare. ' + (A "/#/om" "Mer om datan") + "</p>"
}
Page "agare/" "agare" "Vem äger börsen? Hushåll, fonder och utlandet | Fondinsyn" `
  "Hur stor del av Stockholmsbörsen ägs av hushåll, fonder och utländska ägare, och vilka bolag har flest aktieägare i Sverige. Ur SCB och Euroclear." `
  $defaultImg $owContent -Crumbs @("Vem äger börsen", "agare/")

# Storförvaltarna i USA (13F, scripts/build-13f.py) och insynshandel i USA (Form 4, scripts/build-us-insider.py)
$wName = @{}
if ($rawW) { foreach ($s in @($rawW.stocks)) { $wName[[string]$s[0]] = [string]$s[1] } }
function UsLink($isin) { $n = $wName[[string]$isin]; if (-not $n) { $n = [string]$isin }; return A "/#/aktie/$isin" $n }
function BigUsd($v) {
  $a = [math]::Abs([double]$v)
  if ($a -ge 1e12) { return (Fmt ([double]$v / 1e12) 2) + " biljoner dollar" }
  if ($a -ge 1e9) { return (Fmt ([double]$v / 1e9) 1) + " mdr dollar" }
  return (Fmt ([double]$v / 1e6) 1) + " mn dollar"
}
$f13 = NewsJson "13f.json"
$f13Info = '<p class="desc section-gap">Förvaltare med mer än 100 miljoner dollar i amerikanska aktier redovisar sina innehav till SEC varje kvartal (13F), senast 45 dagar efter kvartalets slut. Källa: SEC. ' + (A "/#/om" "Mer om datan") + "</p>"
$f13Content = '<div class="page-head"><h1>Storförvaltarna</h1><p class="meta lead">Vad världens största förvaltare äger, köper och säljer i de amerikanska aktier som svenska fonder också äger.</p></div>'
if ($f13 -and @($f13.managers).Count) {
  $rows = NewList
  foreach ($m in @($f13.managers | Sort-Object { -[double]$_.total })) {
    $rows.Add(@((A "/storforvaltare/$($m.id)/" $m.name), (Esc $m.desc), (Fmt ([double]$m.total / 1e9) $(if ([double]$m.total -ge 1e10) { 0 } else { 1 })), (Esc ([string]$m.period))))
  }
  $f13Content += Block "Förvaltarna" (Table @("Förvaltare", "Om", "Innehav i USA (mdr dollar)", "Innehaven per") $rows -Left 2) "section-gap"
  $f13Content += $f13Info
  foreach ($m in @($f13.managers)) {
    $c = '<div class="page-head"><h1>' + (Esc $m.name) + '</h1><p class="meta lead">' + (Esc $m.desc) + ". Innehaven " + (Esc ([string]$m.period)) + ", rapporterade till SEC " + (Esc ([string]$m.filed)) + ".</p></div>"
    $rows = NewList
    foreach ($r in @($m.top)) { $rows.Add(@((UsLink $r[0]), (BigUsd $r[2]), ((Fmt ([double]$r[2] / [double]$m.total * 100) 1) + " %"))) }
    $c += Block "Största innehaven" (Table @("Aktie", "Värde", "Andel") $rows) "section-gap"
    if (@($m.buys).Count) {
      $rows = NewList
      foreach ($r in @($m.buys | Select-Object -First 10)) { $rows.Add(@((UsLink $r[0]), (BigUsd $r[4]))) }
      $c += Block "Köpte mest" (Table @("Aktie", "Köpte för") $rows) "section-gap"
    }
    if (@($m.sells).Count) {
      $rows = NewList
      foreach ($r in @($m.sells | Select-Object -First 10)) { $rows.Add(@((UsLink $r[0]), (BigUsd ([math]::Abs([double]$r[4]))))) }
      $c += Block "Sålde mest" (Table @("Aktie", "Sålde för") $rows) "section-gap"
    }
    $c += $f13Info
    Page "storforvaltare/$($m.id)/" "storforvaltare/$($m.id)" "$($m.name) – innehav, köp och försäljningar | Fondinsyn" `
      "Vad $($m.name) äger och har köpt och sålt i amerikanska aktier enligt den senaste 13F-rapporten till SEC, jämfört med svenska fonder." `
      $defaultImg $c -Crumbs @("Storförvaltarna", "storforvaltare/", $m.name, "storforvaltare/$($m.id)/")
  }
}
Page "storforvaltare/" "storforvaltare" "Storförvaltarna – vad köper BlackRock och Berkshire? | Fondinsyn" `
  "Vad BlackRock, Vanguard, Berkshire Hathaway, norska oljefonden och andra storförvaltare äger, köper och säljer i amerikanska aktier. Ur 13F-rapporterna till SEC." `
  $defaultImg $f13Content -Crumbs @("Storförvaltarna", "storforvaltare/")

$usContent = '<div class="page-head"><h1>Insynshandel i USA</h1><p class="meta lead">Köp och sälj av ledning, styrelse och storägare i de amerikanska bolag som svenska fonder äger. Ur anmälningarna till SEC (Form 4).</p></div>'
$usi = NewsJson "us-insider.json"
if ($usi -and @($usi.rows).Count) {
  $seenAcc = @{}
  $rows = NewList
  foreach ($r in @($usi.rows | Where-Object { [string]$_[5] -eq "P" } | Sort-Object { -[double]$_[8] })) {
    # Samma affär kan anmälas av flera ägare i en grupp, och av flera aktieslag
    $same = "$($r[2])|$($r[1])|$($r[6])|$($r[7])"
    if ($seenAcc.ContainsKey([string]$r[11]) -or $seenAcc.ContainsKey($same)) { continue }
    $seenAcc[[string]$r[11]] = 1; $seenAcc[$same] = 1
    $rows.Add(@((UsLink $r[2]), (Esc $r[3]), (Esc $r[4]), (BigUsd $r[8]), (Esc $r[1])))
    if ($rows.Count -ge 25) { break }
  }
  if ($rows.Count) { $usContent += Block "Största köpen de senaste 90 dagarna" (Table @("Bolag", "Person", "Roll", "Värde", "Datum") $rows -Left 3) "section-gap" }
  $usContent += '<p class="desc section-gap">Källa: SEC, anmälningar på Form 4. Bara köp och sälj på marknaden. ' + (A "/#/om" "Mer om datan") + "</p>"
}
Page "insyn-usa/" "insyn-usa" "Insynshandel i amerikanska aktier – ledningens köp och sälj | Fondinsyn" `
  "Vad vd, finanschef, styrelse och storägare köper och säljer i amerikanska bolag som svenska fonder äger. Ur Form 4 till SEC, de senaste 90 dagarna." `
  $defaultImg $usContent -Crumbs @("Insynshandel i USA", "insyn-usa/")

# Stora ägare i USA (Schedule 13D och 13G, scripts/build-us-owners.py)
$uoContent = '<div class="page-head"><h1>Stora ägare i USA</h1><p class="meta lead">Ägare med mer än 5 % i de amerikanska bolag som svenska fonder äger. Ur anmälningarna till SEC (Schedule 13D och 13G).</p></div>'
$uo = NewsJson "us-owners.json"
if ($uo -and @($uo.recent).Count) {
  $rows = NewList
  foreach ($r in @($uo.recent | Sort-Object { [string]$_[0] } -Descending | Select-Object -First 30)) {
    $kind = $(if ([string]$r[4] -like "13D*") { "Aktiv" } else { "Passiv" })
    $rows.Add(@((UsLink $r[2]), (Esc $r[3]), $kind, $(if ($null -ne $r[5]) { (Fmt ([double]$r[5]) 1) + " %" } else { "–" }), (Esc (ShortDay $r[0]))))
  }
  $uoContent += Block "Senaste anmälningarna" (Table @("Bolag", "Ägare", "Typ", "Andel", "Anmäld") $rows -Left 3) "section-gap"
  $uoContent += '<p class="desc section-gap">Källa: SEC, anmälningar på Schedule 13D (aktiva ägare) och 13G (passiva ägare). ' + (A "/#/om" "Mer om datan") + "</p>"
}
Page "flaggningar-usa/" "flaggningar-usa" "Stora ägare i amerikanska aktier – 13D och 13G | Fondinsyn" `
  "Vilka ägare har mer än 5 % i amerikanska bolag som svenska fonder äger? De senaste anmälningarna till SEC på Schedule 13D och 13G, från aktiva och passiva ägare." `
  $defaultImg $uoContent -Crumbs @("Stora ägare i USA", "flaggningar-usa/")

# Blankning i Norden (scripts/build-nordic-shorts.py)
$nsContent = '<div class="page-head"><h1>Blankning i Norden</h1><p class="meta lead">Vilka aktier i Norge, Danmark och Finland som blankas mest, ur tillsynsmyndigheternas register.</p></div>'
$ns = NewsJson "shorts-nordic.json"
if ($ns) {
  $rows = NewList
  $all = NewList
  foreach ($cc in @("no", "dk", "fi")) {
    $c = $ns.countries.$cc
    if (-not $c) { continue }
    $land = @{ no = "Norge"; dk = "Danmark"; fi = "Finland" }[$cc]
    foreach ($r in @($c.aggregate)) { $all.Add(@($r, $land)) }
  }
  foreach ($x in @($all | Sort-Object { -[double]$_[0][2] } | Select-Object -First 30)) {
    $r = $x[0]
    $name = $(if ($wName[[string]$r[1]]) { UsLink $r[1] } else { Esc $r[0] })
    $rows.Add(@($name, $x[1], ((Fmt ([double]$r[2]) 2) + " %"), (Esc (ShortDay $r[3]))))
  }
  if ($rows.Count) { $nsContent += Block "Mest blankade" (Table @("Bolag", "Land", "Blankat", "Senast") $rows -Left 2) "section-gap" }
  $nsContent += '<p class="desc section-gap">Källor: Finanstilsynet (Norge), Finanstilsynet (Danmark) och Finanssivalvonta (Finland). ' + (A "/#/om" "Mer om datan") + "</p>"
}
Page "blankning-norden/" "blankning-norden" "Blankning i Norge, Danmark och Finland – mest blankade aktier | Fondinsyn" `
  "Vilka nordiska aktier blankas mest? Korta positioner i norska, danska och finska bolag ur tillsynsmyndigheternas register, uppdaterat varje dag." `
  $defaultImg $nsContent -Crumbs @("Blankning i Norden", "blankning-norden/")

# Insynshandel i Finland (scripts/build-fi-insider.py)
$fiContent = '<div class="page-head"><h1>Insynshandel i Finland</h1><p class="meta lead">Köp och sälj av styrelse och ledning i de finska bolag som svenska fonder äger. Ur bolagens anmälningar på Nasdaq Helsingfors.</p></div>'
$fiIns = NewsJson "insider-fi.json"
if ($fiIns -and @($fiIns.rows).Count) {
  $rows = NewList
  foreach ($r in @($fiIns.rows | Select-Object -First 30)) {
    $kind = $(if ($r[5] -eq "B") { "Köp" } else { "Sälj" })
    $rows.Add(@((UsLink $r[2]), (Esc $r[3]), $kind, ((Fmt ([double]$r[9] / 1e3) 0) + " tusen euro"), (Esc (ShortDay $r[1]))))
  }
  $fiContent += Block "Senaste affärerna" (Table @("Bolag", "Person", "Typ", "Värde", "Datum") $rows -Left 3) "section-gap"
  $fiContent += '<p class="desc section-gap">Källa: bolagens anmälningar enligt EU:s marknadsmissbruksförordning på Nasdaq Helsingfors. Bara köp och sälj av aktier. ' + (A "/#/om" "Mer om datan") + "</p>"
}
Page "insyn-finland/" "insyn-finland" "Insynshandel i finska aktier – ledningens köp och sälj | Fondinsyn" `
  "Vad vd, styrelse och ledning köper och säljer i finska bolag som svenska fonder äger. Ur anmälningarna på Nasdaq Helsingfors, de senaste 120 dagarna." `
  $defaultImg $fiContent -Crumbs @("Insynshandel i Finland", "insyn-finland/")

# Fondernas kassa (scripts/build-cash.py)
$cash = NewsJson "cash.json"
if ($cash -and @($cash.quarters).Count) {
  $cq = @($cash.quarters); $cl = $cq[$cq.Count - 1]
  $cavg = ($cq | Measure-Object -Property pct -Average).Average
  $content = '<div class="page-head"><h1>Fondernas kassa</h1><p class="meta lead">Hur stor del av de aktiva aktiefondernas pengar som ligger i kontanter. Låg kassa betyder att förvaltarna är fullinvesterade, hög kassa att de håller igen.</p></div>' +
    '<dl class="figures section-gap">' + (Fig "Aktiva aktiefonder" ((Fmt $cl.pct 1) + " %")) + (Fig "Sverigefonder" ((Fmt $cl.se.pct 1) + " %")) + (Fig "Globala och andra" ((Fmt $cl.world.pct 1) + " %")) + (Fig ("Snitt sedan " + $cq[0].date.Substring(0, 4)) ((Fmt $cavg 1) + " %")) + "</dl>"
  if ($cash.latest) {
    $rows = NewList
    foreach ($f in @($cash.latest.funds | Where-Object { $_[3] -ge 5e8 } | Sort-Object { - [double]$_[4] } | Select-Object -First 30)) {
      $rows.Add(@((A (FundUrl $f[0]) $f[1]), ((Fmt $f[4] 1) + " %"), (Esc $f[2])))
    }
    $content += Block "Aktiefonderna med mest kassa" (Table @("Fond", "Kassa", "Fondbolag") $rows) "section-gap"
  }
  $content += '<p class="desc section-gap">Likvida medel delat med fondförmögenheten vid kvartalets slut, för aktivt förvaltade aktiefonder. Källa: Finansinspektionen. ' + (A "/#/om" "Mer om datan") + "</p>"
  Page "kassa/" "kassa" "Fondernas kassa – hur mycket aktiefonderna har i kontanter | Fondinsyn" `
    "De aktiva aktiefonderna hade $(Fmt $cl.pct 1) % av pengarna i kassa $($cl.date). Kassan per kvartal sedan $($cq[0].date.Substring(0, 4)), per fondbolag och per fond." `
    $defaultImg $content -Crumbs @("Fondernas kassa", "kassa/")
}

# Indexändringar (scripts/build-index-changes.py)
$ixc = NewsJson "index-changes.json"
if ($ixc -and @($ixc.reviews).Count) {
  $content = '<div class="page-head"><h1>Indexändringar</h1><p class="meta lead">Aktier som tas in i och lyfts ur OMXS30 och OMX Stockholm Benchmark, och vad indexfonderna som följer indexen köper och säljer när det händer.</p></div>'
  foreach ($r in @($ixc.reviews | Where-Object { @($_.add).Count -or @($_.remove).Count })) {
    $rows = NewList
    foreach ($side in @("add", "remove")) {
      foreach ($x in @($r.$side)) {
        $nm = $(if ($x.isin) { A "/#/aktie/$($x.isin)" $x.n } else { Esc $x.n })
        $rows.Add(@($nm, $(if ($side -eq "add") { "Tas in" } else { "Lyfts ur" })))
      }
    }
    $content += Block ((Esc $r.name) + " · " + (Esc $r.effective)) (Table @("Aktie", "Ändring") $rows -Left 2) "section-gap"
  }
  $content += '<p class="desc section-gap">Källor: Nasdaqs besked om halvårsöversynerna och fondernas innehav hos Finansinspektionen. ' + (A "/#/om" "Mer om datan") + "</p>"
  Page "indexandringar/" "indexandringar" "Indexändringar i OMXS30 och OMX Stockholm Benchmark | Fondinsyn" `
    "Vilka aktier som tas in i och lyfts ur OMXS30 och OMX Stockholm Benchmark vid Nasdaqs halvårsöversyner, och hur mycket indexfonderna köper och säljer." `
    $defaultImg $content -Crumbs @("Indexändringar", "indexandringar/")
}

# Avgiftskollen: indexnära aktiefonder med hög avgift (samma regler som viewFees i app.js)
$closet =@($infos | Where-Object { $_.aum -ge 100e6 -and (Category $_) -eq "closet" } | Sort-Object { -($_.aum * $_.feeMax) })
if ($closet.Count) {
  $closetAum = 0.0; $closetCost = 0.0
  foreach ($fi in $closet) { $closetAum += $fi.aum; $closetCost += $fi.aum * $fi.feeMax / 100 }
  $feeRows = NewList
  foreach ($fi in @($closet | Select-Object -First 30)) {
    $feeRows.Add(@((A (FundUrl $fi.id) $fi.name), ((Fmt $fi.feeMax 2) + " %"), ((Fmt $fi.ar 1) + " %"), (Esc $fi.co), (BigSek $fi.aum)))
  }
  $content = '<div class="page-head"><h1>Avgiftskollen</h1><p class="meta lead">Aktivt förvaltade aktiefonder som i praktiken följer sitt jämförelseindex, ' +
    "men tar betalt som aktiva fonder. Aktiv risk under $CLOSET_AR % och avgift från $(Fmt $CLOSET_FEE 1) %.</p></div>" +
    '<dl class="figures">' + (Fig "Indexnära med hög avgift" "$($closet.Count) fonder") + (Fig "Sparat kapital i dem" (BigSek $closetAum)) + (Fig "Avgifter per år" (BigSek $closetCost)) + "</dl>" +
    (Block "Indexnära fonder med hög avgift" (Table @("Fond", "Avgift", "Aktiv risk", "Fondbolag", "Förmögenhet") $feeRows) "section-gap") +
    '<p class="desc section-gap">Aktiv risk mäter hur mycket fondens avkastning har avvikit från jämförelseindex de senaste 24 månaderna. Siffrorna rapporteras av fondbolagen till Finansinspektionen.</p>'
  Page "avgifter/" "avgifter" "Avgiftskollen – indexnära fonder med hög avgift | Fondinsyn" `
    "$($closet.Count) svenska aktiefonder följer sitt index nästan som en indexfond men tar betalt som aktiva fonder. Se vilka, vad de kostar och hur mycket sparare betalar per år." `
    $defaultImg $content -Crumbs @("Avgiftskollen", "avgifter/")
}

# Risk och avkastning: aktiefonder med femårshistorik hos Pensionsmyndigheten
if ($perf -and $perf.funds) {
  $riskList = NewList
  foreach ($pr in $perf.funds.PSObject.Properties) {
    $fi = $infoById[$pr.Name]; $p = $pr.Value
    if (-not $fi -or $null -eq $fi.sd -or $fi.sd -le 0 -or $null -eq $p[3]) { continue }
    $cat = Category $fi
    if ($cat -ne "index" -and $cat -ne "active" -and $cat -ne "closet") { continue }
    $riskList.Add([pscustomobject]@{ fi = $fi; y = [double]$p[3]; x = [double]$fi.sd })
  }
  if ($riskList.Count) {
    $riskRows = NewList
    foreach ($rr in @($riskList | Sort-Object { -($_.y / $_.x) } | Select-Object -First 30)) {
      $riskRows.Add(@((A (FundUrl $rr.fi.id) $rr.fi.name), (Colored $rr.y ((Fmt $rr.y 0) + " %")), ((Fmt $rr.x 1) + " %"), $(if ($null -ne $rr.fi.feeMax) { (Fmt $rr.fi.feeMax 2) + " %" } else { "–" }), (Esc $rr.fi.co)))
    }
    $content = '<div class="page-head"><h1>Risk och avkastning</h1><p class="meta lead">' + $riskList.Count + ' svenska aktiefonder med fem års historik: hur mycket fondens värde svänger, ' +
      "och vad den har gett per år. Sorterat på avkastning per risk, högst först.</p></div>" +
      (Block "Mest avkastning för risken" (Table @("Fond", "Per år, 5 år", "Risk", "Avgift", "Fondbolag") $riskRows) "section-gap") +
      '<p class="desc section-gap">Avkastningen är Pensionsmyndighetens genomsnitt per år efter avgifter, risken är standardavvikelsen de senaste 24 månaderna enligt Finansinspektionen. Historisk avkastning är ingen garanti för framtida avkastning.</p>'
    Page "risk/" "risk" "Risk och avkastning – svenska aktiefonder jämförda | Fondinsyn" `
      "$($riskList.Count) svenska aktiefonder jämförda: avkastning per år de senaste fem åren mot risken. Se vilka fonder som gett mest för svängningarna." `
      $defaultImg $content -Crumbs @("Risk och avkastning", "risk/")
  }
}
Write-Host "  sidor för sökmotorer: insyn, blankning, uppköp, avgiftskollen, risk"

# ---------- Borttagna sidor: /signaler/ och /dubbelsignal/ leder till insynshandeln ----------
# Signalsidorna är borttagna. Gamla länkar och sökträffar skickas vidare i stället för att ge en tom sida.
function RedirectPage($rel, $to, $text = "Gå till insynshandeln") {
  Save ($rel + "index.html") ('<!doctype html><html lang="sv"><head><meta charset="utf-8"><meta name="robots" content="noindex">' +
    '<link rel="canonical" href="' + $BaseUrl + $to + '"><meta http-equiv="refresh" content="0; url=' + $to + '"><title>Fondinsyn</title></head>' +
    '<body><p><a href="' + $to + '">' + $text + '</a></p></body></html>')
}
RedirectPage "dubbelsignal/" "/insyn/"
RedirectPage "signaler/" "/insyn/"
if ($MakroOff) { RedirectPage "rantor/" "/" "Gå till startsidan" }

# ---------- Fondsparandet: /sparande/ (månadsstatistik ur data/flows.json, samma sida som viewSavings i app.js) ----------
$flowsData = $null
try { if (Test-Path (Join-Path $DataDir "flows.json")) { $flowsData = ReadJson "flows.json" } } catch { }
if ($flowsData -and $flowsData.months -and $flowsData.types.TOTALT) {
  $fm = @($flowsData.months); $li = $fm.Count - 1
  while ($li -gt 0 -and $null -eq $flowsData.types.TOTALT[$li]) { $li-- }
  $mNames = @("januari", "februari", "mars", "april", "maj", "juni", "juli", "augusti", "september", "oktober", "november", "december")
  $lmText = $mNames[[int]$fm[$li].Substring(5) - 1] + " " + $fm[$li].Substring(0, 4)
  $msekText = { param($v) if ($null -eq $v) { "–" } else { Colored ([double]$v) (BigSek ([double]$v * 1e6) -Sign) } }
  $sum12 = { param($name) $t = 0.0; for ($i = [math]::Max(0, $li - 11); $i -le $li; $i++) { $v = $flowsData.types.$name[$i]; if ($null -ne $v) { $t += [double]$v[0] } }; $t }
  $tRows = NewList
  foreach ($n in @("Aktiefonder", "Blandfonder", "Långa räntefonder", "Korta räntefonder", "Hedgefonder", "Övriga fonder", "TOTALT")) {
    $ser = $flowsData.types.$n
    if (-not $ser) { continue }
    $lastV = $ser[$li]
    $tRows.Add(@($(if ($n -eq "TOTALT") { "Alla fonder" } else { Esc $n }), (& $msekText $(if ($lastV) { $lastV[0] } else { $null })), (& $msekText (& $sum12 $n))))
  }
  $totNow = $flowsData.types.TOTALT[$li][0]
  $content = '<div class="page-head"><h1>Fondsparandet</h1><p class="meta lead">Hur mycket svenskarna sätter in i och tar ut ur fonder varje månad, vilka sorters fonder som får pengarna och vilka enskilda fonder som växer mest. ' +
    'Månadssiffrorna kommer från Fondbolagens förening, flödena per fond är uppskattade ur Finansinspektionens fondinnehav.</p></div>' +
    '<dl class="figures">' + (Fig "Nettosparande $lmText" (& $msekText $totNow)) + (Fig "Aktiefonder" (& $msekText $flowsData.types.Aktiefonder[$li][0])) + "</dl>" +
    (Block "Per fondtyp" (Table @("Fondtyp", $lmText, "12 månader") $tRows) "section-gap") +
    '<p class="desc section-gap">Källa: Fondbolagens förening och Finansinspektionen. ' + (A "/#/sparande" "Se diagram och flöden per fond") + "</p>"
  Page "sparande/" "sparande" "Fondsparandet $lmText – vart spararnas pengar går | Fondinsyn" `
    ("Svenskarnas nettosparande i fonder var " + (BigSek ([double]$totNow * 1e6) -Sign) + " i $lmText. Insättningar och uttag per fondtyp, aktiefonder per inriktning och vilka fonder som växer mest.") `
    $defaultImg $content -Crumbs @("Fondsparandet", "sparande/")
  Write-Host "  fondsparandet: $lmText"
}

# ---------- Fondernas ägarandel (listan räknas i appen) ----------
$content = '<div class="page-head"><h1>Fondernas ägarandel</h1><p class="meta lead">Hur stor del av bolagen på Stockholmsbörsen och First North som svenska fonder äger tillsammans, ' +
  'och var fonderna ökade och minskade sin andel under ' + $QL + '.</p></div><p class="desc">' + (A "/#/agarandel" "Se listan med alla bolag") + '</p>'
Page "agarandel/" "agarandel" "Fondernas ägarandel – hur mycket fonderna äger av bolagen | Fondinsyn" `
  "Hur stor andel av svenska börsbolag som ägs av svenska fonder, vilka bolag fonderna äger mest av och var de ökade och minskade sin andel $QL." `
  $defaultImg $content -Crumbs @("Fondernas ägarandel", "agarandel/")

# ---------- Metodrapport (räknas i appen, här står en sammanfattning för sökmotorer) ----------
$content = '<div class="page-head"><h1>Metodrapport</h1><p class="meta lead">Hur Fondinsyn samlar in och räknar sin data: källor, nettoköp, splitjustering, fondflöden, ägarandel, signaler och backtest.</p></div>' +
  '<p class="desc">' + (A "/#/metod" "Läs metodrapporten") + '</p>'
Page "metod/" "metod" "Metodrapport – så räknar Fondinsyn | Fondinsyn" `
  "Källor, definitioner och begränsningar bakom Fondinsyn: hur fondernas nettoköp, ägarandel, fondflöden och insynshandel räknas ur Finansinspektionens data." `
  $defaultImg $content -Crumbs @("Metodrapport", "metod/")

# ---------- Integritet och villkor: /integritet/ ----------
$privacy = '<div class="page-head"><h1>Integritet och villkor</h1><p class="meta">Senast uppdaterad 22 oktober 2026</p></div>' +
  '<p class="lead">Fondinsyn sätter inga kakor, kräver inget konto och säljer inga uppgifter. Här beskrivs vilka uppgifter som ändå hanteras när du använder sajten, och vilka villkor som gäller för innehållet.</p>' +
  (Block "Vem ansvarar" ("<p>Fondinsyn drivs som ett privat projekt och är personuppgiftsansvarig för de uppgifter som beskrivs här. Frågor om dina uppgifter skickar du via " + (A "/#/kontakt" "kontaktsidan") + ".</p>") "section-gap") +
  (Block "Besöksstatistik" ("<p>Fondinsyn räknar besök med " + (A "https://www.goatcounter.com/help/privacy" "GoatCounter") + ", som inte använder kakor och inte sparar IP-adresser. " +
    "Det som registreras är vilken sida som visas, vilken sajt du kom ifrån, webbläsare, operativsystem, skärmstorlek och land. Uppgifterna kan inte knytas till dig som person och används bara för att se vilka delar av sajten som används.</p>") "section-gap") +
  (Block "Det som sparas i din webbläsare" ("<p>Vissa val sparas i din egen webbläsare (lokal lagring) så att sajten kommer ihåg dem nästa gång: mörkt eller ljust läge, valt kvartal, Sverige eller utland, om indexfonder ska tas bort, " +
    "dina bevakade aktier och fonder och det du lagt in i Min portfölj. Uppgifterna skickas aldrig till Fondinsyn eller någon annan, och du tar bort dem genom att rensa webbplatsdata i webbläsaren.</p>") "section-gap") +
  (Block "Villkor för innehållet" ("<p>Allt på Fondinsyn är information och inte investeringsrådgivning. Innehållet tar inte hänsyn till din ekonomi eller dina mål, och historiska affärer säger inget säkert om framtiden.</p>" +
    "<p>Uppgifterna kommer från Finansinspektionen, Riksbanken och Pensionsmyndigheten och bearbetas automatiskt av Fondinsyn. Källorna kan innehålla fel, och Fondinsyns uträkningar, till exempel nettoköp och vilken emittent en obligation hör till, kan bli fel. " +
    "Kontrollera därför viktiga uppgifter mot källan innan du fattar beslut. Fondinsyn ansvarar inte för förluster som uppstår när innehållet används.</p>" +
    "<p>Du får gärna använda och dela uppgifterna om du anger Fondinsyn och Finansinspektionen som källa. Se " + (A "/oppen-data/" "Data och API") + " för nedladdning.</p>") "section-gap")
Page "integritet/" "integritet" "Integritet och villkor | Fondinsyn" "Hur Fondinsyn hanterar uppgifter: inga kakor, besöksstatistik utan personuppgifter och vad som sparas i webbläsaren. Plus villkoren för innehållet." $defaultImg ('<div class="text-page">' + $privacy + '</div>') -Crumbs @("Integritet och villkor", "integritet/") -Keep

Page "oppen-data/" "data" "Data och API – ladda ner fonddata | Fondinsyn" "Var Fondinsyns data kommer ifrån, hur ofta den uppdateras och hur du laddar ner den som CSV eller JSON. Öppna data från Finansinspektionen." $defaultImg ('<div class="text-page">' + $odContent + '</div>') -Crumbs @("Data och API", "oppen-data/") -Keep
Write-Host "  öppen data: $($fileStocks.rows) aktier, $($fileFunds.rows) fonder, $($fileHold.rows) innehav"

# ---------- Startsidans moduler och marknadsremsan: data/front.json ----------
# En liten fil med det startsidan och remsan överst behöver, så att de inte hämtar de stora datafilerna.
$front = New-Object System.Collections.Generic.List[string]
$front.Add('"q":' + (J $Q) + ',"ql":' + (J $QL) + ',"net":' + [math]::Round([double]$tNet).ToString($Inv))
$mkt = $null
try { if (Test-Path (Join-Path $DataDir "rates-market.json")) { $mkt = ReadJson "rates-market.json" } } catch { }
if ($mkt) {
  $rs = foreach ($id in @("SECBREPOEFF", "SEGVB10YC", "SEMB5YCACOMB", "SEGVB2YC")) {
    $ser = $mkt.series.$id
    if (-not $ser -or -not $ser.points.Count) { continue }
    $pts = @($ser.points); $lp = $pts[-1]
    $yearAgoDate = ([datetime]::ParseExact([string]$lp[0], "yyyy-MM-dd", $Inv)).AddDays(-365).ToString("yyyy-MM-dd")
    $ya = @($pts | Where-Object { [string]$_[0] -le $yearAgoDate } | Select-Object -Last 1)
    $chg = if ($ya.Count) { [double]$lp[1] - [double]$ya[0][1] } else { $null }
    # De senaste 52 veckorna för en liten kurva
    $spark = (@($pts | Select-Object -Last 52 | ForEach-Object { ([double]$_[1]).ToString("0.###", $Inv) })) -join ","
    "[" + (J $id) + "," + (J $ser.label) + "," + ([double]$lp[1]).ToString("0.###", $Inv) + "," + (J ([string]$lp[0])) + "," + $(if ($null -eq $chg) { "null" } else { $chg.ToString("0.###", $Inv) }) + ",[" + $spark + "]]"
  }
  $front.Add('"rates":[' + (@($rs) -join ",") + "]")
  # Riksbankens beslut som börjar gälla om några dagar (se Get-PolicyDecision i build-rates.ps1)
  if ($mkt.next -and [string]$mkt.next.from -gt (Get-Date -Format "yyyy-MM-dd")) { $front.Add('"next":' + ($mkt.next | ConvertTo-Json -Compress)) }
}
if ($ratesLight) { $front.Add('"bonds":[' + [math]::Round([double]$ratesLight.totals[1]).ToString($Inv) + "," + [math]::Round([double]$ratesLight.totals[2]).ToString($Inv) + "]") }
if ($insider) {
  $since30 = (Get-Date).AddDays(-30).ToString("yyyy-MM-dd"); $since14 = (Get-Date).AddDays(-14).ToString("yyyy-MM-dd")
  $b30 = 0.0; $n30 = 0; $s30 = 0.0; $cb30 = 0.0; $cs30 = 0.0
  foreach ($r in $insider.rows) {
    if ([string]$r[0] -ge $since30 -and $null -ne $r[11]) {
      if ($r[7] -eq "Förvärv") { $b30 += [double]$r[11]; $n30++; if ($r[6]) { $cb30 += [double]$r[11] } }
      elseif ($r[7] -eq "Avyttring") { $s30 += [double]$r[11]; if ($r[6]) { $cs30 += [double]$r[11] } }
    }
  }
  $big = @($insider.rows | Where-Object { $_[7] -eq "Förvärv" -and $null -ne $_[11] -and [double]$_[11] -ge 1e6 -and [string]$_[1] -ge $since14 } | Sort-Object { -[double]$_[11] } | Select-Object -First 12)
  $bigJ = foreach ($r in $big) { "[" + (J $r[2]) + "," + (J $r[3]) + "," + (J (([string]$r[4]) -replace '\s+', ' ')) + "," + (J (([string]$r[5]) -replace '\s+', ' ')) + "," + [math]::Round([double]$r[11]).ToString($Inv) + "," + (J ([string]$r[0])) + "," + $(if ($r[6]) { "1" } else { "0" }) + "]" }
  $front.Add('"insider":{"buy30":' + [math]::Round($b30).ToString($Inv) + ',"sell30":' + [math]::Round($s30).ToString($Inv) + ',"close30":[' + [math]::Round($cb30).ToString($Inv) + ',' + [math]::Round($cs30).ToString($Inv) + '],"n30":' + $n30 + ',"top":[' + (@($bigJ) -join ",") + "]}")
}
if ($dBuy) {
  $dj = foreach ($x in @($dBuy | Sort-Object net -Descending | Select-Object -First 6)) { "[" + (J $x.s.name) + "," + (J $x.s.isin) + "," + [math]::Round([double]$x.s.flow).ToString($Inv) + "," + [math]::Round([double]$x.net).ToString($Inv) + "," + [math]::Round([double]$x.close).ToString($Inv) + "]" }
  $front.Add('"double":{"buy":' + $dBuy.Count + ',"sell":' + $dSell.Count + ',"top":[' + (@($dj) -join ",") + "]}")
}
try {
  $sh = ReadJson "shorts.json"
  $shTop = foreach ($a in @($sh.aggregate | Sort-Object { -[double]$_[2] } | Select-Object -First 6)) { "[" + (J $a[0]) + "," + (J $a[1]) + "," + ([double]$a[2]).ToString("0.##", $Inv) + "]" }
  $front.Add('"shorts":[' + (@($shTop) -join ",") + "]")
  # Där blankningen ökat mest de senaste 30 dagarna (procentenheter), för startsidan
  $shUp = foreach ($a in @($sh.aggregate | Where-Object { $_[1] -and $null -ne $_[4] -and [double]$_[4] -ge 0.1 } | Sort-Object { -[double]$_[4] } | Select-Object -First 5)) {
    "[" + (J $a[0]) + "," + (J $a[1]) + "," + ([double]$a[2]).ToString("0.##", $Inv) + "," + ([double]$a[4]).ToString("0.##", $Inv) + "]" }
  $front.Add('"shortsUp":[' + (@($shUp) -join ",") + "]")
} catch { }
# Spararnas nettosparande senaste månaden (data/flows.json från build-flows.ps1), i MSEK
try {
  if (Test-Path (Join-Path $DataDir "flows.json")) {
    $fl = ReadJson "flows.json"
    $fmo = @($fl.months); $ser = @($fl.types.TOTALT)
    for ($k = $fmo.Count - 1; $k -ge 0; $k--) { if ($null -ne $ser[$k]) { $front.Add('"savings":[' + (J ([string]$fmo[$k])) + "," + ([double]$ser[$k][0]).ToString("0.#", $Inv) + "]"); break } }
  }
} catch { }
$frontBuilt = Get-Date -Format "yyyy-MM-dd HH:mm"
$front.Add('"built":' + (J $frontBuilt))
Save "data/front.json" ("{" + ($front -join ",") + "}")

# Startsidan och 404
$introCont = @($cur.stocks | Where-Object { $_.price -and $null -ne $_.netFlow })
$introBuys = @($introCont | Where-Object { $_.flow -gt 0 } | Sort-Object flow -Descending)
$introSells = @($introCont | Where-Object { $_.flow -lt 0 } | Sort-Object flow)
# Samma ordning, markup och texter som viewOverview() i app.js (reportCard, quickLinks och aboutCard), så att startsidan
# ser likadan ut före och efter att appen har laddats. Ändra på båda ställena.
$repOpts = (@($index.quarters | ForEach-Object { '<a href="/rapport/' + (ReportSlug ([string]$_.id)) + '/">' + (QLabel ([string]$_.id)) + '</a>' })) -join " · "
$hmBuy = @($introBuys | Select-Object -First 5); $hmSell = @($introSells | Select-Object -First 5)
$hmMax = 1.0
if ($hmBuy.Count) { $hmMax = [double]$hmBuy[0].flow }
if ($hmSell.Count -and -[double]$hmSell[0].flow -gt $hmMax) { $hmMax = -[double]$hmSell[0].flow }
function HomeMovers($title, $rows, $kind) {
  $li = foreach ($s in $rows) {
    $w = [math]::Max(2.0, [math]::Abs([double]$s.flow) / $hmMax * 100)
    '<li><a href="' + (StockUrl $s) + '">' + (Esc $s.name) + '</a><span class="mv-bar ' + $kind + '"><i style="width:' + $w.ToString("0.0", $Inv) + '%"></i></span><span class="mv-v">' + (BigSek $s.flow -Sign) + '</span></li>'
  }
  return '<div class="mv-col"><h2 class="mv-h">' + $title + '</h2><ol class="mv-list">' + (@($li) -join "") + '</ol></div>'
}
function HomeTile($href, $title, $value, $desc) {
  return '<a class="ql" href="' + $href + '"><span class="ql-t">' + $title + '</span><span class="ql-v">' + $value + '</span><span class="ql-d">' + $desc + '</span></a>'
}
$hmSec = @{}
foreach ($s in $introCont) { if ($s.sector -and $s.sector -ne "Övrigt") { $hmSec[$s.sector] = [double]$hmSec[$s.sector] + $s.flow } }
$hmTop = @($hmSec.Keys | Sort-Object { $hmSec[$_] } -Descending)[0]
$hmShort = if ($sh) { @($sh.aggregate | Sort-Object { -[double]$_[2] })[0] } else { $null }
$hmNext = if ([int]$Q.Substring(5) -eq 4) { "Q1 " + ([int]$Q.Substring(0, 4) + 1) } else { "Q" + ([int]$Q.Substring(5) + 1) + " " + $Q.Substring(0, 4) }
$hmStamp = [regex]::Match($frontBuilt, '^\d{4}-(\d\d)-(\d\d) (.+)$')
$hmStampText = "" + [int]$hmStamp.Groups[2].Value + " " + @("jan", "feb", "mar", "apr", "maj", "jun", "jul", "aug", "sep", "okt", "nov", "dec")[[int]$hmStamp.Groups[1].Value - 1] + " " + $hmStamp.Groups[3].Value
$about = '<section class="about-card" aria-label="Om Fondinsyn"><div class="ac-text"><h2>Vad är Fondinsyn?</h2>' +
  '<p>Fondinsyn följer svenska aktier ur flera vinklar: vad fonderna köper och säljer, vad bolagens insiders gör, hur mycket som blankas och vad bolagen själva rapporterar. ' +
  'Fondernas affärer kommer från innehaven som fondbolagen rapporterar till Finansinspektionen varje kvartal. ' +
  'All data kommer från officiella källor. Gratis och oberoende. <a href="/#/om">Så fungerar det</a></p></div><dl class="ac-freq">' +
  '<div><dt>Fondernas innehav</dt><dd>Varje kvartal</dd><span>Finansinspektionen</span></div>' +
  '<div><dt>Insynshandel och blankning</dt><dd>Varje dag</dd><span>Finansinspektionen</span></div>' +
  '<div><dt>Fondsparandet</dt><dd>Varje månad</dd><span>Fondbolagens förening</span></div>' +
  $(if ($MakroOff) { '<div><dt>Fondernas avkastning</dt><dd>Varje vecka</dd><span>Pensionsmyndigheten</span></div></dl>' } else { '<div><dt>Räntor och avkastning</dt><dd>Dag och vecka</dd><span>Riksbanken, Pensionsmyndigheten</span></div></dl>' }) +
  '<p class="ac-stamp">Senast uppdaterad ' + $hmStampText + '</p></section>'
$intro = '<section class="rep-card" aria-label="Kvartalsrapporten"><div class="rc-top"><p class="kicker">Kvartalsrapporten för ' + $QL + ', svenska aktier</p>' +
  '<div class="rc-controls" role="group" aria-label="Välj kvartal och marknad"><select class="select-sm" id="repQ" aria-label="Kvartal">' +
  ((@($index.quarters | ForEach-Object { '<option value="' + (Esc ([string]$_.id)) + '"' + $(if ([string]$_.id -eq $Q) { ' selected' } else { '' }) + '>' + (QLabel ([string]$_.id)) + '</option>' })) -join "") + '</select>' +
  '<div class="seg" role="group" aria-label="Marknad i rapporten"><button type="button" class="seg-btn" data-rep-pick="se" aria-pressed="true">Sverige</button><button type="button" class="seg-btn" data-rep-pick="world" aria-pressed="false">Globalt</button></div></div></div>' +
  '<div class="rc-body"><div class="rc-main">' +
  '<a class="rc-title rc-web-link" href="/rapport/' + (ReportSlug $Q) + '/">' + (Esc (QuarterHeadline $introCont $introBuys $introSells)) + '</a>' +
  '<p class="rc-meta">Fonderna ' + $(if ($tNet -lt 0) { 'nettosålde' } else { 'nettoköpte' }) + ' svenska aktier för <b>' + (BigSek ([math]::Abs($tNet))) + '</b>. ' + (Num0 $tFunds) + $NB + 'fonder, innehaven den ' + $asOf + '.</p>' +
  '<span class="rc-go"><a class="btn btn-primary" id="repGo" href="/rapport/' + (ReportSlug $Q) + '/">Läs rapporten</a></span>' +
  '<p class="rc-next">' + $hmNext + ' läggs in automatiskt samma dag som Finansinspektionen publicerar det.</p></div>' +
  '<div class="rc-movers">' + (HomeMovers "Mest köpta" $hmBuy "pos") + (HomeMovers "Mest sålda" $hmSell "neg") + '</div></div></section>' +
  '<nav class="quick rail" aria-label="Genvägar">' +
  (HomeTile "/aktier/" "Aktier" (Colored $tNet (BigSek $tNet -Sign)) ("fondernas nettoköp i " + (Num0 $tHeld) + " svenska aktier")) +
  $(if ($hmTop -and $hmSec[$hmTop] -gt 0) { HomeTile ("/sektor/" + (Slug $hmTop) + "/") "Sektorer" (Esc $hmTop) ("mest köpta sektorn, " + (BigSek $hmSec[$hmTop] -Sign)) } else { "" }) +
  $(if ($insider) { HomeTile "/insyn/" "Insynshandel" (BigSek $b30) "insiders köp de senaste 30 dagarna" } else { HomeTile "/insyn/" "Insynshandel" "Insyn" "insiders köp och sälj i sina egna bolag" }) +
  $(if ($hmShort) { HomeTile "/blankning/" "Blankning" ((Fmt $hmShort[2] 1) + " %") ("mest blankad: " + (Esc ((Pretty $hmShort[0]) -replace '\s*\(publ\.?\)\s*$', '' -creplace '\s+AB$', ''))) } else { HomeTile "/blankning/" "Blankning" "Blankning" "vilka aktier som blankas" }) +
  (HomeTile "/rapport/" "Kvartalsrapporter" $QL "alla kvartal, som webbsida och PDF") +
  (HomeTile "/fonder/" "Fonder" (Num0 $infoById.Count) "fonder med innehav, avgifter och avkastning") + '</nav>' + $about
if ($WriteHome) {
  $cont = @($pageStocks | Where-Object { $null -ne $_.netFlow -and $_.price })
  $rowsB = NewList; foreach ($s in @($cont | Where-Object { $_.flow -gt 0 } | Sort-Object flow -Descending | Select-Object -First 15)) { $rowsB.Add(@((A (StockUrl $s) $s.name), (Colored $s.flow (Mkr $s.flow -Sign)), (Num0 $s.f2))) }
  $rowsS = NewList; foreach ($s in @($cont | Where-Object { $_.flow -lt 0 } | Sort-Object flow | Select-Object -First 15)) { $rowsS.Add(@((A (StockUrl $s) $s.name), (Colored $s.flow (Mkr $s.flow -Sign)), (Num0 $s.f2))) }
  $homeContent = '<h1 class="visually-hidden">Fondinsyn: vad svenska fonder köper och säljer</h1>' + $intro + '<div class="grid-2 section-gap">' + (Block "Störst nettoköp $QL" (Table @("Aktie", "Nettoköp (mkr)", "Fonder") $rowsB) "") +
    (Block "Störst nettosälj $QL" (Table @("Aktie", "Nettoköp (mkr)", "Fonder") $rowsS) "") + "</div>" +
    '<p class="desc section-gap"><a href="/rapport/' + (ReportSlug $Q) + '/">Kvartalsrapport ' + $QL + '</a> · <a href="/aktier/">Alla aktier</a> · <a href="/fonder/">Alla fonder</a> · <a href="/fondbolag/">Alla fondbolag</a> · <a href="/ordlista/">Ordlista</a></p>' +
    '<p class="desc">Alla kvartalsrapporter: ' + $repOpts + '</p>'
  # Webbplatsen och datan som dataset (syns i Google Dataset Search)
  $first = if ($hist) { [string]$hist.quarters[0] } else { $Q }
  $qEnd = @{ "1" = "03-31"; "2" = "06-30"; "3" = "09-30"; "4" = "12-31" }
  $homeLd = @(
    ('{"@context":"https://schema.org","@type":"WebSite","name":"Fondinsyn","url":' + (J ($BaseUrl + "/")) + ',"inLanguage":"sv-SE"}'),
    # Loggan som Google och Bing visar bredvid sajten i sökresultaten
    ('{"@context":"https://schema.org","@type":"Organization","name":"Fondinsyn","url":' + (J ($BaseUrl + "/")) + ',"logo":' + (J ($BaseUrl + "/assets/icon-512.png")) +
      ',"image":' + (J ($BaseUrl + "/og/fondinsyn.png")) + '}'),
    ('{"@context":"https://schema.org","@type":"Dataset","name":"Svenska fonders aktieinnehav per kvartal","description":' +
      (J ("Vilka aktier svenska värdepappersfonder äger, köper och säljer, kvartal för kvartal sedan " + $first.Substring(0, 4) +
        ". Bygger på fondinnehaven som fondbolagen rapporterar till Finansinspektionen, med avgifter, aktiv risk och förändringar per aktie, fond och fondbolag.")) +
      ',"url":' + (J ($BaseUrl + "/")) + ',"inLanguage":"sv","isAccessibleForFree":true,"spatialCoverage":"Sverige"' +
      ',"keywords":["fonder","fondinnehav","aktier","fondbolag","avgifter","Finansinspektionen"]' +
      ',"temporalCoverage":' + (J ($first.Substring(0, 4) + "-" + $qEnd[$first.Substring(5)] + "/" + $qMeta.curr)) +
      ',"dateModified":' + (J $qMeta.built) +
      ',"isBasedOn":"https://www.fi.se/sv/vara-register/fondinnehav/fondinnehav-per-kvartal/"' +
      ',"creator":{"@type":"Organization","name":"Fondinsyn","url":' + (J ($BaseUrl + "/")) + "}" +
      ',"distribution":[{"@type":"DataDownload","encodingFormat":"application/json","contentUrl":' + (J "$BaseUrl/data/$Q.json") + "}]}")
  )
  $homeTitle = [regex]::Match($tag.title, '<title>([^<]*)</title>').Groups[1].Value
  $homeDesc = [regex]::Match($tag.desc, 'content="([^"]*)"').Groups[1].Value
  Page "" "" ([System.Net.WebUtility]::HtmlDecode($homeTitle)) ([System.Net.WebUtility]::HtmlDecode($homeDesc)) $defaultImg $homeContent -Ld $homeLd
} else {
  $sitemap.Add($BaseUrl + "/")
}
Page "404.html" "finnsinte" "Sidan finns inte | Fondinsyn" "Sidan finns inte på Fondinsyn. Sök efter aktien eller fonden, eller gå till översikten." $defaultImg '<div class="page-head"><h1>Sidan finns inte</h1><p class="meta lead">Adressen kan vara felstavad, eller så har aktien eller fonden bytt namn. <a href="/">Till översikten</a></p></div>' -NoIndex

# ---------- Sitemap, robots.txt och adresslistan för Dela-knappen ----------

$sb = New-Object System.Text.StringBuilder
[void]$sb.Append('<?xml version="1.0" encoding="UTF-8"?>' + "`n" + '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">' + "`n")
# Sidor som byggs om med ny data varje dag (insynshandel, blankning, pressmeddelanden, räntor) får dagens datum,
# resten datumet då kvartalets data byggdes. Då läser sökmotorerna om de sidor som faktiskt ändrats.
$today = (Get-Date).ToString("yyyy-MM-dd")
$dailyRe = '^' + [regex]::Escape($BaseUrl) + '/((insyn|insyn-usa|insyn-finland|indexandringar|kassa|blankning|blankning-norden|blankare|aterkop|emissioner|flaggningar|flaggningar-usa|agare|bolagsrapporter|reaktioner|rantor|uppkop)/|lista/|$)'
foreach ($u in ($sitemap | Sort-Object -Unique)) {
  $mod = if ($u -match $dailyRe) { $today } else { $qMeta.built }
  [void]$sb.Append("<url><loc>" + (Esc $u) + "</loc><lastmod>" + $mod + "</lastmod></url>`n")
}
[void]$sb.Append("</urlset>`n")
Save "sitemap.xml" $sb.ToString()
Save "robots.txt" ("User-agent: *`nAllow: /`n`nSitemap: $BaseUrl/sitemap.xml`n")

$map = @()
$map += '"aktie":{' + ((@($pageStocks | ForEach-Object { (J $_.isin) + ":" + (J $_.slug) })) -join ",") + "}"
$map += '"fond":{' + ((@($infos | ForEach-Object { (J $_.id) + ":" + (J $_.slug) })) -join ",") + "}"
$map += '"fondbolag":{' + ((@($coList | ForEach-Object { (J $_.name) + ":" + (J $_.slug) })) -join ",") + "}"
# Aktiesidor som har ett insynsarkiv (data/insyn/<isin>.json), så att appen inte frågar efter filer som saknas
$map += '"insyn":[' + ((@($pageStocks | Where-Object { $insynArchive -and $insynArchive.ContainsKey($_.isin) } | ForEach-Object { J $_.isin })) -join ",") + "]"
Save "data/pages.json" ("{" + ($map -join ",") + "}")
Write-Host "  sitemap med $($sitemap.Count) adresser"

# ---------- SVG till PNG ----------

if ($HasRsvg) {
  $svgs = @(Get-ChildItem (Join-Path $Site "og") -Filter *.svg | ForEach-Object { $_.FullName })
  Write-Host "  ritar $($svgs.Count) delningsbilder"
  if ($PSVersionTable.PSVersion.Major -ge 7) {
    $svgs | ForEach-Object -ThrottleLimit 8 -Parallel {
      & rsvg-convert -w 1200 -h 630 -b white -o ($_ -replace '\.svg$', '.png') $_
      if ($LASTEXITCODE -eq 0) { Remove-Item $_ }
    }
  } else {
    foreach ($p in $svgs) {
      & rsvg-convert -w 1200 -h 630 -b white -o ($p -replace '\.svg$', '.png') $p
      if ($LASTEXITCODE -eq 0) { Remove-Item $p }
    }
  }
  $left = @(Get-ChildItem (Join-Path $Site "og") -Filter *.svg).Count
  if ($left) { Write-Host "  varning: $left bilder kunde inte göras om till PNG" }
} else {
  Write-Host "  rsvg-convert saknas, delningsbilderna sparas bara som SVG"
}
Write-Host "Sidor klara."
