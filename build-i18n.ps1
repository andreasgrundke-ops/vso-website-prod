#Requires -Version 7
# ============================================================================
# build-i18n.ps1 – Generiert statische Sprach-Subdirs aus DE-Master
#
# Version: 1.1.0  (2026-11-26)  – JSON-LD je Sprache (FAQPage, Beschreibung),
#                                  Titel/Description ohne "tax specialist"
#          1.0.0  (2026-05-02)
# Autor:   Andreas Grundke – Grundke IT-Service
#
# Funktionsweise:
#   - Liest website/index.html (DE-Master)
#   - Extrahiert translations-Objekt aus dem JS-Block
#   - Pro non-DE Sprache (en/pl/hr):
#       1. Setzt <html lang>
#       2. Setzt canonical, og:url, og:locale auf Sub-URL
#       3. Ersetzt title + meta description (hardcoded pro Sprache)
#       4. Ersetzt alle data-i18n="key">…</tag> mit übersetztem Inhalt
#       5. Stellt Lang-Switcher .act-Klasse korrekt
#       6. Macht relative Pfade (assets/, impressum.html, etc.) absolut
#   - Schreibt nach website/{en|pl|hr}/index.html
#
# Aufruf (aus website/-Ordner):
#   pwsh .\build-i18n.ps1   (PowerShell 7; 5.1 liest index.html ohne BOM als ANSI)
# ============================================================================

$ErrorActionPreference = 'Stop'
Set-Location -Path $PSScriptRoot

$src = 'index.html'
if (-not (Test-Path $src)) { Write-Host "FEHLER: $src nicht gefunden" -ForegroundColor Red; exit 1 }

# ---------- Title + Description pro Sprache (hardcoded) ----------
# 2026-11-26: Berufsrecht (StBerG) – keine Bezeichnung, die nach Steuerberatung klingt.
# Buchhaltung und Lohn stehen vorn, die Qualifikation heißt immer "Steuerfachwirtin (IHK)".
$titleByLang = @{
  en = "Violetta Schröer – Accounting & Payroll Services Grasbrunn near Munich · Steuerfachwirtin (IHK)"
  pl = "Violetta Schröer – Księgowość i płace Grasbrunn k. Monachium · Steuerfachwirtin (IHK)"
  hr = "Violetta Schröer – Knjigovodstvo i obračun plaća Grasbrunn kraj Münchena · Steuerfachwirtin (IHK)"
}
$descByLang = @{
  en = "Accounting and payroll in Grasbrunn near Munich: bookkeeping, payroll, construction wages (SOKA-BAU) and office services. Violetta Schröer, Steuerfachwirtin (IHK), over 20 years of experience. DE/EN/PL/HR."
  pl = "Księgowość i płace w Grasbrunn k. Monachium: księgowość bieżąca, płace, płace budowlane (SOKA-BAU) i usługi biurowe. Violetta Schröer, Steuerfachwirtin (IHK), ponad 20 lat doświadczenia. DE/EN/PL/HR."
  hr = "Knjigovodstvo i plaće u Grasbrunnu kraj Münchena: tekuće knjigovodstvo, plaće, građevinske plaće (SOKA-BAU) i uredske usluge. Violetta Schröer, Steuerfachwirtin (IHK), više od 20 godina iskustva. DE/EN/PL/HR."
}
$ogLocaleByLang = @{ en = 'en_US'; pl = 'pl_PL'; hr = 'hr_HR' }

# ---------- JSON-LD pro Sprache (2026-11-26) ----------
# Beschreibung im Business-Schema; FAQPage wird aus den übersetzten faqN_q/faqN_a gebaut.
$bizDescDe = 'Steuerfachwirtin in Grasbrunn bei München. Persönliche Finanzbuchhaltung, Lohnbuchhaltung, Baulöhne und Büroservice für KMU, Handwerk und Selbstständige. Mehrsprachig DE/EN/PL/HR.'
$bizDescByLang = @{
  en = "Steuerfachwirtin (IHK) in Grasbrunn near Munich. Personal financial accounting, payroll, construction wages and office services for SMBs, trades and the self-employed. Multilingual DE/EN/PL/HR."
  pl = "Steuerfachwirtin (IHK) w Grasbrunn k. Monachium. Osobista księgowość finansowa, płace, płace budowlane i usługi biurowe dla MŚP, rzemiosła i osób samozatrudnionych. Wielojęzycznie DE/EN/PL/HR."
  hr = "Steuerfachwirtin (IHK) u Grasbrunnu kraj Münchena. Osobno financijsko knjigovodstvo, obračun plaća, građevinske plaće i uredske usluge za MSP, obrte i samozaposlene. Višejezično DE/EN/PL/HR."
}

