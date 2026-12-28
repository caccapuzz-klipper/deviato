---
name: DeviaTo
description: Native iOS SwiftUI + Liquid Glass design system for Turin GTT transit deviations and live commuter guidance.
colors:
  torino-yellow: "#f5b400"
  torino-yellow-dark: "#ffd60a"
  torino-blue: "#0052a3"
  torino-blue-dark: "#4da3ff"
  brand-ink: "#010101"
  live-green: "#188a38"
  live-green-dark: "#30d158"
  live-fill: "#34c759"
  tight-amber: "#b25e00"
  tight-amber-dark: "#ff9f0a"
  alert-red: "#d7261e"
  alert-red-dark: "#ff453a"
  outbound-blue: "#0a84ff"
  metro-red: "#d32f2f"
  walk-slate: "#64748b"
  grouped-bg-light: "#f2f2f7"
  surface-light: "#ffffff"
  grouped-bg-dark: "#000000"
  surface-dark: "#1c1c1e"
typography:
  title:
    fontFamily: "SF Pro, -apple-system, system-ui, sans-serif"
    fontSize: "20px"
    fontWeight: 700
    lineHeight: 1.25
  headline:
    fontFamily: "SF Pro, -apple-system, system-ui, sans-serif"
    fontSize: "17px"
    fontWeight: 600
    lineHeight: 1.3
  body:
    fontFamily: "SF Pro, -apple-system, system-ui, sans-serif"
    fontSize: "15px"
    fontWeight: 400
    lineHeight: 1.35
  label:
    fontFamily: "SF Pro, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 600
    lineHeight: 1.2
  line-badge:
    fontFamily: "SF Pro Rounded, -apple-system, system-ui, sans-serif"
    fontSize: "13px"
    fontWeight: 800
    lineHeight: 1.1
rounded:
  badge-compact: "6px"
  badge: "8px"
  control: "12px"
  input: "14px"
  card: "16px"
  glass-card: "22px"
  sheet: "26px"
  pill: "9999px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "24px"
  touch-min: "44px"
components:
  button-primary:
    backgroundColor: "{colors.torino-yellow}"
    textColor: "{colors.brand-ink}"
    rounded: "{rounded.pill}"
    padding: "0 16px"
    height: "{spacing.touch-min}"
  button-secondary:
    backgroundColor: "{colors.grouped-bg-light}"
    textColor: "{colors.brand-ink}"
    rounded: "{rounded.pill}"
    padding: "0 14px"
    height: "{spacing.touch-min}"
  status-pill:
    backgroundColor: "{colors.grouped-bg-light}"
    textColor: "{colors.live-green}"
    rounded: "{rounded.pill}"
    padding: "3px 8px"
  line-badge:
    backgroundColor: "{colors.torino-blue}"
    textColor: "{colors.surface-light}"
    rounded: "{rounded.badge}"
    padding: "4px 8px"
  inset-card:
    backgroundColor: "{colors.surface-light}"
    rounded: "{rounded.card}"
    padding: "14px"
---

# Design System: DeviaTo

## Overview
**Creative North Star: "Segnaletica Torinese Nativa"**

DeviaTo combina il rigore funzionale della segnaletica di trasporto pubblico torinese con la leggerezza nativa di iOS (Apple Human Interface Guidelines e Liquid Glass su iOS 26+, con fallback `.regularMaterial` su iOS 17–25). Ogni schermo è progettato per l'uso operativo a una mano in strada, alla fermata o su un mezzo in movimento: la mappa resta protagonista, le deviazioni si leggono in un colpo d'occhio e l'app non urla mai allarmi decorativi.

Rifiutiamo esplicitamente pattern ereditati dal web o da Material Design: niente drawer laterali Android, niente card annidate con bordi pesanti, niente ombre dure o tabelle dense di codici tecnici esposti al pendolare.

**Key Characteristics:**
- Mappa Apple Maps mutata a tutto schermo con controlli flottanti Liquid Glass raggruppati in `GlassEffectContainer`.
- Gerarchia cromatica rigorosa: Blu Torino adattivo per link e azioni interattive, Giallo Torino riservato ai soli CTA primari riempiti con inchiostro scuro (`brandInk`).
- Ergonomia da strada con target toccabili garantiti ≥44×44 pt, Dynamic Type completo e pieno rispetto di Reduce Motion e VoiceOver.

## Colors

Una tavolozza sobria ad alto contrasto (WCAG AA/AAA) calibrata sia per il sole diretto all'aperto sia per la lettura notturna OLED.

