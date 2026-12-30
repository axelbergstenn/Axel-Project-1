# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Fondinsyn (www.fondinsyn.se) är en statisk sajt på GitHub Pages som visar vad svenska fonder köper och säljer. Repot heter axelbergstenn/Axel-Project-1 på GitHub. Ägaren skriver på svenska; svara på svenska och skriv kodkommentarer och commit-meddelanden på svenska, som resten av repot.

## Kommandon

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/serve.ps1     # lokal server på http://localhost:8765 (launch.json: "fondfloden")
node --check site/assets/app.js                                          # syntaxkontroll efter varje JS-ändring
pwsh scripts/build-data.ps1 -History 1 -HistoryQuarters 2                # snabb lokal databyggnad (FI-zippar cachas i .cache/)
powershell -File scripts/build-pages.ps1 -WriteHome                      # statiska sidor, sitemap, delningsbilder (körs efter versionsnumret i CI)
py scripts/build-companies.py --raw-cache .cache/bolag --only SE0000115446   # "Känn bolaget" för ett bolag
py scripts/build-us-companies.py --raw-cache .cache/sec --only US5949181045   # samma för ett amerikanskt bolag (SEC)
CHROME=... PYTHON=py bash scripts/smoke-test.sh site                     # röktestet som stoppar publicering
```

- Lokalt finns Windows PowerShell 5.1 (CI kör pwsh 7). Python heter `py`, inte `python3`; kör `py`, inte `py -I`, eftersom pypdfium2 ligger i användarens site-packages. Sätt `PYTHONIOENCODING=utf-8`.
- Det finns inga enhetstester. Verifiering sker i webbläsaren: ladda om förhandsvisningen, läs konsolfel och `data-js-error` på `<html>`, och kontrollera att `document.documentElement.scrollWidth` inte är större än fönstret (ingen sidledsscroll).

## Arkitektur

**Publicering.** `.github/workflows/update.yml` körs 05, 11 och 17 UTC, vid push till `main` och manuellt. Datastegen körs i ordning: build-data → build-cash → build-rates → build-shares → build-companies → build-us-companies → build-us-insider → build-13f → build-riksgalden → build-us-owners → build-macro → build-nordic-shorts → build-fi-insider → build-index-changes → build-flows → build-shorts → build-insider → build-flags → build-owners → build-perf → validate-data. Sedan committas `site/data` och `data`, versionsnumret sätts (`__VERSION__` i index.html och app.js), därefter körs build-pages, PDF:erna byggs, röktestet körs och `site/` publiceras. Körningarna 11 och 17 (`MIDDAY=true`) hoppar över nyhetsbrev, bevakningsmejl, release, PDF och IndexNow. Datakommittar kommer från github-actions-boten, så `git pull --rebase` före push.

**Committad eller genererad data.** Kvartalsfiler (`site/data/<Q>.json`, `<Q>-rates*.json`) och `site/data/bolag/` committas. Allt som ändras dagligen och alla sidor som byggs av build-pages är gitignorerade (se `.gitignore`); ändra dem inte för hand.

**Klienten.** `site/assets/app.js` är en enda IIFE utan beroenden.
- Hash-routing: `route()` och `render()` väljer en `view*()`-funktion per sida, och `body[data-page]` sätts per sida.
- Vyerna bygger HTML som strängar. Ett `"` i fel citatnivå förstör hela sajten tyst, så kör `node --check`. Funktionsnamn måste vara unika: en andra `function` eller `var` med samma namn skriver tyst över den första, och det ser `node --check` inte.
- Data laddas lat via `need(key, fn)`, och `render()` körs om när den kommit.
- Diagram registreras med `chart(draw)` och ritas efter att HTML:en satts in, med `FFCharts` i `charts.js` (SVG, färger från CSS-klasser).
- Händelser hanteras centralt med delegering på `document`, till exempel `data-rep-pick` och `id="repQ"`.
- Mjuk omritning: vyerna bygger hela sidan som HTML, men `paint()` byter bara ut det som ändrats när samma sida ritas om. Rita därför alltid om med `redraw()` efter ett klick (`redraw(true)` när diagrammen inte påverkas), aldrig med `innerHTML` och `scrollTo`. Rader känns igen på sin länk. Ett kort med egna reglage som räknar om sig själv byts som helhet (`dcf-card` i `patchNode`). En vald rubrik, flik eller knapp får inte bli bredare (`-webkit-text-stroke` i stället för fetare snitt).
- Aktie- och fondsidor som är färdigbyggda ligger kvar tills det som hämtas har kommit (`holdStatic()`, högst 1,2 sekunder), så att allt byts i ett steg och inget trycks nedåt.
- **Makro är avstängd tills vidare** (december 2026) med `<html data-off="rantor">` i index.html. Ta bort `data-off` så kommer sidan, menyvalet, räntorna i remsan, källorna och sökträffen tillbaka, både i appen (`OFF`) och i build-pages (`$OffPages`). Länkar till sidan i index.html märks med `data-part="rantor"`. Datahämtningen (build-rates, build-riksgalden, build-macro) ska fortsätta, annars får historiken luckor.
- Inget får hoppa när sidan laddas: vilka sidor som har raden under menyn och marknadsvalet står i `FF_BAR` i index.html, laddningsläget har sidhuvudets mått, och de färdigbyggda sidorna skriver samma sidhuvud som appen (`PageHead` i build-pages.ps1). Startsidans förifyllda innehåll (`$intro`, bara med `-WriteHome`) har samma ordning och texter som `viewOverview()`: bandet, genvägarna och rutan om sajten.
- Stora filer som bara behövs långt ner på en sida hämtas när man scrollar nära: lägg `<div data-lazy="namn">` och en laddare i `LAZY` (som historiken på startsidan).
- Länkar till externa källor (pressmeddelanden, SEC, bolagens webbplatser) skrivs med `safeUrl()`, MFN-sökvägar med `mfnHref()`; aldrig bara `esc()`.
- Menyraden: Översikt, Aktier, Fonder, Makro (sidan `#/rantor`: räntorna, inflationen, kronan och statens lån; avstängd, se ovan), Rapporter och Om. Aktier och Fonder fälls ut i spalter (`cols` i `SECTIONS`: Aktierna, Ägarna, Affärer; Fonderna, Sparandet och avgifterna), Om som en lista. Insynshandeln i Finland och USA (`#/insyn-finland`, `#/insyn-usa`) är samma menyval som Insynshandel, med ett val Sverige/Finland/USA på sidan; likadant Blankning (Sverige/Norden) och Stora ägare (Sverige/USA). Sidorna i `SECTIONS` (`DD_SECTIONS`, beskrivningar ur menyn eller `DD_DESC`). På mobilen visas samma sidor som en rullgardin överst på sidan.

