# Fork notes (ios-stable)

`ios-stable` is the iPhone branch of Derek's fork of [anomalyco/hex](https://github.com/anomalyco/hex). It
follows upstream's App Store releases, the `ios-beta-appstore-X.Y.Z` tags, rather than upstream's `dev`
or its TestFlight tags (`ios-beta-<sha>`). It started at `ios-beta-appstore-1.0.4` (e7ea56ba). The Mac
app follows the `stable` branch, whose own `FORK.md` covers the Mac and the daily pipeline.

The daily pipeline (`fork/daily.sh` on `stable`) merges each new App Store tag into this branch, builds
the iPhone app from it under the fork's identity (`io.veraze.hex.mobile`, team 67A6AV33K9, rewritten at
build time; this branch keeps upstream's `anomaly.hex.mobile`), and installs it on Derek888. Every other
change reaches this branch through a pull request.

## Upstream files the fork changes

Fork code lives in files upstream does not have; upstream files carry only the hooks below. When a
fork change has to touch an upstream file, add a row here with the file, the hook, and the purpose, so
whoever resolves a tag merge knows what to keep.

| Upstream file | Hook | Purpose |
| --- | --- | --- |
| `ios/HEXMobile/DictationController.swift` | `startRecording(...)`: `ForkDroplineRecognition.prepare()` after `let sharesHeard = …` | Opens the Dropline session as a recording starts (best effort). |
| `ios/HEXMobile/DictationController.swift` | `finishRecording()`: `activeTranscriber.transcribe(` becomes `activeTranscriber.transcribePreferringDropline(` with the same arguments | The app's dictation-finish point: Dropline first, the local engine on failure. |
| `ios/HEXMobile/ContentView.swift` | `homeView`: `ForkDroplineSettingsCard()` and a blank line after the Settings pages card (`.padding(.top, 8)`) | Adds, selects, and deletes the provider. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `KeyboardTranscription.transcribe(_:hints:audioSeconds:)`: `if let dropline = try await ForkKeyboardDropline.transcribe(url, hints: hints) { return dropline }` as its first line | The keyboard's own dictation: Dropline first, the keyboard's local engines when Dropline isn't selected or fails. |
| `ios/HEXKeyboard/KeyboardLiveDictation.swift` | `resolve()`: `if let source = ForkDroplineLiveWords.source(sampleRate: sampleRate) { attach(source); return }` as its first line (1 line) | While Dropline is selected, the keyboard's live words are Dropline's drafts (`ForkDroplineLiveTranscriber`) and Apple's speech recognition doesn't start. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `warmUp(memoryWarned:)`: `if ForkDroplineSettings().isSelected { return }` after `recordKeyboardLimit` (1 line) | The keyboard doesn't load its speech model while Dropline is selected. |
| `ios/HEXKeyboard/KeyboardLocalDictation.swift` | `begin(in:microphone:pressedAt:armed:)`: `ForkDroplineRecognition.prepare()` after `let jobID = UUID().uuidString` | Opens the Dropline session as the keyboard starts recording (best effort). |
| `ios/HEXMobile/HEXMobileApp.swift` | `.forkVocabularyLinks()` on `ContentView`, before its `.onOpenURL` (1 line) | Adds a second URL handler for vocabulary links, since upstream's handler ignores hosts other than `keyboard`, folds in the Mac's vocabulary, and readies three-language dictation's models each time Hex becomes active. |
| `ios/HEXMobile/CustomVocabularyEditor.swift` | `.onReceive(… .forkVocabularyChanged)` after upstream's `.onReceive(… .hexWordsListsDidChange)`, which follows the editor's `.onAppear` (3 lines) | Reloads the editor's cached list after a link or the Mac's vocabulary changes it; otherwise the editor's next add or remove writes its stale list back. |
| `ios/HEXKeyboard/KeyboardViewController.swift` | `viewWillAppear(_:)`: `ForkMacVocabulary.apply()` after `super.viewWillAppear(animated)` (1 line) | Folds in the Mac's vocabulary as the keyboard comes on screen, before the keys and dictation read the list, so the iPhone gets it without opening Hex. |
| `ios/HEXMobile/AppleSpeechTranscriber.swift` | `transcribe(_:vocabulary:)`: `if let threeLanguage = await ForkThreeLanguage.transcribe(…) { … }` before the `// Labs › Two-language dictation` comment (4 lines) | The app's Apple Speech dictation reads the recording in English, Cantonese, and Mandarin when three-language dictation applies, else runs upstream's Two-language and single-language paths unchanged. |
| `ios/HEXKeyboard/KeyboardSpeech.swift` | `transcribe(_:hints:)`: the same `if let threeLanguage = …` block before the `// Labs › Two-language dictation` comment, returning the dictation language with the text (4 lines) | The same for the keyboard's own Apple Speech dictation. |
| `ios/HEXKeyboard/KeyboardLiveDictation.swift` | `resolve()`: `if let three = await ForkThreeLanguageLiveWords.source(for: picked, sampleRate: rate), !self.stopped { self.attach(three); return }` after `guard let self, !self.stopped else { return }` in the lookup task (1 line) | While three-language dictation applies, the keyboard's live words come from `ForkThreeLanguageLiveWords` instead of one recogniser in the dictation language. |
| `ios/HEXMobile/AppleSpeechTranscriber.swift` | `transcribe(_:vocabulary:)`: `if let senseVoice = await ForkSenseVoice.transcribe(audioURL, dictationLanguage: language.identifier) { preparedModule = nil; preparedAnalyzer = nil; return senseVoice }` before the `if let threeLanguage` block (1 line) | While Labs › SenseVoice（中文） applies, SenseVoice-Small writes the app's Apple Speech dictation and the analyzer `prepare` made is dropped, so Apple holds nothing beside it; nil (lab off, no model, another language, or a failure) falls through to three-language dictation and upstream's paths unchanged. |
| `ios/HEXKeyboard/KeyboardSpeech.swift` | `transcribe(_:hints:)`: `if let senseVoice = await ForkSenseVoice.transcribe(url, dictationLanguage: picked.identifier) { return (senseVoice, picked) }` after `log.write("speech locale=…")`, before Apple's model is checked or installed (1 line) | The same for the keyboard's own Apple Speech dictation, which then never checks, downloads, or builds Apple's model; nil runs upstream's install and paths unchanged. |
| `ios/HEXKeyboard/KeyboardLiveDictation.swift` | `resolve()`: `if let self, !self.stopped, ForkSenseVoiceLiveWords.take(language: picked?.identifier, sampleRate: rate, attach: self.attach, giveUp: self.giveUp) { return }` after `let picked = await AppleSpeechLanguages.resolve(settings: settings)`, before the model's status check (1 line; synchronous, so nothing can stop the capture between the `stopped` check and `attach`) | While SenseVoice's model has loaded and the keyboard has room to read the dictation, the keyboard's live words come from SenseVoice, or there are none, and no Apple recogniser starts or model is checked. |
| `ios/HEXMobile/DictationController.swift` | `startRecording(...)`: `ForkSenseVoice.prewarm()` after `ForkDroplineRecognition.prepare()` (1 line) | Loads SenseVoice in the app as a recording starts, when it will read the dictation. |
| `ios/HEXMobile/AppleSpeechTranscriber.swift` | `prepare(progressHandler:)`: `try await analyzer.prepareToAnalyze(in: nil)` becomes `try await ForkSenseVoice.prepareToAnalyze(analyzer, language: language.identifier)` (1 line) | Where SenseVoice reads the app's dictations, the app loads SenseVoice instead of Apple's model as it prepares; elsewhere Apple's model loads as before. |
| `ios/HEXKeyboard/KeyboardViewController.swift` | `scheduleLaunchWork()`: `if let self, self.isShown, self.hasFullAccess { ForkKeyboardSenseVoice.shared.warmUp(memoryWarned: self.memoryWarned) }` after `self?.autoStartDictationIfPending()` in the `autoStart` work item, before Parakeet's `warmUp` (1 line) | The keyboard loads SenseVoice after its first frame and launch work, as it loads Parakeet, or lets it go where Parakeet takes the keyboard. |
| `ios/HEXKeyboard/KeyboardLocalDictation.swift` | `handleMemoryWarning()`: `ForkKeyboardSenseVoice.shared.handleMemoryWarning()` after `KeyboardParakeet.shared.handleMemoryWarning()` (1 line) | A memory warning lets the keyboard's SenseVoice go, and none loads for 5 minutes. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `var holdsModel: Bool { loaded != nil || loadTask != nil }` after `private var lastNote = ""` (1 line) | SenseVoice doesn't load in a keyboard process that holds or is loading Parakeet, which stays loaded when its plan changes. |
| `ios/HEXMobile/Settings/ExperimentsSettingsPage.swift` | `dictationSection`: `ForkSenseVoiceSettingsCard()` and a blank line after the Dictation card (2 lines) | Labs › SenseVoice（中文）: the switch, the model's download with its progress, and Remove model. |
| `ios/HEXMobile/DictationController+WarmDefault.swift` | `showsKeepMicWarm`: ` || ForkSenseVoice.isEnabled` at the end of its expression (1 line) | While Labs › SenseVoice（中文） is on, Settings › Dictation › Keep mic warm always shows, where upstream hides it at Off because the keyboard dictates by itself, so a warm session can hand the keyboard's dictations to the app's SenseVoice. |
| `ios/HEXMobile/HEXMobile.entitlements` | `com.apple.developer.background-tasks.continued-processing.inference` set to `<true/>` after the `com.apple.security.application-groups` array (2 lines) | Background Inference: Apple's documentation says an app in the background needs this entitlement for any Neural Engine access from iOS 27, and Keep mic warm's dictations are read by the app's SenseVoice while Hex is in the background. Xcode offers the capability to Developer Program teams without a request to Apple, and a Release build with the daily build's signing (`-allowProvisioningUpdates`) signed with it on a Mac. Unverified on an iPhone (SenseVoice（中文） below). |
| `ios/HEXKeyboard/KeyboardViewController.swift` | `syncLocalDictationAvailability(access:)`: `: KeyboardSelfDictation().handoffReason(` becomes `: ForkKeyboardSenseVoice.warmRestartReason ?? KeyboardSelfDictation().handoffReason(` (1 line) | While Labs › SenseVoice（中文） is on and Keep mic warm isn't Off, a keyboard that doesn't read with SenseVoice itself opens Hex from Dictate once the warm session's time has run out (upstream's cold start), so Hex warms the mic again and records that dictation; nil keeps upstream's reason. |
| `ios/HEXKeyboard/KeyboardViewController.swift` | `configureView()`: `ForkKeyboardSenseVoice.noteOpenedHex(reason)` after `KeyboardSelfDictation().recordHandedToHex(reason)` in `viewModel.onOpenURL` (1 line) | Records when Dictate opened Hex for the warm restart, so it doesn't open Hex again within the picked duration, and logs the opening. |