function New-FaqJsonLd([hashtable]$t, [string]$lang) {
  $items = @()
  for ($i = 1; $i -le 20; $i++) {
    if (-not $t.ContainsKey("faq${i}_q") -or -not $t.ContainsKey("faq${i}_a")) { continue }
    $items += [ordered]@{
      '@type' = 'Question'
      name    = $t["faq${i}_q"]
      acceptedAnswer = [ordered]@{ '@type' = 'Answer'; text = $t["faq${i}_a"] }
    }
  }
  if ($items.Count -eq 0) { throw "Keine FAQ-Texte fuer Sprache '$lang' gefunden" }
  $obj = [ordered]@{
    '@context'  = 'https://schema.org'
    '@type'     = 'FAQPage'
    inLanguage  = $lang
    mainEntity  = $items
  }
  # "<" escapen, damit nie ein "</script>" im Block landen kann
  $json = ($obj | ConvertTo-Json -Depth 6) -replace '<', '\u003c'
  return "<script type=""application/ld+json"">`r`n$json`r`n</script>"
}

# ---------- Master einlesen ----------
$master = Get-Content $src -Raw

# ---------- Translations extrahieren aus dem JS-Block ----------
# Strategie: finde "  en: { … }," Block, dann key:"value" pro Zeile
function Extract-LangBlock([string]$content, [string]$lang) {
  # Pattern: "lang: {" ... "  }," oder "  }" am Ende
  $pattern = "(?ms)\b" + $lang + ":\s*\{(.+?)\}\s*[,}]"
  $m = [regex]::Match($content, $pattern)
  if (-not $m.Success) { Write-Host "Kein Block fuer Sprache '$lang' gefunden" -ForegroundColor Yellow; return @{} }
  return $m.Groups[1].Value
}

function Parse-Translations([string]$block) {
  # key:"value" – value kann \" enthalten
  $h = @{}
  $rx = [regex]'(?ms)\b(\w+)\s*:\s*"((?:[^"\\]|\\.)*)"'
  foreach ($m in $rx.Matches($block)) {
    $key = $m.Groups[1].Value
    $val = $m.Groups[2].Value
    # Unescape JS string escapes
    $val = $val -replace '\\"', '"'
    $val = $val -replace "\\\\", '\'
    $val = $val -replace '\\n', "`n"
    $h[$key] = $val
  }
  return $h
}

$translations = @{}
foreach ($lang in 'en','pl','hr') {
  $block = Extract-LangBlock $master $lang
  $translations[$lang] = Parse-Translations $block
  Write-Host "Sprache '$lang': $($translations[$lang].Count) Keys extrahiert"
}