### Primary
- **Torino Yellow** (`#f5b400` light / `#ffd60a` dark): superficie riempita esclusivamente per il CTA primario singolo di schermata, tab/chip attivi selezionati e badge di evidenza, sempre abbinato a **Brand Ink** (`#010101`).
- **Torino Blue** (`#0052a3` light / `#4da3ff` dark): tinta interattiva adattiva (`.tint`) per link, icone interattive, switch e controlli di sistema in entrambe le modalità.

### Secondary (Semantic Transit & Status)
- **Live Green** (`#188a38` light / `#30d158` dark) e **Live Fill** (`#34c759`): servizio regolare, fermata servita, arrivi GPS in tempo reale e stato `Verificato`.
- **Tight Amber** (`#b25e00` light / `#ff9f0a` dark): coincidenza stretta, avviso `Da confermare`, dati non recenti (>90 min) o GPS disattivo.
- **Alert Red** (`#d7261e` light / `#ff453a` dark): fermata sospesa, tratta deviata su mappa, errore di rete e azione distruttiva.
- **Outbound Blue / Inbound Green / Metro Red / Walk Slate** (`#0a84ff`, `#30d158`, `#d32f2f`, `#64748b`): polilinee direzionali, Metro M1 e tratte pedonali tratteggiate.

### Neutral
- **Grouped Canvas** (`#f2f2f7` light / `#000000` dark): sfondo `systemGroupedBackground` dei pannelli e delle liste.
- **Grouped Surface** (`#ffffff` light / `#1c1c1e` dark): superficie `secondarySystemGroupedBackground` delle sezioni e card.
- **Brand Ink** (`#010101`): inchiostro scuro ad altissimo contrasto su fondi gialli e verdi pieni.

### Named Rules
**The Yellow-Never-As-Tint Rule.** Il Giallo Torino non va mai assegnato come `.tint` globale né come testo su sfondo chiaro: su superfici chiare scende sotto 1,5:1 e in Dark Mode rompe il contrasto dei pulsanti nativi `.borderedProminent`.

**The GTFS Luminance Rule.** I badge linea usano il colore GTFS ufficiale calcolando la luminanza relativa WCAG: testo bianco solo con contrasto ≥4,0:1, altrimenti `brandInk` con bordo hairline automatico se la luminanza supera 0,72 o scende sotto 0,04.

## Typography

**Display / Body / Label Fonts:** SF Pro (sistema iOS) per l'intera UI e SF Pro Rounded (Heavy + `.monospacedDigit()`) per i numeri di linea nei badge. Tutti i testi usano stili semantici Dynamic Type (`.title3`, `.headline`, `.subheadline`, `.caption`, `.caption2`) e `monospacedDigit()` su orari, minuti e distanze.

### Hierarchy
- **Title** (Bold, 20 pt, line-height 1.25): intestazioni di brand e durata principale nei dettagli percorso.
- **Headline** (Semibold, 17 pt, line-height 1.3): nomi di fermata principali, stati vuoti e titoli modali.
- **Body / Subheadline** (Regular/Semibold, 15 pt, line-height 1.35): righe lista, etichette azioni e istruzioni di guida.
- **Label / Caption** (Medium/Semibold, 12–13 pt, line-height 1.2): codici palina, orari secondari, pillole stato e intestazioni sezione.
- **Line Badge** (SF Pro Rounded Heavy, 13 pt base scalato via `@ScaledMetric` fino a 28 pt): identificativi linea (`M1`, `4`, `15`, `72`).

## Layout

- **Mappa a pieno schermo:** `HomeMapView` usa `Map` con stile mutato (`.excludingAll` POI) e `.mapScope` dedicato così `MapCompass` vive dentro lo stack dei controlli in alto a destra senza collisioni.
- **Sheet Home nativo persistente:** `.sheet` con `.presentationDetents([collapsedDetent, .medium, .large])` (altezza collassata scalata via `@ScaledMetric` 100–156 pt), `.presentationBackgroundInteraction(.enabled(upThrough: .medium))` e `.interactiveDismissDisabled(true)`.
- **Liste uniformi:** sia «Preferiti» sia «Tutte le linee» usano `List` nativa `.insetGrouped` con `.swipeActions` e scroll-handoff automatico con lo sheet.
- **Ritmo spaziature:** margine laterale costante `16 pt`, padding interno card `14 pt`, spaziatura tra controlli flottanti `10–12 pt`, altezza minima interattiva `44 pt` ovunque.

## Elevation & Depth

La separazione tra piani si basa su **strati tonali nativi** (`systemGroupedBackground` vs `secondarySystemGroupedBackground`) dentro gli sheet, e su **materiali traslucidi** (Liquid Glass su iOS 26+, `.regularMaterial` + ombra morbida su iOS 17–25) per tutti gli elementi sospesi sopra la mappa.