## Fork-only files

- `FORK.md`: this file.
- `ios/HEXShared/Fork/`, `ios/HEXMobile/Fork/`, `ios/HEXKeyboard/Fork/`, and
  `ios/HEXMobileTests/ForkDropline*Tests.swift`: the Dropline private API provider.
- `ios/HEXMobile/Fork/VocabularyLink.swift` and `ios/HEXMobileTests/Fork/VocabularyLinkTests.swift`: the
  vocabulary link.
- `ios/HEXShared/Fork/ForkMacVocabulary.swift` and `ios/HEXMobileTests/Fork/ForkMacVocabularyTests.swift`:
  the Mac's vocabulary on the iPhone.
- `ios/HEXShared/Fork/ForkThreeLanguage.swift`, `ios/HEXShared/Fork/ForkThreeLanguageEnglishWords.swift`,
  `ios/HEXKeyboard/Fork/ForkThreeLanguageLiveWords.swift`, `ios/HEXMobileTests/Fork/ForkThreeLanguageTests.swift`,
  `ios/HEXMobileTests/Fork/ForkThreeLanguageEnglishWordsTests.swift`, `ios/HEXMobileTests/Fork/qa-three-language-lanes.json`,
  and `ios/HEXMobileTests/Fork/qa-three-language-english.json`: three-language dictation.
- `ios/HEXShared/Fork/ForkSenseVoice*.swift`, `ios/HEXKeyboard/Fork/ForkKeyboardSenseVoice.swift`,
  `ios/HEXMobile/Fork/ForkSenseVoice*.swift`, `ios/HEXMobileTests/Fork/ForkSenseVoice*Tests.swift`, and
  `ios/HEXMobileTests/Fork/ForkKeepMicWarmTests.swift`: SenseVoice（中文）.

## Dropline private API

A custom transcription provider, "Dropline 私人 API". While it is selected, a finished dictation's
recording is sent to Dropline's private API and its text replaces the local engine's; the rest of the
pipeline (corrections, vocabulary spelling, style, cleanup, translation, insertion) is unchanged. When
Dropline fails (no bearer, network error, timeout, a second 401 after one token refetch, a bad answer, a
recording over 178 s), the local engine transcribes the same recording, and the card shows the last
fallback and why. An empty `final_text` means Dropline heard no speech: the dictation ends quietly with
nothing inserted, as when a local engine hears none, and doesn't fall back.

- The access token comes from a token endpoint (default `https://voice.veraze.io/v1/dropline-private/token`)
  called with a bearer. The endpoint must be https. Saving the provider fetches one token first and stores
  nothing if that fails, then selects the provider.
- Context: the dictation's recognition hints (the custom vocabulary while Custom vocabulary is on, and
  the words Learn how I type learned) go to Dropline as `context.text`; the early session gets the
  custom vocabulary alone.
