# Meeting Notes - Design Spec

Datum: 2026-08-07
Stav: faze 1 implementovana 2026-08-07 (ceka na build + rucni verifikaci na Macu/iPhonu); vzor: Wispr Flow Notetaker, https://wisprflow.ai/notetaker

## Cil

Nahravat schuzky bez bota (Zoom, Meet, Teams, Slack huddle, prohlizec, osobni schuzky), prepsat je a vygenerovat strukturovane poznamky: shrnuti po tematech, rozhodnuti, action itemy. Na Macu plna verze (mikrofon + systemovy zvuk), na iPhonu verze jen s mikrofonem (osobni schuzky / hovory pres reproduktor) - iOS neumoznuje zachytit zvuk jinych aplikaci.

## Rozhodnuti ze zadani

- Platformy: macOS app + iOS container app (klavesnice se netyka).
- Sync poznamek mezi Mac a iPhone: CloudKit private database (SwiftData, kontejner iCloud.com.prakashjoshipax.WhisperPro) - zadny vlastni backend (Convex zvazen a zamitnut: data u tretiho, vlastni infra; CloudKit je pri existujicim dev uctu zdarma). POZOR: iCloud entitlementy nesmi do ad-hoc buildu (`make local`) - AMFI by appku zabil pri startu; entitlementy jen pro podepsane buildy + runtime fallback na lokalni store.
- Bez bota a bez integraci na meeting platformy - cisty audio capture na zarizeni.
- Faze 1 = manualni start/stop, poznamky po schuzce. Automaticka detekce hovoru a live prepis jsou faze 2.
- Rozliseni mluvcich ve fazi 1 jen "Ja" vs. "Ostatni" (dve oddelene stopy na Macu), zadna diarizace.
- Sync mezi zarizenimi neni ve fazi 1 (SwiftData stores zustavaji lokalni, cloudKitDatabase: .none).

## Architektura - macOS

### Zachytavani zvuku

Dve nezavisle stopy, obe 16 kHz mono Int16 WAV (stejny kontrakt jako dnesni pipeline):

1. **Mikrofon**: existujici `CoreAudioRecorder` (AUHAL) - nova instance vlastnena meeting session, neprochazi pres `WhisperProEngine`.
2. **Systemovy zvuk**: novy `SystemAudioTapRecorder` - Core Audio process tap (`CATapDescription` global tap + `AudioHardwareCreateProcessTap` + agregatni zarizeni s tapem, IOProc cte a konvertuje na 16 kHz mono Int16). Vyzaduje macOS 14.4+ (TCC prompt pro audio capture) - feature je gated `@available(macOS 14.4, *)`, diktovani zustava na 14.0. Do Info.plist pribyde `NSAudioCaptureUsageDescription`.

Dulezite: meeting nahravani NESMI aktivovat `MediaController` (mute vystupu) ani `PlaybackController` (pauza medii) - ty jsou pro diktovani. Meeting session je obchazi.

### Dlouhe nahravky - chunking

Session zapisuje obe stopy po **10minutovych segmentech** (novy WAV soubor kazdych 10 min; ~19 MB na segment, bezpecne pod 25MB limitem provideru i pod in-memory ctenim v `CloudTranscriptionService.loadAudioData`). Segmenty se prepisuji **prubezne na pozadi** uz behem schuzky (batch, ne streaming - obchazi 60s limit `AudioChunkSource.maxQueuedChunks`).

Prepis segmentu: existujici batch cesta (`TranscriptionServiceRegistry` / cloud providery). Pro slouceni stop potrebujeme casove znacky segmentu reci - u Groq/OpenAI-kompatibilnich provideru si vyzadame `verbose_json` (segment timestamps). Fallback bez timestampu: cely 10min chunk = jeden blok.

### Slouceni stop

Mic stopa = mluvci "Ja", system stopa = "Ostatni". Vysledne utterances obou stop se seradi podle absolutniho casu (offset segmentu + timestamp v segmentu) do jednoho dialogu:

```
[00:03] Ja: ...
[00:19] Ostatni: ...
```

### Datovy model

Novy SwiftData `@Model` **`MeetingNote`** ve vlastnim store `meetings.store` (vzor coach.store):

- `id`, `title` (z `RecordingContextSnapshot` - titulek okna/app pri startu; prepsatelny), `createdAt`, `duration`
- `appName` / `appBundleId` (odkud se nahravalo)
- `segmentsJSON` (utterances: speaker, start, end, text)
- `summaryMarkdown`, `status` (recording / transcribing / summarizing / done / failed)
- `micAudioPath` / `systemAudioPath` - adresar `.../Recordings/Meetings/<uuid>/`