**Statiska sidor.** `scripts/build-pages.ps1` skapar en sida per aktie, fond, fondbolag och så vidare utifrån `site/index.html` (med `<base href="/">`), plus sitemap, RSS, delningsbilder (SVG→PNG med rsvg-convert) och sökdata. Appen tar över sidan när den laddats; `body[data-route]` talar om vilken vy den ska rita. Sidor med `data-keep` (ordlistan, rapportlistan, sektorsidorna `/sektor/` och rapporterna på engelska `/en/`) ritas inte om av appen. Kör inte `-WriteHome` lokalt utan att återställa `site/index.html` efteråt, eftersom den skriver in startsidan i mallen.

**Nyheter, återköp och nyemissioner** (`scripts/build-news.py`): bolagens pressmeddelanden ur MFN:s nyhetsflöde (HTML), med etikett efter rubriken. Återköpsbelopp läses ur dagstabellerna och sparas bara när antal × snittpris stämmer med beloppet. Läget i `data/news-state.json` (120 dagar); `--reparse` läser om ur `.cache/mfn`.

**Stora ägare** (`scripts/build-flags.py`): flaggningar ur FI:s flaggningsregister. Senaste numret läses ur RSS-flödet `finanscentralen.fi.se/search/rss/rss.aspx`, sedan hämtas varje `EditFlagging.aspx?id=N` (högst 600 per körning, en per sekund). Ett års flaggningar och läget (`hi`, `lo`) committas i `site/data/flags.json`; `flags-latest.json` (14 dagar, startsidan) är gitignorerad. `--back N` läser bakåt. Sidan `#/flaggningar` och avsnittet Stora ägare på aktiesidan.