# ---------- Pro Sprache HTML generieren ----------
foreach ($lang in 'en','pl','hr') {
  $c = $master

  # 1) <html lang>
  $c = $c -replace '<html lang="de">', "<html lang=""$lang"">"

  # 2) canonical (nur erste Stelle, sicher mit Backreference)
  $c = $c -replace '<link rel="canonical" href="https://schroeer-office\.de/"\s*/>', "<link rel=""canonical"" href=""https://schroeer-office.de/$lang/""/>"

  # 3) og:url
  $c = $c -replace '<meta property="og:url" content="https://schroeer-office\.de/"\s*/>', "<meta property=""og:url"" content=""https://schroeer-office.de/$lang/""/>"

  # 4) og:locale
  $c = $c -replace '<meta property="og:locale" content="de_DE"\s*/>', "<meta property=""og:locale"" content=""$($ogLocaleByLang[$lang])""/>"

  # 5) Title
  $newTitle = $titleByLang[$lang]
  $c = [regex]::Replace($c, '<title>[^<]+</title>', "<title>$newTitle</title>", 'IgnoreCase')

  # 6) meta description (Haupt-description, nicht og:description)
  $newDesc = $descByLang[$lang]
  $c = [regex]::Replace($c, '(<meta name="description" content=")[^"]+(")', "`$1$newDesc`$2")
  $c = [regex]::Replace($c, '(<meta property="og:title" content=")[^"]+(")', "`$1$newTitle`$2")
  $c = [regex]::Replace($c, '(<meta property="og:description" content=")[^"]+(")', "`$1$newDesc`$2")

  # 6b) JSON-LD: Business-Beschreibung übersetzen, FAQPage aus den Übersetzungen neu bauen
  if (-not $c.Contains($bizDescDe)) { throw "Business-Beschreibung im JSON-LD nicht gefunden – `$bizDescDe an index.html angleichen" }
  $c = $c.Replace($bizDescDe, $bizDescByLang[$lang])
  $faqRx = [regex]'(?s)<script type="application/ld\+json">\s*\{\s*"@context": "https://schema\.org",\s*"@type": "FAQPage".*?</script>'
  if (-not $faqRx.IsMatch($c)) { throw "FAQPage-JSON-LD in index.html nicht gefunden" }
  $faqBlock = New-FaqJsonLd $translations[$lang] $lang
  $c = $faqRx.Replace($c, { param($m) $faqBlock }, 1)

  # 7) Lang-Switcher: act umsetzen
  # DE: 'class="act" ' raus
  $c = $c -replace 'href="/" data-lang="de" class="act" ', 'href="/" data-lang="de" '
  # Aktuelle Sprache: act rein
  $c = $c -replace "href=""/$lang/"" data-lang=""$lang"" hreflang=""$lang""", "href=""/$lang/"" data-lang=""$lang"" class=""act"" hreflang=""$lang"""

  # 8) data-i18n Replacements
  # Pattern: data-i18n="key">CONTENT</tag>
  # CONTENT kann auch "« … » enthalten, aber kein < (weil dann kein TextNode)
  foreach ($key in $translations[$lang].Keys) {
    $val = $translations[$lang][$key]
    # HTML-escape minimal (nur &)
    $valEscaped = $val -replace '&(?!\w+;)', '&amp;'
    $pattern = '(data-i18n="' + [regex]::Escape($key) + '">)[^<]*'
    $c = [regex]::Replace($c, $pattern, "`${1}$valEscaped")
  }

  # 8b) data-i18n-alt: Alt-Text je Sprache (Bilder tragen data-i18n-alt="key" alt="...")
  foreach ($key in $translations[$lang].Keys) {
    $valAlt = ($translations[$lang][$key] -replace '&', '&amp;') -replace '"', '&quot;'
    $patternAlt = '(data-i18n-alt="' + [regex]::Escape($key) + '" alt=")[^"]*'
    $c = [regex]::Replace($c, $patternAlt, "`${1}$valAlt")
  }

  # 8c) Kontrolle: jedes data-i18n-alt muss einen Alt-Text aus den Uebersetzungen bekommen haben
  $altGesamt = ([regex]::Matches($c, 'data-i18n-alt="')).Count
  $altErsetzt = 0
  foreach ($m in [regex]::Matches($c, 'data-i18n-alt="([^"]+)" alt="([^"]*)"')) {
    $erwartet = ($translations[$lang][$m.Groups[1].Value] -replace '&', '&amp;') -replace '"', '&quot;'
    if ($m.Groups[2].Value -ceq $erwartet) { $altErsetzt++ }
  }
  if ($altGesamt -eq 0 -or $altErsetzt -ne $altGesamt) { throw "data-i18n-alt: $altErsetzt von $altGesamt Alt-Texten ersetzt ($lang)" }

  # 9) Relative Pfade absolut machen (wegen Subdir-Verschachtelung)
  # Ersetzung in einfachen Anführungszeichen: "$3" in doppelten wurde von PowerShell als
  # (leere) Variable gelesen – bis 26.11.2026 zeigten CSS/JS/Bilder daher auf /css/… (404).
  $c = $c -replace '(\s)(src|href)="assets/', '$1$2="/assets/'
  # Inline-Hintergrundbilder: url('assets/...') zeigt im Subdir sonst auf /en/assets/... (404)
  $c = $c -replace "url\('assets/", "url('/assets/"
  $c = $c -replace '(href)="(impressum\.html|datenschutz\.html|visitenkarte\.html)(#[^"]*)?"', '$1="/$2$3"'

  # 10) Output schreiben
  $outDir = Join-Path $PSScriptRoot $lang
  if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
  $outFile = Join-Path $outDir 'index.html'
  Set-Content -Path $outFile -Value $c -NoNewline -Encoding UTF8

  $size = (Get-Item $outFile).Length
  Write-Host ("✓ {0}/index.html geschrieben ({1} bytes)" -f $lang, $size)
}

Write-Host ""
Write-Host "Fertig. Sprach-Subdirs:"
Get-ChildItem -Directory $PSScriptRoot | Where-Object { $_.Name -in 'en','pl','hr' } | ForEach-Object {
  Write-Host "  /$($_.Name)/index.html"
}
