# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users

- **Pendolari GTT di Torino e prima cintura:** persone in attesa alla fermata o in movimento a piedi/sul mezzo, spesso con una sola mano libera, sotto sole diretto, pioggia o di sera, che devono decidere in pochi secondi se la loro fermata è servita, quando passa il prossimo mezzo e come aggirare una deviazione.
- **Viaggiatori occasionali a Torino:** utenti che non conoscono a memoria capolinea, sigle GTT o vie torinesi e hanno bisogno di indicazioni chiare dalla mappa alla guida passo passo.

## Product Purpose

DeviaTo trasforma gli avvisi testuali di deviazione di GTT (Gruppo Torinese Trasporti) in geometria georiferita e risponde subito a una domanda pratica: **la mia fermata è ancora servita, fino a quando, e dove salire al suo posto?** Integra pianificazione percorsi multimodale (Bus, Tram, Metro M1), arrivi in tempo reale per palina, tracciamento live dei mezzi sulla mappa, Widget Home e Live Activity su Lock Screen e Dynamic Island.

## Positioning

A differenza delle app di mappe generiche o dei bollettini testuali di GTT, DeviaTo ricostruisce su mappa le deviazioni a partire dalla prosa ufficiale GTT, distingue i tratti effettivamente chiusi dalle deviazioni già assorbite negli orari, indica le fermate escluse e le alternative servite, e permette di verificare dal vivo dove circolano davvero i mezzi. Non inventa mai un percorso: quando una deviazione non supera le validazioni, dichiara esplicitamente l'incertezza e mantiene leggibile il testo originale GTT.

## Operating Context

- **Uso sul campo:** iPhone tenuto a una mano in strada, alla palina o a bordo di bus/tram in movimento; consultazioni brevi e interrotte di continuo.
- **Pipeline dati:** un job schedulato su GitHub Actions calcola gli stati di rete e pubblica JSON statici leggeri (`indice.json`, `percorsi/`, `stato/`, `fermate.json`, `deviazioni_attive.json`) scaricati dall'app con cache locale offline; i transiti per palina e le posizioni GPS dei mezzi vengono letti in tempo reale dai feed GTT direttamente dal dispositivo.
- **Distribuzione:** app iOS nativa in Swift 6 / SwiftUI (`ios-swift/`, deployment target iOS 17+, supporto Liquid Glass su iOS 26+), distribuibile anche tramite sideloading (Sideloadly) oltre al canale App Store.

## Capabilities and Constraints

- **Funzionalità confermate:** mappa interattiva di Torino con polilinee e fermate; stato fermata (`Servita`, `Sospesa`, `Deviata`); arrivi live per palina; osservazione mezzi live su mappa; pianificatore percorsi RAPTOR + verifica coincidenze live; guida passo passo persistente con Live Activity e notifica locale di prossimità solo al cambio (<120 m); preferiti (Casa, Lavoro, luoghi, fermate, linee) e Widget Home/Lock Screen.
- **Vincoli dati GTT:** la Metro M1 non espone GPS live (solo orari programmati); il feed GPS mezzi si spegne di notte (~23:30) anche quando alcune linee notturne/serali circolano ancora; le distanze a piedi suggerite tra fermate sono in linea d'aria e vanno dichiarate come tali.
- **Vincoli privacy e licenza:** nessun account, nessuna pubblicità, nessuna telemetria; la posizione non lascia il dispositivo e il permesso va chiesto solo quando l'utente lo attiva; l'attribuzione a GTT S.p.A. (dati aperti CC BY 4.0, solo uso non commerciale, progetto non affiliato a GTT) è obbligatoria.
- **Vincoli tecnici:** su installazioni firmate con Apple ID gratuito (Sideloadly Free), iOS disabilita gli App Group impedendo la condivisione dati con il Widget Home; l'app deve gestire questo stato con chiarezza senza esporre gergo tecnico come messaggio primario.

## Brand Commitments

- **Nome:** DeviaTo (da «devia» e «To», sigla di Torino).
- **Asset confermato:** logo bassotto DeviaTo (`ios-swift/Sources/DeviaToApp/Resources/DeviaToLogo.png`).
- **Tono di voce:** italiano chiaro, calmo, sobrio e operativo; mai allarmismi urlati né gergo tecnico interno (`GTFS`, `App Group`, `Sideloadly`) esposto nei flussi principali.

## Evidence on Hand

- Codice sorgente nativo iOS SwiftUI in `ios-swift/Sources/DeviaToApp`, `ios-swift/Sources/DeviaToCore`, `ios-swift/Sources/DeviatoWidget`.
- Misure sul campo e decisioni verificate documentate in `CLAUDE.md` e `README.md`.
- Logo ufficiale in `ios-swift/Sources/DeviaToApp/Resources/DeviaToLogo.png` e icona app in `ios-swift/Resources/AppIcon.png`.

## Product Principles

1. **Meglio nessuna mappa che una mappa sbagliata:** dichiarare sempre il livello di affidabilità (`Verificato`, `Da confermare`, `Avviso GTT`) e lasciare accessibile il testo originale.
2. **La fermata prima di tutto:** rispondere in un colpo d'occhio se la fermata è servita, fino a quando dura la sospensione e dove salire in alternativa.
3. **Ergonomia reale da strada:** uso comodo a una mano, target touch ≥44×44 pt, zero perdite di stato accidentali e feedback esplicito offline o senza GPS.
4. **Nativo iOS senza frizioni:** rispettare le Apple HIG, Dynamic Type, VoiceOver, Reduce Motion e la gerarchia visiva nativa in Light e Dark Mode.
5. **Privacy e trasparenza per default:** niente tracciamenti, permessi solo su richiesta contestuale, attribuzioni aperte ben visibili.

## Accessibility & Inclusion

- Conformità WCAG AA (contrasto ≥4,5:1 per testo e ≥3:1 per elementi grandi/UI) in Light Mode e Dark Mode, inclusi ambienti molto luminosi all'aperto.
- Supporto completo a Dynamic Type (inclusi formati Accessibility senza troncamenti), VoiceOver (etichette chiare, raggruppamento logico, stato annunciato) e Reduce Motion su tutte le transizioni e animazioni.
- Area toccabile minima 44×44 pt per tutti i controlli interattivi.