**Vem äger börsen** (`scripts/build-owners.py`): SCB:s aktieägarstatistik (PxWeb, FM0201) och Euroclear Swedens kvartalsstatistik (PDF:er via Cisions nyhetsrum, läses med pypdfium2). Committas i `site/data/owners.json`; lästa pressmeddelanden sparas i `euroclear.done`. Euroclear räknar aktieägare per bolag, inte per aktieslag. Sidan `#/agare`, "Spararna mot fonderna" på startsidan och raden Spararna på aktiesidan.

**USA: insynshandel och storförvaltarna.** `scripts/build-us-insider.py` läser SEC:s dagliga index och Form 4 för bolagen i `site/data/bolag/US*.json` (bara köp och sälj på marknaden, kod P och S; emittentens CIK kontrolleras eftersom indexet även listar ägarens). Läget i `data/us-insider-state.json`, ut `site/data/us-insider.json` (gitignorerad). `scripts/build-13f.py` läser 13F för förvaltarna i `MANAGERS` (två perioder, läget i `data/13f-state.json`, ut `site/data/13f.json`). För amerikanska aktier är tecken 3–11 i ISIN CUSIP-numret. Splittar och bolagshändelser (nytt aktienummer) känns igen på indexjättarnas innehav och räknas inte som köp eller sälj; tabeller som inte stämmer med försättsbladets `tableEntryTotal` hoppas över. Sidorna `#/insyn-usa`, `#/storforvaltare` och `#/storforvaltare/<id>`.

**Statens upplåning** (`scripts/build-riksgalden.py`): statsskulden ur SCB (OE0202), auktionsresultaten och statslåneräntan ur Riksgäldens HTML-sidor (Crawl-delay 2). Riksgälden visar bara de senaste auktionerna, så historiken byggs upp i `site/data/riksgalden.json` (committad). Avsnitten längst ner på `#/rantor`.

**Stora ägare i USA** (`scripts/build-us-owners.py`): Schedule 13D och 13G ur SEC:s dagliga index för bolagen i `site/data/bolag/US*.json`; XML-delen läses (emittentens CIK kontrolleras). Läget i `data/us-owners-state.json` (committat, 400 dagar), ut `site/data/us-owners.json` (gitignorerad). Sidan `#/flaggningar-usa` (Sverige/USA-valet på Stora ägare) och avsnittet på amerikanska aktiesidor.

**Inflationen och kronan** (`scripts/build-macro.py`): KPIF, KPIF exkl. energi och KPI ur SCB (PR0101), KIX, EUR och USD ur Riksbankens SWEA-API (15 sekunder mellan anropen, väntar vid 429). Behåller förra hämtningen per del om en källa inte svarar. `site/data/macro.json` (committad), avsnitten Inflationen och Kronan på `#/rantor`.

**Blankning i Norden** (`scripts/build-nordic-shorts.py`): Norges Finanstilsynet (SSR-API:t, positioner från 0,5 % med historik), Finlands Finanssivalvonta (DataTables-POST, `current` och `all`) och Danmarks Finanstilsynet (HTML-tabellen med sammanlagd blankning, utan blankare och historik). Varje land behåller förra hämtningen om källan inte svarar. Danmarks historik byggs upp i den committade `site/data/shorts-nordic.json`. Sidan `#/blankning-norden` (Sverige/Norden-valet på Blankning) och avsnittet på nordiska aktiesidor.