- Audio: long pauses shortened and edges trimmed per 20 ms block (Derek Voice's `keptPackets`), then
  24 kbit/s Ogg Opus, streamed from the recording file.
- Settings: endpoint, selection, and the last fallback in the App Group defaults (`fork.dropline.*`); the
  bearer in the Keychain (service `anomaly.hex.fork.dropline-private`, account `bearer`, access group
  `KeyboardBridge.appGroup`, after first unlock), so the app and the keyboard both read it. The card sits
  on Hex's home screen under the Settings pages.

### Where dictations go through Dropline

- The app and keyboard share `ios/HEXShared/Fork/ForkDroplineClient.swift`. Its answer parser calls
  `ForkDroplineText.swift` in the same folder on a successful `final_text` before either caller receives it.
  Apple's offline `Hans-Hant` transform changes Han characters, not regional terms: `软件` becomes
  `軟件`, not `軟體`. The client keeps common existing spellings such as `了解` and the Cantonese
  particle `吓`, and uses Taiwan forms such as `啟` for `启`. It skips backtick-quoted code, Han
  identifiers marked by an underscore, and runs with kana or Hangul. For mixed Chinese text, it
  uses a simplified copy to look up the whole phrase and keeps the input characters that were
  already distinctly traditional. This distinguishes `干擾` from `干燥` without treating either
  spelling as a rule for every name or phrase. Local and fallback transcripts bypass this
  parser; Dropline's live drafts go through it.
- In the app: dictations Hex records itself (the app's Dictate, the Action button, Control Center, Siri,
  and the keyboard's dictations handed to Hex) finish in `DictationController.finishRecording()`.
- In the keyboard: from iOS 26 the keyboard records and transcribes by itself
  (`KeyboardLocalDictation`), and every such dictation goes through `KeyboardTranscription`, which tries
  Dropline first. Its text then runs through Hex's steps in the dictation language (Settings › Dictation
  language, else the keyboard's), as the app's Dropline dictations run in the app's.
- The keyboard can use Dropline because self-dictation already needs Full Access, which is also what
  gives a keyboard the network and the App Group's Keychain items. Dropline needs little memory there:
  the recording is read in 4,096-frame chunks and encoded as it is read, so a dictation holds its Opus
  (about 3 KB a second, under 600 KB at the 178 s limit) and one level byte per 20 ms, against the 24 MB
  a keyboard must have free before it dictates by itself. The memory of the network stack in a keyboard
  hasn't been measured on an iPhone. A local engine Hex hasn't already loaded loads only when Dropline
  fails. While recording, the keyboard's live words are Dropline's (below).

### While recording

While Dropline is selected, nothing else transcribes a dictation the keyboard records by itself:

- Live words (Settings › Dictation › Live words, In bar or Into field) come from Dropline
  (`ios/HEXShared/Fork/ForkDroplineLiveWords.swift`). Every 4 s of audio, the recording so far (kept
  at 16 kHz, encoded as the final recording is) goes to `/client/dictate` in the session the final
  text uses, with the custom vocabulary as context, and its `final_text` replaces what shows. Until
  the first text the preview says Listening…, and an empty answer leaves it. A round whose time
  comes while the previous request is still out is skipped, so at most 15 go out a minute. Past
  180 s of audio no request goes out and the last text stays. A 429, a missing bearer, a second
  401, a token endpoint failure, or audio Dropline would refuse ends the drafts for that
  dictation; a timeout, a network error, or another HTTP error leaves the next round going.
  Drafts never record a fallback or run a local engine. With Live words Off, none go out.
- Apple's speech recognition doesn't start for live words, and the keyboard doesn't load its
  speech model (Parakeet) as it appears.
- The final text is Dropline's, as before. Only when it fails does the keyboard's local engine
  transcribe the recording: Parakeet if this keyboard process had it loaded already, else Apple's
  speech recognition on the iPhone. The card shows the fallback.
- Dictations Hex records itself (the app, Keep mic warm, Open Hex) have no live words, so they
  send no drafts. The app still prepares its local engine at launch, since its setup and the
  keyboard's handoff wait on it; it doesn't run during a Dropline dictation unless the final text
  fails.
- Unknown: whether Dropline writes each draft into the account's memory, and whether it counts
  the requests of one session as one dictation.

## Vocabulary link

```text
hex-dictation://vocabulary/add?term=<term>
```

- Adds the term to Hex's vocabulary list (`CustomVocabularySettings`, in the App Group
  `KeyboardBridge.appGroup` that the app and the keyboard share): the list in Settings › Dictation ›
  Custom vocabulary and Settings › Keyboard › Vocabulary. Dictation spells it while Custom vocabulary is
  on, and the full keyboard never autocorrects it away.
- Uses the list editor's checks: at most 64 characters, at least two letters or digits, no duplicate
  spelling (case, spaces, and punctuation ignored), at most 100 terms.
- Shows an alert over whatever is on screen: "Added to Vocabulary", "Already in the list", "Too long",
  "Needs at least two letters or digits", "Up to 100 terms", or "No word in the link". The iPhone list has
  no "sounds like" spellings, so `sounds_like` is ignored.
- Query values are percent-decoded; `+` stays a plus (`term=C++`), so encode spaces as `%20`.

Shortcuts app on the iPhone:

1. New shortcut: **Ask for Input** (Text, prompt "Word"), then **URL Encode** (input: Provided Input).
2. **Text**: `hex-dictation://vocabulary/add?term=` followed by **URL Encoded Text**.
3. **Open URLs** with that Text.
4. Run it from the Home Screen, the Action button, or Settings › Accessibility › Touch › Back Tap.

## The Mac's vocabulary on the iPhone

One way, Mac to iPhone. Each night `fork/daily.sh` (on `stable`) reads the Mac's vocabulary in its
order (`hex vocabulary list`) and copies the terms to the App Group as
`Library/fork-mac-vocabulary.json` (`{"terms": [...]}`) with `devicectl`, which can't write to the
container's root (CoreDeviceError 7000). The copy holds names and email addresses, so it lives only in
`~/.hex-fork/state/` on the Mac and in the App Group on the iPhone, never in a repository.

`ForkMacVocabulary.apply()` folds a new copy into Hex's list (`CustomVocabularySettings`,
`customVocabulary.terms` in the App Group) when the keyboard comes on screen and when Hex becomes active,
so Derek doesn't have to open Hex. It runs once per copy:

- The iPhone's own terms (added with a link, the editor, or the keyboard's add chip) stay, first and in
  their order. A term counts as the Mac's only if an earlier copy added it
  (`fork.macVocabulary.synced`), so a term added here that the Mac also has stays when the Mac drops it.
- The Mac's terms follow in the Mac's order (its most used first), skipping terms the list refuses
  (over 64 characters, fewer than two letters or digits, or a spelling already listed), until the list
  holds 90 terms. The remaining 10 places take terms added on the iPhone before the next copy.
- A term that came from the Mac and isn't in the new copy is removed. A Mac term deleted on the iPhone
  comes back with the next changed copy; to drop it for good, remove it on the Mac.