Meeting audio je vyjmuto z `AudioCleanupManager` (7denni mazani); maze se hned po uspesnem prepisu (jako Wispr), pri selhani zustava pro retry.

### Generovani poznamek

Novy `MeetingSummaryService`: po dokonceni prepisu vsech segmentu zavola `AIChatCompletionService.completeChat` (aktualne zvoleny AI provider/model) s vlastnim system promptem - NE `AIPrompts.enhancementSystemTemplate` (ten shrnuti zakazuje) a NE 7s enhancement timeout; timeout 120 s. Vystup markdown: titulek, prehled, temata (rozhodnuti, terminy), action itemy (vlastnik, deadline pokud zaznely). Regenerace na vyzadani z ulozeneho prepisu.

### UI a ovladani

- Novy `ViewType.meetings` + polozka v sidebaru: seznam schuzek (datum, titulek, delka, stav) + detail (poznamky jako markdown pres MarkdownUI, prepinatelny cely prepis, tlacitko regenerovat).
- Start/stop: tlacitko v Meetings view, polozka v menu baru, novy `ShortcutAction` case. Behem nahravani indikator s ubehlym casem.
- Auto-refresh: sentinel `@Query` pattern jako v `DashboardV2View`.

## Architektura - iOS (container app)

- Nova zalozka **Meetings** v container appce (netyka se keyboard extension - mikrofon v extension je rozbity, viz BACKLOG).
- Nahravani: `AVAudioSession` + `AVAudioEngine` do 16 kHz mono Int16 WAV po 10min segmentech; `UIBackgroundModes: audio`, aby nahravani prezilo zamknuti obrazovky. (Vzor `Shared iOS/IOSAudioRecorder`, ale zapis do souboru misto streamovanych chunku.)
- Jedna stopa (mikrofon) - bez rozliseni mluvcich.
- Prepis + poznamky: vlastni male URLSession klienty na Groq (multipart verbose_json + chat completions) - LLMkit se do iOS targetu nepridava. API klic (Groq) ze `SharedKeychain`, stejny summary prompt jako Mac.
- Ulozeni: SwiftData store v appce, sdileny model `MeetingNote` (soubor sdilen do iOS targetu pres SOURCE_ROOT referenci v pbxproj, vzor SonioxRealtimeClient); sync pres CloudKit private DB s fallbackem na lokalni store.

## Rizika a mitigace

1. **Process tap API** - nejcitlivejsi bod. Krok c. 1 = mini-prototyp: tap zachyti zvuk Zoomu/prohlizece do WAV na realnem Macu. Kdyz selze, plan B = ScreenCaptureKit `SCStream` s `capturesAudio` (macOS 13+, reuse existujiciho Screen Recording opravneni).
2. **Timestampy z provideru** - ne vsichni je vraci; MVP je stavi jen na Groq/OpenAI-kompatibilnich (`verbose_json`). Ostatni providery = fallback na blokove slouceni.
3. **Nekolizni bezh s diktovanim** - meeting session vlastni vlastni recorder instance; diktovaci hotkey musi fungovat i behem schuzky (jina instance, jiny device handling). Overit rucne.
4. **Nahravani na pozadi (iOS)** - bez `UIBackgroundModes: audio` iOS nahravani zabije; otestovat na realnem iPhonu.
5. **Nerozbit stavajici build** - nove soubory ve vlastnich slozkach (`Whisper Pro/Meetings/`, `Whisper Pro iOS/Meetings/`), po kazde fazi build obou platforem.
6. **CloudKit vs ad-hoc podpis** - iCloud entitlementy v `make local` buildu = appka zabita pri startu (AMFI). Mitigace: entitlementy jen v podepsanem buildu, v kodu try-CloudKit-fallback-local pri vytvareni ModelContaineru.

## Mimo rozsah (v1)

- Automaticka detekce hovoru (`kAudioProcessPropertyIsRunningInput` polling) + "Zacit poznamky?" prompt - faze 2
- Live prepis behem schuzky (floating panel) - faze 2
- Druhy pruchod silnejsim modelem, kalendar (EventKit), jmena mluvcich, diarizace (FluidAudio), hledani/chat nad historii - faze 3
- Sdileni/export poznamek (na iOS je aspon ShareLink na summary)

## Verifikace

- Build obou platforem prochazi po kazde fazi (na Macu; tento repozitar bezi na Linuxu bez Xcode).
- macOS: nahrat realny hovor (Meet v prohlizeci + vlastni hlas), zkontrolovat dialog Ja/Ostatni a vygenerovane poznamky; schuzka delsi nez 15 min (overeni chunkingu); diktovani funguje behem schuzky.
- iOS: nahrat 5min hlasovou poznamku se zamknutym displejem, prepis + poznamky dorazi.