**Insynshandel i Finland** (`scripts/build-fi-insider.py`): Nasdaqs nyhetsflöde (Managers' Transactions, Helsingfors), där finska bolag skriver anmälan i en gemensam mall i texten. Bara köp och sälj av aktier, och bara när delaffärerna summerar till anmälans antal och snittkurs och kursen ligger nära FI:s kvartalskurs. Köp och sälj av samma antal till samma kurs samma dag (överföringar mellan närstående) tas bort. Danska och norska bolag bifogar anmälan som PDF i många olika utformningar och tas inte med. Läget i `data/fi-insider-state.json` (committat, 120 dagar), ut `site/data/insider-fi.json` (gitignorerad). Sidan `#/insyn-finland` (Sverige/Finland/USA-valet på Insynshandel) och avsnittet på finska aktiesidor.

**Fondernas kassa** (`scripts/build-cash.py`): `Likvida_medel` delat med `Fondförmögenhet` per fond, ur FI:s zippar i `.cache/`. Bara aktiva aktiefonder: minst 85 % av placeringarna i aktier, minst 50 mkr, högst 60 % kassa, inte indexfonder (namnet), inte indexnära (aktiv risk under 1) och inte AP7. Sverigefonder har minst 80 % av aktierna i svenska bolag. Kvartal som inte finns i `.cache` behålls ur förra filen. `site/data/cash.json` (committad, skrivs bara om när siffrorna ändras). Sidan `#/kassa`.

**Indexändringar** (`scripts/build-index-changes.py`): Nasdaqs besked om halvårsöversynerna av OMXS30 och OMX Stockholm Benchmark, lästa ur Mondo Visione (förutsägbar adress med datum, Crawl-delay 10; Nasdaqs egen webbplats och GlobeNewswire stänger ute hämtningar, och indexvikterna är licensierade). Skriptet provar adresserna 14 maj–3 juni och 14 november–3 december; `--url` läser ett besked direkt. Översynerna i `data/index-reviews.json` (committad), kortnamn → ISIN via `shares.json` och namnen i kvartalsfilerna. Indexfondernas köp och sälj ur kvartalet då ändringen gällde (fonder med indexet som jämförelseindex och aktiv risk högst 0,8). Ut `site/data/index-changes.json` (gitignorerad). Sidan `#/indexandringar` och raden Index på aktiesidan.

**Bolagens rapporter och börslistorna** (`scripts/build-stocklists.py`): samlar senaste kvartalsrapporten, nästa rapportdatum och börslistan (Large/Mid/Small Cap, First North enligt MFN) ur `site/data/bolag/` till `site/data/stocklist.json`. Sidorna `#/bolagsrapporter` och `#/lista/<lista>`.

**"Känn bolaget"** (`scripts/build-companies.py`).
- Källor: endast bolagens egna rapporter. Det är MFN (mfn.se) och ESEF-årsredovisningar via filings.xbrl.org. **Använd aldrig Wikipedia eller Wikidata.**
- Kvartalssiffror läses ur rapport-PDF:erna med pypdfium2 och sparas bara om pressmeddelandet eller årsomsättningen bekräftar dem.
- MFN:s robots.txt förbjuder `*.json`, så använd HTML-sidorna.
- Höj `INTERIM_VERSION` eller `PARSER_VERSION` för att läsa om allt. Läget sparas i `data/bolag-state.json`.
- Branschens nyckeltal (`kpi_figures`, `kpi_doc`; `kpiCard` i app.js) väljs efter MFN:s bransch (`KPI_GROUPS`) och sparas bara när nyckeltalstabellen och texten säger samma sak, eller, för produktion och priser, när nästa rapport har samma tal som jämförelse. Höj `KPI_VERSION` för att läsa om dem. Brutna räkenskapsår ("Q1 2026/2027") får sin period ur pressmeddelandets datum (`text_period`).
- Om hämtningen slutar fungera öppnas ett ärende på GitHub (`scripts/company-alarm.sh`).
- Samma larm finns för flaggningarna, ägarstatistiken, insynshandeln i USA, 13F, Riksgälden, 13D/13G, inflationen/kronan, blankningen i Norden, insynshandeln i Finland, fondernas kassa och indexändringarna: `scripts/source-health.py <källa>` kontrollerar att filen finns och inte är för gammal.
- Amerikanska aktier (`scripts/build-us-companies.py`): bolagens rapporter till SEC (10-Q, 10-K och resultatbesked i 8-K) via data.sec.gov, i samma format i `site/data/bolag/<ISIN>.json` (med `src: "sec"`). SEC kräver User-Agent med kontaktadress (axelsfondfloden@gmail.com) och högst 10 anrop per sekund; skriptet gör högst två. De största innehaven först, högst 60 bolag per körning. Läget sparas i `data/sec-state.json`. build-companies.py tar bara bort svenska filer i `bolag/`.

## Design

Ägarens designregler finns i `CLAUDEwebdesign copy.md` (ligger bara lokalt). Viktigast:

- **Grundstil:** skogsgrön och SEB-inspirerad.
  - I ljust läge en sval, neutral grå bakgrund (`--canvas` #f4f6f9, som runt ett Word-dokument, inte beige eller grönaktig) med vita ytor ovanpå. Kort har tunna kanter och inga skuggor.
  - Skogsgrönt (`--navy` #0c2e23, `--brand` #0e6b4e) är enda accentfärgen.
  - Överst ligger en skogsgrön marknadsremsa. Varje sidas huvud (`.page-head`, flikar och nyckeltal direkt efter) är ett vitt band i full bredd, målat med `border-image` med utfall så att sidan inte blir bredare.
  - Startsidan börjar med kvartalets rubrik som ett skogsgrönt band i full bredd (`.rep-card` och `.quick.rail`), med kvartalets största köp och sälj som staplar och Kvartal-symbolen svagt i bakgrunden.
  - Avsnitt börjar med en tunn mörk linje (`--rule`) ovanför rubriken. Undvik grå rutor inuti vita kort: använd spalter med tunna linjer.
- **Upp är blått (`--pos`) och ner rött (`--neg`), aldrig grönt för upp.**
- **Typsnitt:** rubriker och stora tal i Schibsted Grotesk med proportionella siffror, text och tabeller i Inter Tight. Båda ligger på sajten själv i `site/assets/fonts`. TTF-filerna för delningsbilderna ligger i `scripts/fonts`.
- **Färger:** använd tokens i `:root` och `:root[data-theme="dark"]` i `style.css`, inga hårdkodade färger. Mörkt läge ska alltid fungera.
- **Mått:** alla storlekar kommer från tokens i `:root` och har egna värden för mobil: text `--fs-xs` till `--fs-d4`, hörn `--radius-xs/-sm/(ingen)/-lg/-full`, luft `--pad`, `--pad-sm`, `--gap`, `--gap-lg` och `--section` (mellan avsnitt). Skriv aldrig egna pixelvärden för text, hörn eller kortens luft.
- **Tabeller:** enheten står i kolumnrubriken, inte i varje rad ("Nettoköp (mkr)", `mkr()` i cellen; `moneyCol()` väljer miljarder, miljoner eller tusental dollar och euro efter medianen). Raden under namnet (`sub`) upprepar inte en kolumn som syns. Kolumner med `hideSm` döljs under 940 px, men på surfplatta visar `fitTables()` hela tabellen när den får plats.
- **Namn och datum:** bolag och fonder med `prettyName()`, ägare och förvaltare med `orgName()`, datum med `dayText()`. Listorna `NAME_FIX`, `NAME_SV` med flera finns både i app.js och i `Pretty` i build-pages.ps1; ändra på båda ställena. Källorna på Om datan och i metodrapporten kommer ur `SOURCES`.
- **Förbjudet:** lila, toningar i rubriker, glas och oskärpa, rader med stora meningslösa siffror, emoji i rubriker, etiketter i versaler med spärrning, och sex likadana kort i rad.
- **Mobil:** ingen sidledsscroll någonstans. Testa på 375, 768, 1024 och 1440 px, i ljust och mörkt läge.
- Visa en lokal förhandsvisning med skärmbilder innan en visuell ändring publiceras.

## Arbetssätt

- Bekräfta innan något publiceras utåt eller inte går att ångra. Skicka aldrig mejl automatiskt; nyhetsbrev och bevakningsmejl skapas som utkast.
- Inloggningar och hemligheter sköter ägaren själv.
- Länka aldrig till GitHub (repot, releaser eller ärenden) från sajten.
- Committa med e-post `338019774+axelbergstenn@users.noreply.github.com`.