Why own terms first and 90: in 1.0.4 the list holds at most 100 terms (Apple's limit for contextual
strings), and every reader takes the whole list: dictation's recognition hints (the list, then the words
learned fixes mean, up to 100, for Apple's speech engines' contextual strings and Dropline's context;
Parakeet takes none), the spelling of dictated text, and the full keyboard's autocorrect, completions, and
swipe typing. Only the cap makes a position matter, and upstream's writers keep it by dropping the end of
the list, so the iPhone's own terms go first. Dictation uses the list only while Settings › Dictation ›
Custom vocabulary is on (off by default); the keys use it either way.

## Three-language dictation

English, Cantonese, and Mandarin told apart per dictation, for someone who keeps one of them for a
whole dictation and mixes English words into the Chinese ones. Apple has no language detection, and one
`SpeechTranscriber` hears one locale, so `ForkThreeLanguage` reads the whole recording in `en-US`,
`zh-HK`, and `zh-TW` at once.

- When: Labs › Two-language dictation is on, the dictation language resolves to one of the three on
  `SpeechTranscriber` or is Cantonese in any region (Settings' "Cantonese" is `yue-CN`, which counts
  as `zh-HK` and still gets the same three readings), and the `zh-HK` and `zh-TW` `SpeechTranscriber`
  models (plus `en-US`'s when English is the dictation language) are installed and not set aside.
  The `en-US` reading joins only while its model is installed; without it a Chinese dictation still
  tells Cantonese from Mandarin, and the Chinese models write the English words.
  Otherwise, including a missing Chinese model, dictation takes upstream's Two-language path, then its
  single-language path, as before, which in `zh-HK` writes Mandarin speech as Cantonese.
- Choice: each reading's score is its words' confidence times their duration, summed, in seconds. The
  highest score among readings with text wins; ties go to the dictation language. A Mandarin winner
  leading the Cantonese reading by less than 0.3 s gives way to it when the Cantonese reading writes a
  Cantonese-only character (嘅, 咗, 喺, 佢, 哋, 啲, …). A Chinese winner leading the English reading by
  less than 0.5 s gives way to it when more than half of the Chinese winner's words are in Latin
  letters (`ForkThreeLanguage.latinShare`: each run of Latin letters is one word, every other
  character but spaces and punctuation one more), since the Chinese models write a short English
  sentence in English too and score it close. The winner's text is inserted as Apple wrote
  it, Cantonese colloquial characters included, apart from the English words below; readings are
  never merged. No text in any reading
  throws the usual no-speech error. The readings run two at a time (`ForkThreeLanguage.maximumReadings`):
  Derek888 refuses a third ("Maximum number of recognizers reached"). A reading that still fails
  beside the others (`insufficientResources`) is read again alone, once, 0.3 s later; every
  reading still failing falls through to the paths above. A cancelled reading asks Apple to end its
  analysis (`cancelAndFinishNow`) and counts as failed, never as a reading that heard nothing.
- English words: when a Chinese reading wins and the `en-US` reading has words,
  `ForkThreeLanguageEnglishWords` respells the winner's Latin-letter words the way the `en-US` reading
  wrote the same stretch of audio (`Clian` → `client`, `branchmerge` → `branch merge`, `prom` →
  `prompt`). Of the up to three `en-US` words over a Latin word, only the consecutive ones spelled
  most like it are used, so a Chinese character `en-US` heard as English next to it (`會` as "Hui")
  isn't added. Chinese characters, digits, punctuation, and words with digits are never replaced. A
  word stays when the Chinese reading is at least 0.9 sure of it, it is an acronym of up to five
  capitals or a vocabulary word, the other Chinese reading wrote it the same way, or an `en-US` word
  is a stop word, shorter than three letters, or not among the English words of Hex's own typing
  model (`ios/HEXKeyboard/TypingModel/en.hextm`). A misspelling needs a spelling similarity of 0.55
  and `en-US` at least 0.5 sure and at most 0.15 less sure than the Chinese reading. A real word is
  never split into several words, and one of three letters or more gives way only to a longer or
  shorter form of itself (`prom` → `prompt`), while the Chinese reading is at most 0.85 sure of it
  and `en-US` at least 0.5 and as sure. A vocabulary word is written as the vocabulary spells it. It
  runs whenever three-language dictation does, with no setting of its own, and reads only the
  readings already taken, so no recogniser is added. The typing model is mapped once per process,
  as the readings start, and read off the main actor; UIKit's dictionary isn't used, since its first
  lookup of a misspelling in a process takes about 0.4 s on the main actor (iOS 27.2 simulator).
  Without the English model or a Latin word in the winner, or when English wins, the text is the
  winner's as before; without the English model the typing model isn't read either.
- Live words (the keyboard's preview while it records): live results carry no confidence, so after
  1 s of audio, and every 1.5 s after that (up to 12 s of audio), the recording so far is read again
  the way the dictation is (`ForkThreeLanguage.readAll`), one language at a time, and scored.
  `ForkThreeLanguage.LiveLeader` shows `pick`'s first choice and moves to another only after `pick`
  chooses it at two scorings in a row (0.6 s of audio apart at least), so the words follow the
  language the dictation will be inserted in without flipping. Only the shown language's
  `AppleLiveTranscriber` runs: it starts when that language is first shown or changes, and once
  ready it is fed the recording from its start, so the preview never holds more than two analyses,
  its recogniser and one scoring reading. An iPhone refuses analyses past a small number at once
  (`SFSpeechErrorDomain` 16, `insufficientResources`, seen on Derek888 with three recognisers and
  three scoring readings), which left the preview at "Listening" and then closed it. Nothing shows
  before the first scores. After the last scoring the shown language stays; a language change after
  12 s shows only in the inserted text. A language whose recogniser gives up is no longer scored or
  shown and the next scoring picks another; once settled, or with none left, or when no scoring
  succeeds in those 12 s, or when the scoring audio can't be written, the live words go and the
  dictation goes on. The inserted text and the pick are unchanged.
- Language downstream: both hooks keep the dictation language for the rest of the pipeline (formatting,
  translation source, and the keyboard's `noteKeyboardDictation`), as Two-language does, so the
  language Automatic recorded for the keyboard never changes with the winner.
- Models: upstream downloads and reserves only the dictation language's model and releases it when
  that language changes, so iOS may reclaim the other two. Each time Hex opens or becomes active with
  the lab on and a dictation language among the three, `ForkThreeLanguage.prepareModels()` (called
  from `forkVocabularyLinks()` in `ios/HEXMobile/Fork/VocabularyLink.swift`, one run at a time)
  keeps all three reserved and downloads any that isn't installed. A model reads as installed only to
  a process that has reserved it, and the app and the keyboard hold separate reservations, so the
  keyboard reserves the three before each check of what's installed (`usableLocales`), for the
  dictation and for the live words, when the dictation language is one of the three. Reserving
  releases the oldest other languages when at `AssetInventory.maximumReservedLocales`; with a limit under three nothing changes. The keyboard
  never downloads.
- Log: `anomaly.hex.mobile` category `fork-three-language` records each dictation's pick, the
  three scores, whether the Cantonese reading wrote Cantonese-only characters, failed readings, and the
  seconds the readings took, how many English words were respelled (`english=`), and readings left out for a missing English model (`missing=`); a dictation that doesn't use three languages logs `skipped=` with the
  reason (`lab-off`, `dictation-module`, `language=…`, or `not-installed=…`), and
  `prepareModels` logs what it starts downloading (`downloading=…`) and how each download ended. The same decisions, the newest 50, go to the App Group's
  `Library/fork-three-language.json` (event, detail, scores, process, time, and each first-time
  reading failure's `NSError` domain and code in `errors`, and the count of respelled English words in
  `english`), since an iPhone's past
  system log can't be read without root on the Mac:
  `xcrun devicectl device copy from --domain-type appGroupDataContainer --domain-identifier
  group.io.veraze.hex.mobile --source Library/fork-three-language.json`. Never what was said.
- Unverified on an iPhone: the 0.3 s margin and the scores come from 16 synthetic clips read on a Mac
  (DER-165), the English words' thresholds from 262 synthetic qa- clips read on a Mac (HEX-32; 60 of them are
  the test fixture), and
  the time and memory of three readings at once, in the keyboard especially, haven't been measured.

## SenseVoice（中文）

Labs › SenseVoice（中文）, off by default: SenseVoice-Small (FluidAudio's
`FluidInference/sensevoice-small-coreml`, int8 encoder on the Neural Engine) writes the final text for
English, Mandarin, and Cantonese dictation settings when it can read the recording. Apple does not
transcribe the recording again when SenseVoice returns text, regardless of the language it detected.

- When: the switch is on, the model is downloaded, and the dictation language resolves to English, Mandarin,
  or Cantonese in any region (`ForkSenseVoice.skipReason`). Only dictations Apple's speech recognition
  would transcribe: Dropline and the keyboard's Parakeet come first, as before. Otherwise everything runs
  as without the lab.
- Final text: the whole recording is read again once it stops, in pieces of at most 15 s cut at the quietest
  300 ms (`ForkSenseVoiceSegments.pieces`). Pieces SenseVoice heard in another language than most of the
  audio are read again in that one. Any result with at least one letter or number is used, with no
  language or text-density check (`ForkSenseVoice.textReason`). A recording over 120 s (checked before
  decoding), too little memory for the read (`ForkSenseVoiceBudget.allowsRead`, below), a model not loaded
  in this process, a load or read error, or a result with no letters or numbers falls through to
  three-language dictation and then upstream's paths on the same recording. A dictation never waits for
  the model. The app loads it as Hex prepares its Apple Speech engine (in place of Apple's model, below),
  as a recording starts, and once the
  download finishes, unless Dropline is selected, and a dictation it couldn't read yet starts the load too; it then stays loaded while the app runs, so Keep mic warm's dictations,
  the keyboard's included, are read in the app. The first load of a new build compiles the encoder for the
  Neural Engine, 23–31 s on a Mac (Encoder below) against 0.1 s for later loads. Custom vocabulary doesn't steer
  SenseVoice (it takes no hints); Word replacements, learned fixes, and vocabulary spellings still apply
  afterwards, as the Labs card says.
- The final-text rule lives in `ios/HEXShared/Fork/ForkSenseVoice.swift`.
  `ios/HEXMobileTests/Fork/ForkSenseVoiceTests.swift` covers which results count as text and how English
  is written. `ios/HEXMobileTests/Fork/ForkSenseVoiceModelTests.swift` has an opt-in test for the final
  path using an English recording. The existing `ForkSenseVoice.transcribe` hooks in
  `ios/HEXMobile/AppleSpeechTranscriber.swift` and `ios/HEXKeyboard/KeyboardSpeech.swift` are unchanged.
- In the keyboard (`ForkKeyboardSenseVoice`), as upstream runs Parakeet there (`KeyboardParakeet`): the
  keyboard measures its limit (footprint plus `os_proc_available_memory`, which Parakeet's `warmUp` also
  records as `experiments.keyboardParakeet.keyboardLimit`) each time it opens, and after its first frame
  and launch work decides (`ForkSenseVoiceKeyboard.decide`): nothing while Dropline is selected (a model
  already loaded stays for its fallback); let the model go where SenseVoice no longer reads the keyboard's
  dictation, or where Parakeet's plan picks a model or the process holds one (never both models in one
  keyboard); keep a loaded one; otherwise load it off the main thread where the limit is at least 149 MB,
  92 MB is free, no memory warning came in the last 5 minutes (`KeyboardParakeet.reloadAfterWarning`), and
  Core ML lists a Neural Engine. A load whose Neural Engine memory (iOS 27) didn't rise by 100 MB
  (`KeyboardParakeet.neuralEngineEvidence`) is let go and set aside for that process. The model then stays
  while the keyboard's process lives; only a memory warning lets it go (a read under way keeps it until it
  ends). Its dictations never load it: until it has loaded, they go to three-language dictation and Apple's
  speech recognition (`fallback not-loaded`).
- Keep mic warm: while the lab is on, Settings › Dictation › Keep mic warm always shows
  (`DictationController.showsKeepMicWarm`), with Off, 5m, 15m, and 1h. Upstream hides it at Off where the keyboard
  dictates by itself (`KeyboardSelfDictation.dictatesItself`: iOS 26, the keyboard has its speech model and the
  memory to start, and it hasn't opened Hex for a dictation in 7 days), which leaves a keyboard that can't hold
  SenseVoice (a limit under 149 MB) no way to reach it. With the lab off the row behaves as upstream. Nothing else
  about the warm session changes: picking a duration stores it in the App Group and starts the session at once;
  while it is warm the keyboard's Dictate only sends start and stop, the app records, and SenseVoice reads the
  dictation in the app (`process` `app` in the log, App in Recent dictations) when the app dictates with Apple
  Speech and Dropline isn't selected. A dictation restarts the timer as it starts and as it finishes without an
  error, and the timer doesn't run out while a dictation records or transcribes. When it runs out the session ends,
  and the keyboard's next Dictate opens Hex to warm it again (below) unless the keyboard reads with SenseVoice
  itself; picking a duration again, Open Hex in a keyboard line, or the Warm Hex Keyboard shortcut warms it too. A
  pick stays: `keyboardDictatesItself` only picks the default while nothing is stored, and
  `reviewWarmDurationForKeyboardDictation` runs once, as Hex first launches with it on iOS 26, so a duration picked
  after that launch stays.
- Warm again from Dictate (`ForkSenseVoiceWarmRestart`): once the warm session is over, while the lab is on, its
  model is downloaded, the dictation language is one SenseVoice covers, Dropline isn't selected, and Keep mic warm
  isn't Off (`KeyboardBridge.warmDuration`, as Settings shows it), a keyboard that doesn't read with SenseVoice itself
  (its model neither loaded nor loading in that keyboard, which never loads it under a 149 MB limit, and no Parakeet
  loaded or loading there) hands Dictate to Hex. `ForkKeyboardSenseVoice.warmRestartReason` gives `.openedHex` before upstream's
  reason in `KeyboardViewController.syncLocalDictationAvailability`, so the route is `.opensHex(.openedHex)`, which
  from iOS 26 shows no line and opens Hex with the cold start's link (`hex-dictation://keyboard/record` with the
  keyboard's job and style, `KeyboardViewModel.dictateWhereUnavailable`), as Dictate did before iOS 26. Dictate, the
  bar's Hex mark, and the full keyboard's Hex key (tap or hold) do so; Auto-start then starts nothing (it never opens
  Hex), and the Hex key doesn't open the keyboard's capture at touch-down. Hex runs upstream's cold start unchanged
  (`DictationController.handleKeyboardLaunch`): it warms the mic again for the picked duration and records the
  dictation at once, if it is ready within 10 s of the link (`KeyboardLaunchRequest.handoffWindow`; later it warms
  without recording, "Timed out"), and the app's SenseVoice reads it. You go back to the app with iOS's ◀ in the
  status bar or a swipe along the home bar; Hex records in the background meanwhile, so what is said once Hex
  records is kept, while words before that (the switch to Hex) are not. The keyboard shows the recording, its Done stops it, and the text goes into the field once
  the keyboard is on screen there, within 30 s of the result, else Paste dictation offers it for 10 minutes. Later
  dictations go through the warm session without leaving the app. While the session runs, its route comes first, so
  this changes nothing then; with the lab off, Off, Dropline selected, or a keyboard that reads with SenseVoice itself,
  the reason is nil and upstream's stands. Only the first Dictate once the session's time has run out opens Hex
  (`ForkSenseVoiceWarmRestart.hold`): while Hex's last snapshot still has time left (`expiresAt`) but Hex isn't
  answering it (iOS ended or suspended Hex, or its microphone stopped), and for the picked duration after Dictate last
  opened Hex (`fork.senseVoice.warmRestartOpenedAt`, written by `ForkKeyboardSenseVoice.noteOpenedHex` beside
  upstream's `recordHandedToHex`), the reason is nil and the keyboard dictates as it does without the lab (Apple's
  speech recognition). A session runs out at least the picked duration after the opening that warmed it, so the hold
  never stops the first Dictate after it runs out. Each opening and each hold go to
  `fork-sensevoice.json` as `warm-restart` (`opened Hex`, `hex-not-answering: … s of the warm session left`, or
  `opened-recently: Hex opened … s ago, Keep mic warm …`), each hold once (`fork.senseVoice.warmRestartHeld`, across
  keyboard processes) and none within 10 s of the opening (`KeyboardLaunchRequest.handoffWindow`), where Hex's
  handoff reads as a hold until its recording runs. As with any cold start, Hex records `keyboard.handedDictationToHex`, so
  `keyboardDictatesItself` reads false for 7 days or until the keyboard finishes a dictation by itself, which changes
  only Keep mic warm's default where nothing is stored, and the capture probe log (`keyboard-capture-probe.log`)
  says "short of memory, Dictate says so with Open Hex" as the route changes, its line for `.openedHex`.
- Unverified on an iPhone: that the keyboard opens Hex on iOS 27.2.1 (the same `ContainingAppOpener` as upstream's
  Open Hex; seen in the iOS 27.2 simulator), and the time from Dictate to Hex recording there.
- In the background (iOS 27): the iOS 27 release notes (179282606) say the system restricts background
  Neural Engine access as it does the GPU, and the Background Inference entitlement's documentation
  (`com.apple.developer.background-tasks.continued-processing.inference`) says the system requires it for
  any Neural Engine access while an app is in the background, with or without a continued-processing task.
  The app carries it (`HEXMobile.entitlements`), since Keep mic warm's dictations are read while Hex is in
  the background. The keyboard reads while it's on screen and doesn't need it. That its absence is why every
  background read on an iPhone under iOS 27.2.1 fell back (`error com.apple.CoreML 0`, 2026-11-29) is
  inferred, not reproduced: on macOS 27.2 a harness app read on the Neural Engine hidden, as an accessory,
  and with no Dock icon; the simulator has no Neural Engine; and an ad-hoc-signed build carrying the
  entitlement doesn't launch in the simulator.
- Unverified on an iPhone: that the entitlement ends those fallbacks, and that the daily build signs and
  installs with it (a Release build with its settings signed with it on a Mac, and the team profile then
  carried the key).
- Encoder (`ForkSenseVoiceShapes`): FluidAudio's encoder declares five input lengths (128, 256, 512, 1024,
  and 1800 frames), and Core ML compiles every one for the Neural Engine on a build's first load, since an app
  update clears its cache. SenseVoice reads at most 15 s (251 frames) at a time, so Hex loads a copy that
  declares only 128 and 256: its `model.mil` without the other three and with 256 as the default, and its
  `coremldata.bin` with the default shape's two length bytes changed, made once beside the downloaded encoder
  (`SenseVoiceSmall_int8-256.mlmodelc`, its weights an APFS clone). An encoder whose files don't match is
  loaded as it is. Measured on a Mac (M4 Max, macOS 27.2) with the first load's compile: fp16 with five lengths
  86–99 s and 112 s at background priority (`taskpolicy -b`), 537 MB of Neural Engine memory after reading;
  int8 with two 22.6 s and 31.4 s, 227 MB. The copy's description still lists five lengths, and Core ML raises an
  Objective-C exception for one it lacks, so `ForkSenseVoiceEngine.read` cuts longer audio into 15 s pieces
  (a live tail outgrows that when rounds are skipped) and never sends more than 256 frames. Core ML allocates
  the logits each read: an output backing failed every read on an iPhone under iOS 27.2.1 (`Output backings
  cannot be used for a dynamic output feature named 'ctc_logits'`), though not on a Mac.
- Memory (`ForkSenseVoiceBudget`), in `KeyboardParakeetBudget`'s terms: SenseVoice keeps 60 MB of
  footprint once it has read (measured on a Mac: 28 MB from the load, which Core ML keeps even after the
  engine goes, and 20 MB of logits for the 128- and 256-frame buckets; 48–59 MB after 2 to 120 reads), so
  the keyboard records at up to 91 − 42 + 60 = 109 MB with it (Parakeet's recording footprint with
  Parakeet's load rise swapped for SenseVoice's), and needs a limit of 109 + 16 (Parakeet's transcription
  rise, above SenseVoice's 13 MB of logits and 1 MB of input for a 15 s piece) + 24 (Parakeet's margin) =
  149 MB. That leaves 40 MB above the recording, more than the 32 MB the keyboard's next dictation needs to
  start (`KeyboardLocalDictation.startHeadroomNeeded`), the room "Not enough memory to dictate here"
  checks. A load needs 60 + 32 = 92 MB free, so SenseVoice's whole footprint, logits included, still
  leaves those 32 MB. A read needs what a Parakeet transcription needs, 24 MB and 0.5 MB a second of audio
  (`KeyboardParakeetBudget.transcribeHeadroom`; FluidAudio's converter holds the recording for both):
  up to 32 s of audio at the recording footprint of a 149 MB keyboard. The app passes these by far. The
  Neural Engine's copy of the model (227 MB on a Mac) is left out, as Parakeet's is, as outside the
  footprint iOS limits; iOS 27 may count it there (the log's `neuralFootprint`). Unmeasured on an iPhone:
  SenseVoice's footprint there, the Neural Engine's share of it, and whether Parakeet's 42 MB is all of its
  share of the 91 MB.
- Labs card: once the model is on the iPhone and the lab is on, a line under the switch says whether the
  keyboard runs it, in Parakeet's Settings › Dictation words (`KeyboardParakeetStatus`) with SenseVoice's
  numbers: "This iPhone's keyboard has 120 MB; the model needs 149 MB, so it uses Apple's speech
  recognition.", or "This iPhone's keyboard has 177 MB; the model needs 149 MB." over what the keyboard
  last said (`ForkSenseVoiceKeyboardStatus`, `fork.senseVoice.keyboardState*` in the App Group): Getting
  ready, Ready in the keyboard, the free memory against 92 MB, after a memory warning, no Neural Engine, or
  a load that failed. Where Parakeet takes the keyboard: "The keyboard uses Hex's speech model for this
  language instead of SenseVoice." Before the keyboard has measured its limit: "Downloaded. The keyboard
  gets it ready the next time it opens."
- Recent dictations (`ForkSenseVoiceRecentDictations`): under that line, the newest 10 `transcribed` and
  `fallback` records in the log (below), newest first. Each row has its time (HH:mm, with the date before
  today), App or Keyboard (the process that read it, so Keep mic warm's keyboard dictations show as App),
  and SenseVoice, or Apple with the fallback's reason: Not enough memory, Model loading, Model not loaded,
  Load failed, Recording too long, No words heard, or Error. Older fallback records can still show
  Heard as English or Too few words. Never what was said. Other records (`skipped`, `live`, `loaded`,
  `load-failed`, `released`, `apple`, `keyboard`, downloads)
  aren't listed. The log is read as the card appears and as Hex returns to the foreground. A log over 2 MB (more than 50 records take, even with the longest error chains),
  or one that doesn't decode, shows "No dictations yet", as an empty one does; the next dictation keeps the
  newest 50 records of a bigger log and starts an undecodable one over (`Record.append`).
- Live words (keyboard only; the app shows none): every 2 s of audio the recording after its last settled
  stretch is read; a tail of 8 s settles at a pause, and one of 13 s at its quietest point anyway, so a
  round's cost doesn't grow with the recording. A round due while the last one reads is skipped, so
  SenseVoice reads one thing at a time. Only once the model has loaded in this keyboard (before that, the
  keyboard's other live words run, three-language and then upstream's, logged as `live` `not-loaded`), and
  where the keyboard has room for a 15 s read and Core ML lists a Neural Engine: on a Mac's CPU (as in the
  simulator) a round took up to 1.05 s, against under 0.1 s on its Neural Engine. With the model loaded
  and room for the dictation's read but not that one, the dictation has no live words (`live` `memory`),
  not Apple's; with no room for any read it falls back, and its live words are the keyboard's other ones.
  The first settled stretch's language is kept. A load or read error, or a memory warning that lets the model go, ends the
  live words for that dictation; a later dictation in a keyboard whose load failed uses the keyboard's
  other live words.
- Apple beside it (`ForkSenseVoiceApple`): while SenseVoice writes a dictation, Apple's speech recognition
  doesn't run for it. Where SenseVoice reads the app's dictations (`readsAppDictations`: the lab on, the
  model downloaded, a language it covers, Dropline not selected, no failed load), the app's Apple Speech
  engine makes its analyzer as it prepares (`AppleSpeechTranscriber.prepare`) but doesn't prepare it
  (`apple` `not-prepared`) and loads SenseVoice instead, and the analyzer goes once SenseVoice writes a
  dictation. The keyboard's dictation reaches SenseVoice before Apple's model is checked, installed, or
  built (`KeyboardSpeech`), and while SenseVoice's model has loaded in the keyboard with room to read, its live
  words are SenseVoice's or none (`ForkSenseVoiceLiveWords.take`). A dictation that falls back (any `fallback`) runs
  Apple's path in full, and Apple's model loads as it reads. On a Mac (macOS 27.2, 5 runs each in a fresh
  process, so Apple's speech service starts without the model), preparing took 22 ms and held 6 MB in that
  service; without it a single-language reading of 4–16 s of audio took 22–27 ms longer (0.12–0.30 s
  against 0.10–0.28 s) and three-language dictation's readings 13–17 ms longer (0.21–0.63 s against
  0.19–0.62 s), since both load the model as they read (70–99 MB in the service for one language,
  165–218 MB for three). Unmeasured: an iPhone, and a model the system has dropped from memory since it
  was last read. Where SenseVoice can't write the app's dictations, Apple's model is prepared as before; a
  keyboard that never loads SenseVoice (a limit under 149 MB) runs Apple's live words and final text as
  before, its dictations falling back as `not-loaded`. Asset upkeep stays: the dictation language's
  reservation and download as Hex prepares, three-language dictation's as Hex becomes active
  (`prepareModels`), and the keyboard's lookups of Apple's languages (its language switch, the
  dictation's language). No model loads for them, and a fallback can't read without its models. A lab
  turned off while Hex runs leaves Apple's model to load with the next dictation; the next launch
  prepares it as before.
- Spelling: Simplified output goes through Apple's ICU `Hans-Hant` transform (Taiwan forms), then a
  Cantonese reading takes Hong Kong forms (係, 裏, 着, 啓, 衞), and 松/面 become 鬆/麵 by context
  (`ForkSenseVoiceText`). No OpenCC.
- Features: `ForkSenseVoiceFeatures` computes the encoder's input (Kaldi log-mel, LFR, FunASR's CMVN)
  instead of FluidAudio's `SenseVoicePreprocessor` model, whose CPU convolution returns different features
  on every call once audio passes about 4.5 s on a Mac (macOS 27.2; not in the iOS 27.2 simulator, unknown
  on an iPhone), which made whole stretches read as "The." or nothing. The two agree within 2e-4 where the
  model is stable.
- Model files (`ios/HEXMobile/Fork/ForkSenseVoiceSettingsCard.swift`): opening Labs with SenseVoice
  enabled or turning it on checks the disk after any earlier download or removal and can prewarm
  an installed model after the load cooldown. An installation
  is complete when it has `.hex-complete`, `SenseVoicePreprocessor.mlmodelc`,
  `SenseVoiceSmall_int8.mlmodelc`, and `vocab.json`. If any are missing, FluidAudio resumes the int8
  download into `SpeechModels/sensevoice-small` in the App Group and skips files already present.
  A successful download marks the installation complete, removes the old fp16 encoder, and starts
  warming the model if the app can use it. Turning the switch off cancels the download without
  deleting files; a failed or stalled download turns the switch off and can resume next time.
  Remove model turns the switch off and deletes the folder.
- Load recovery (`ios/HEXShared/Fork/ForkSenseVoice.swift`): the app waits for an in-flight load
  before downloading or removing files. Dictation falls back without waiting while those files
  change. A real load failure has a 30-second cooldown, after which the next eligible trigger
  can retry; a new installation clears the failure immediately. This protection is in-process
  only: if a keyboard with enough memory is loading SenseVoice, the app does not wait for the
  keyboard before removing files. The reported incident was an app loader failure; the reporting
  keyboard's 77 MB limit was below the existing 149 MB load threshold.
  `ios/HEXMobileTests/Fork/ForkSenseVoiceLifecycleTests.swift` exercises loading during download,
  removing during a load, and recovery after a failed load.
- Log: `anomaly.hex.mobile` category `fork-sensevoice`, and the newest 50 records in the App Group's
  `Library/fork-sensevoice.json`: `transcribed` (with engine `SenseVoice-Small` and the detected language),
  `fallback` (`too-long`, `memory`, `loading` (the app), `not-loaded` (the keyboard), `load-failed`,
  `empty`, `error …`; `english` and `sparse` appear only in older records), `skipped` (`not-installed`
  when the model isn't downloaded), `live` (rounds, skipped rounds, the longest round, `not-loaded`, `memory`,
  or a read's `error …`), `loaded` and
  `load-failed` (the load's seconds and peak footprint), `released` (`memory warning`, `parakeet`, `off`, or `not on the Neural Engine`), `apple`
  (`not-prepared`: the app prepared its Apple Speech engine without Apple's model), `keyboard`
  (why the keyboard didn't load it as it opened, once in a row per reason: `too-small` with the limit,
  `shortOfMemory` with what was free, `noNeuralEngine`), `download-started` (source and missing
  filenames, for example `labs-appear missing=vocab.json`), `downloaded`, `download-failed`,
  and `removed` (`explicit`, after a successful removal), with the process and, where they
  apply, the detected language, audio and wall seconds, and peak footprint. The app's
  dictations and loads add `state`, the app's `UIApplication` state as the work started (`active`,
  `inactive`, `background`). Errors (`fallback` and `live` `error …`, `load-failed`) add `error`: the error
  and the ones under it (`NSUnderlyingErrorKey`, else the first of `NSMultipleUnderlyingErrorsKey`), at most
  5, each with its domain, code, description, and its debug description and failure reason where the
  description doesn't say them, each text over 500 characters cut to its start and last 150 around "…"
  (`ForkSenseVoice.ErrorLink`). A read error adds the `piece` that threw (`2/3`), its `frames`, the encoder
  `bucket` they were padded to, and as `language` the language it was read in (none: detected). Errors and loads add
  `units` (the encoder's compute units), `devices` (what Core ML lists), `neural` and `neuralFootprint`
  (the Neural Engine memory the process held outside and inside its footprint, in MB; the process's from
  iOS 27, 0 before), `available` (`os_proc_available_memory` in MB, 0 where iOS sets no limit), and `os`.
  Records are written on a serial queue, under an exclusive `flock` on `fork-sensevoice.json.lock` beside
  the log, since the app and the keyboard both write it; nothing waits for them. Never what was said.
- Unverified on an iPhone: per-round time, the Neural Engine path, the keyboard's memory, and the first
  load's time were measured on a Mac and in the simulator only (DER-187).

### Verify the SenseVoice lifecycle

From the repository root, run the following in Bash with Xcode 27.2 and a readable English test WAV
in `WAV`. Pass each download pattern in its own `--include` argument. Ad-hoc signing gives the
simulator app access to the App Group diagnostic log; it does not use a developer certificate.

```bash
set -euo pipefail
test -r "$WAV"
Q=$(mktemp -d "${TMPDIR:-/tmp}/qa-sensevoice-lifecycle.XXXXXX")
SIM=$(xcrun simctl create "qa-sensevoice-lifecycle-${Q##*.}" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro \
  com.apple.CoreSimulator.SimRuntime.iOS-27-2)
uvx hf download FluidInference/sensevoice-small-coreml \
  --revision 74bdbe74b2258f25b5400db72f6cbfbef7c74ded \
  --include 'SenseVoiceSmall_int8.mlmodelc/*' --include 'SenseVoicePreprocessor.mlmodelc/*' \
  --include 'config.json' --include 'vocab.json' --local-dir "$Q/qa-int8"
cd ios
./scripts/fetch-cleanup-model.sh
mise x xcodegen@2.48.0 -- xcodegen generate --quiet
X=(-project HEXMobile.xcodeproj -scheme HEXMobile \
   -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath "$Q/qa-DD" \
   -parallel-testing-enabled NO \
   CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO)
xcodebuild build-for-testing "${X[@]}"
export TEST_RUNNER_HEX_SENSEVOICE_MODEL="$Q/qa-int8"
xcodebuild test-without-building "${X[@]}" \
  -only-testing:HEXMobileTests/ForkSenseVoiceLifecycleTests \
  -resultBundlePath "$Q/qa-lifecycle.xcresult"
TEST_RUNNER_HEX_SENSEVOICE_ENGLISH_AUDIO="$WAV" xcodebuild test-without-building "${X[@]}" \
  -only-testing:HEXMobileTests/ForkSenseVoiceModelTests/testEnglishRecordingUsesSenseVoice \
  -resultBundlePath "$Q/qa-english.xcresult"
```

Expect three lifecycle cases and one real-model English case to pass, with none skipped.

## Merging an App Store tag

`fork/daily.sh` merges the newest `ios-beta-appstore-X.Y.Z` tag against the tag this branch last merged,
not against git's own merge base. App Store tags are release trees beside `dev` (1.0.3 and 1.0.4 add
pull requests to a dev commit), so git's merge base would be the last dev commit both tags share, and
every change a release tree carries beside dev would conflict with dev's later version of it in files
the fork never touched. Against the last merged tag, only the fork's changes can conflict.

The script applies the fork's changes (this branch against its last tag, as one commit) to the new tag
in `~/.hex-fork/ios-src` and commits the result with two parents, this branch and the tag. On a
conflict it stops with exit 23 and leaves the work there: `HEAD` is the new tag, and the conflict
markers put upstream's lines under `HEAD` and the fork's under "Fork changes on ios-stable at <sha>".
Resolve each file by taking upstream's version and re-applying only the hooks listed under "Upstream
files the fork changes", `git add` it, then run `fork/daily.sh --continue-ios`, which commits the
merge, builds, pushes, and installs. Don't run `git commit` there. When the right resolution isn't
clear, run `git -C ~/.hex-fork/ios-src cherry-pick --abort` and report the conflict.