- **Shadow Vocabulary (fallback iOS 17–25):** `0 2px 6px rgba(0,0,0,0.14)` per pulsanti circolari mappa; `0 3px 8px rgba(0,0,0,0.14)` per pillole flottanti; `0 5px 14px rgba(0,0,0,0.18)` per card `ActiveGuidanceOverlay`. Nessuna ombra sulle card dentro liste raggruppate.

**The Single-Elevation Rule.** Un elemento usa o lo stacco tonale grouped o il materiale traslucido flottante, mai bordi spessi combinati con ombre pronunciate.

## Shapes

- **Angoli continui (`.continuous`)** su ogni rettangolo arrotondato: `6–8 pt` per `LineBadgeView`, `12–14 pt` per input e controlli secondari, `16 pt` per container raggruppati e card percorsi, `22 pt` per `ActiveGuidanceOverlay`, `26 pt` per la corona degli sheet.
- **Capsule (`9999 pt`)** per CTA primari/secondari, chip filtro, `StatusPillView` e pillole contestuali su mappa.
- **Cerchi perfetti (`44×44 pt`)** per tutti i controlli flottanti circolari su mappa.

## Components

- **Primary & Secondary Buttons (`DeviaToPrimaryButtonStyle`, `DeviaToSecondaryButtonStyle`):** CTA primari a pillola in `torino-yellow` con testo `brand-ink` (minHeight 44 pt, opacità 0.85 alla pressione); azioni secondarie su fondo neutro 16% con testo `.primary`.
- **Line Badge (`LineBadgeView`):** badge arrotondato ad alto contrasto con icona mezzo (Metro/Tram), numero in SF Pro Rounded monospaced, triangolo di avviso se deviata e supporto Dynamic Type scalato.
- **Status Pill (`StatusPillView`):** pillola compatta con fondo semantico al 14% di opacità, testo semantico e punto pulsante `LivePulseDot` (rispettoso di Reduce Motion) per gli stati in tempo reale.
- **Active Line Map Chip (`activeLineContextPill`):** pillola Liquid Glass nella parte alta della mappa che mostra linea attiva, direzione, stato deviazione, switch direzione (44 pt), riapertura dettaglio e chiusura (44 pt).
- **Active Guidance Overlay (`ActiveGuidanceOverlay`):** card Liquid Glass con morphing da pillola compressa a scheda espansa, swipe orizzontale isolato sul blocco istruzioni, chip tappe da 44 pt e conferma distruttiva sul tasto «Termina» prima dell'ultima tappa.
- **Stop Suspension Card (`StopDetailContentView`):** banner rosso con finestra di validità, chip cliccabili delle linee sospese (anche in assenza di transiti) e suggerimento automatico della fermata aperta più vicina con distanza in linea d'aria.
- **Home & Lock Screen Widgets (`DeviatoStopWidget`, `DeviatoGuidanceLiveActivity`):** widget palina sincronizzato con colori GTFS condivisi e Live Activity con barra di avanzamento tratta e icona `figure.walk` compatta in Dynamic Island.

## Do's and Don'ts

### Do:
- **Do** garantire un'area toccabile minima di `44×44 pt` su ogni pulsante, chip, annotazione fermata e tasto chiusura (anche quando il visual interno è più compatto).
- **Do** usare `DeviaToTheme.interactiveTint` (blu adattivo) per link e controlli di sistema, e `DeviaToPrimaryButtonStyle` (`torino-yellow` + `brand-ink`) per un solo CTA primario per viewport.
- **Do** proteggere ogni animazione con `@Environment(\.accessibilityReduceMotion)` e raggruppare le righe composite con `.accessibilityElement(children: .combine)`.
- **Do** usare linguaggio italiano chiaro per i pendolari e dichiarare sempre distanze *«in linea d'aria»*, assenza GPS o stato offline senza fallire in silenzio.
- **Do** preservare la navigazione push con swipe-back dentro lo stesso `NavigationStack` tra fermate e linee.

### Don't:
- **Don't** impostare il Giallo Torino come `.tint` in Dark Mode né usare giallo come colore testo su sfondo chiaro.
- **Don't** costruire bottom sheet manuali con altezze fisse in punti quando `.sheet` + `.presentationDetents` nativo offre Dynamic Type, fisica 120 Hz e scroll-handoff integrati.
- **Don't** esporre sigle tecniche interne (`GTFS`, `Sideloadly`, `App Group`, bundle ID) nei messaggi primari all'utente.
- **Don't** chiedere il permesso di localizzazione in `init()` all'avvio a freddo né mostrare «La tua posizione» quando il GPS è negato.
- **Don't** terminare la guida live con un solo tocco non confermato a metà viaggio né duplicare il pulsante «Termina» sull'ultima tappa.
