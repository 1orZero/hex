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
| `ios/HEXMobile/DictationController.swift` | `finishRecording()`: `activeTranscriber.transcribe(` becomes `activeTranscriber.transcribePreferringDropline(` with the same arguments | The app's dictation-finish point: Dropline or Qwen first, the local engine on failure. |
| `ios/HEXMobile/ContentView.swift` | `homeView`: `ForkDroplineSettingsCard()` and a blank line after the Settings pages card (`.padding(.top, 8)`) | Adds, selects, and deletes the provider. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `KeyboardTranscription.transcribe(_:hints:audioSeconds:)`: `if let dropline = try await ForkKeyboardDropline.transcribe(url, hints: hints) { return dropline }` as its first line | The keyboard's own dictation: Dropline first, the keyboard's local engines when Dropline isn't selected or fails. |
| `ios/HEXKeyboard/KeyboardLiveDictation.swift` | `resolve()`: `if let source = ForkDroplineLiveWords.source(sampleRate: sampleRate) { attach(source); return }` as its first line (1 line) | While Dropline is selected, the keyboard's live words are Dropline's drafts (`ForkDroplineLiveTranscriber`) and Apple's speech recognition doesn't start. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `warmUp(memoryWarned:)`: `if ForkDroplineSettings().isSelected { return }` after the `notedLaunch` block that follows `recordKeyboardLimit` (1 line) | The keyboard doesn't load its speech model while Dropline is selected. |
| `ios/HEXKeyboard/KeyboardLocalDictation.swift` | `begin(in:microphone:pressedAt:armed:)`: `ForkDroplineRecognition.prepare()` after `let jobID = UUID().uuidString` | Opens the Dropline session as the keyboard starts recording (best effort). |
| `ios/HEXKeyboard/KeyboardLocalDictation.swift` | `finishRecording(jobID:)`: one empty-text guard after the interrupted-job branch | Returns to idle so the keyboard can withdraw any live draft it still controls. |
| `ios/HEXShared/DictationPipeline.swift` | `format(_:language:)`: wraps the final vocabulary spelling in `ForkTranscriptRules.apply` (one line) | Runs the fork rules after styling and before Lowercase. |
| `ios/HEXMobile/HEXMobileApp.swift` | `.forkVocabularyLinks()` on `ContentView`, before its `.onOpenURL` (1 line) | Adds a second URL handler for vocabulary links, since upstream's handler ignores hosts other than `keyboard`, folds in the Mac's vocabulary, and readies three-language dictation's models each time Hex becomes active. |
| `ios/HEXMobile/CustomVocabularyEditor.swift` | `.onReceive(… .forkVocabularyChanged)` after upstream's `.onReceive(… .hexWordsListsDidChange)`, which follows the editor's `.onAppear` (3 lines) | Reloads the editor's cached list after a link or the Mac's vocabulary changes it; otherwise the editor's next add or remove writes its stale list back. |
| `ios/HEXKeyboard/KeyboardViewController.swift` | `viewWillAppear(_:)`: `ForkMacVocabulary.apply()` after `super.viewWillAppear(animated)` (1 line) | Folds in the Mac's vocabulary as the keyboard comes on screen, before the keys and dictation read the list, so the iPhone gets it without opening Hex. |
| `ios/HEXMobile/AppleSpeechTranscriber.swift` | `transcribe(_:vocabulary:)`: `if let threeLanguage = await ForkThreeLanguage.transcribe(…) { … }` before the `// Labs › Two-language dictation` comment (4 lines) | The app's Apple Speech dictation reads the recording in English, Cantonese, and Mandarin when three-language dictation applies, else runs upstream's Two-language and single-language paths unchanged. |
| `ios/HEXKeyboard/KeyboardSpeech.swift` | `transcribe(_:hints:)`: the same `if let threeLanguage = …` block before the `// Labs › Two-language dictation` comment, returning the dictation language with the text (4 lines) | The same for the keyboard's own Apple Speech dictation. |
| `ios/HEXKeyboard/KeyboardLiveDictation.swift` | `resolve()`: `if let three = await ForkThreeLanguageLiveWords.source(for: picked, sampleRate: rate), !self.stopped { self.attach(three); return }` after `guard let self, !self.stopped else { return }` in the lookup task (1 line) | While three-language dictation applies, the keyboard's live words come from `ForkThreeLanguageLiveWords` instead of one recogniser in the dictation language. |
| `ios/HEXKeyboard/KeyboardLiveDictation.swift` | `resolve()`: `if let source = ForkDashScopeLiveWords.source(sampleRate: sampleRate) { attach(source); return }` before the Dropline line (1 line) | While Qwen is selected, the keyboard's live words are DashScope's streaming results. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `KeyboardTranscription.transcribe(_:hints:audioSeconds:)`: `if let qwen = try await ForkKeyboardDashScope.transcribe(url, hints: hints) { noteLanguage(qwen.1); return qwen }` before the Dropline line (1 line) | The keyboard's own dictation: Qwen first, the local engines when it isn't selected or fails. `noteLanguage` tells Translate what I say the dictation language, as the Parakeet and Apple paths do. |
| `ios/HEXKeyboard/KeyboardParakeet.swift` | `warmUp(memoryWarned:)`: `if ForkDashScopeSettings().isSelected { return }` after the Dropline line (1 line) | The keyboard doesn't load Parakeet while Qwen is selected. |
| `ios/HEXMobile/ContentView.swift` | `homeView`: `ForkDashScopeSettingsCard()` and a blank line after `ForkDroplineSettingsCard()` | Opens Qwen's settings page. |

## Fork-only files

- `FORK.md`: this file.
- `ios/HEXShared/Fork/`, `ios/HEXMobile/Fork/`, `ios/HEXKeyboard/Fork/`, and
  `ios/HEXMobileTests/ForkDropline*Tests.swift`: the Dropline private API provider.
- `ios/HEXShared/Fork/ForkDashScope*.swift` (settings, requests, batch, client, vocabulary, recognition, live words),
  `ios/HEXKeyboard/Fork/ForkKeyboardDashScope.swift`, `ios/HEXMobile/Fork/ForkDashScopeSettingsCard.swift`,
  `ios/HEXMobile/Fork/ForkDashScopePage.swift`, and `ios/HEXMobileTests/Fork/ForkDashScope*Tests.swift` (including
  `ForkDashScopeBatchTests.swift`, `ForkDashScopeQwen3Tests.swift`): the Qwen
  (DashScope Beijing) provider. `ios/HEXMobile/Fork/ForkDroplineLocalTranscribing.swift` and
  `ios/HEXShared/Fork/ForkDroplineSettings.swift` also carry Qwen's app hook and the Qwen/Dropline exclusion.
  Design: `docs/design/qwen-dashscope.pen`, `docs/design/qwen-batch/`; plans: `docs/plans/ios-qwen-dashscope.md`,
  `docs/plans/ios-qwen-batch.md`.
- `ios/HEXMobile/Fork/VocabularyLink.swift` and `ios/HEXMobileTests/Fork/VocabularyLinkTests.swift`: the
  vocabulary link.
- `ios/HEXShared/Fork/ForkMacVocabulary.swift` and `ios/HEXMobileTests/Fork/ForkMacVocabularyTests.swift`:
  the Mac's vocabulary on the iPhone.
- `ios/HEXShared/Fork/ForkThreeLanguage.swift`, `ios/HEXShared/Fork/ForkThreeLanguageEnglishWords.swift`,
  `ios/HEXKeyboard/Fork/ForkThreeLanguageLiveWords.swift`, `ios/HEXMobileTests/Fork/ForkThreeLanguageTests.swift`,
  `ios/HEXMobileTests/Fork/ForkThreeLanguageEnglishWordsTests.swift`, `ios/HEXMobileTests/Fork/qa-three-language-lanes.json`,
  and `ios/HEXMobileTests/Fork/qa-three-language-english.json`: three-language dictation.
- `ios/HEXShared/Fork/ForkTranscriptRules.swift`: removes fillers and spaces mixed Chinese and
  ASCII letters or digits in app and keyboard final text for Polished, Casual, and Notes. Live
  previews and Verbatim are unchanged. English fillers are removed only for English, Chinese
  (including Cantonese), or unknown final languages. Notes cleans each list item, drops empty
  items, and closes gaps in numbering. The pangu subset handles Han/ASCII boundaries
  and curly quotes without the full punctuation rules. Tests: `ios/HEXMobileTests/Fork/ForkTranscriptRulesTests.swift`
  and `ios/HEXMobileTests/Fork/qa-transcript-rules.json`.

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
  (`ios/HEXShared/Fork/ForkDroplineLiveWords.swift`). Every 2 s of audio, the recording so far (kept
  at 16 kHz, encoded as the final recording is) goes to `/client/dictate` in the session the final
  text uses, with the custom vocabulary as context, and its `final_text` replaces what shows. Until
  the first text the preview says Listening…, and an empty answer leaves it. At most 2 requests are
  out at once: a round whose time comes while 2 are out is skipped and not made up later. An answer
  of an older round that arrives after a newer round's text showed is dropped. Draft requests also
  stop at 25 in any 60 s (`ForkDroplineRequestWindow`, in memory, one count per process; it counts
  only the requests this process sent): Dropline allows 30 dictations a minute per account, shared
  with the account's other Dropline apps, so the 5 left over are reserved only against this
  process's drafts. Other apps can still use up the account's quota, and a final text refused with
  429 then takes the fallback. The final text always goes out and counts. Past 180 s of audio no request
  goes out and the last text stays. A 429, a missing bearer, a second 401, a token endpoint failure,
  or audio Dropline would refuse ends the drafts for that dictation; a timeout, a network error,
  or another HTTP error leaves the next round going. Pressing ✓ cancels every request still out
  (the connection is dropped; whether Dropline still processes a request it fully received is
  unconfirmed) before the final text is sent. Drafts never record a fallback or run a local
  engine. With Live words Off, none go out.
- Apple's speech recognition doesn't start for live words, and the keyboard doesn't load its
  speech model (Parakeet) as it appears.
- The final text is Dropline's, as before. When its request fails (anything but a missing bearer)
  and the live text last shown covers the recording to within 2 s of where it stopped (same
  recording, handed over within 5 s; `ForkDroplineLiveHandoff`), that live text is inserted and the
  card says 上次改用即時文字. Otherwise, the keyboard's local engine transcribes the recording:
  Parakeet if this keyboard process had it loaded already, else Apple's speech recognition on the
  iPhone, and the card shows the fallback. A cancelled dictation never uses it, and an empty
  `final_text` still ends quietly.
- Dictations Hex records itself (the app, Keep mic warm, Open Hex) have no live words, so they
  send no drafts. The app still prepares its local engine at launch, since its setup and the
  keyboard's handoff wait on it; it doesn't run during a Dropline dictation unless the final text
  fails.
- Unknown: whether Dropline writes each draft into the account's memory (a 2 s cadence doubles the
  drafts a dictation sends), and whether it counts the requests of one session as one dictation.
  The 2 s cadence also doubles the Opus encoding the keyboard does while recording; it hasn't been
  measured on an iPhone.

## Qwen (DashScope Beijing)

A second custom transcription provider, "Qwen（阿里雲百煉）", next to Dropline. The user enters their own
DashScope API key and a Beijing host (`dashscope.aliyuncs.com` or `<workspace>.cn-beijing.maas.aliyuncs.com`)
on its home card's page. Three models, chosen with 模型 on that page (`fork.dashscope.model`, default the stream): the
streaming model `qwen-audio-3.1-asr-flash-message`, the batch model `qwen-audio-3.1-asr-flash` and
`qwen3-asr-flash` (shown as "Qwen-Audio 3.1 串流", "Qwen-Audio 3.1 非即時" and "Qwen3-ASR-Flash").

- Saving first calls `GET /compatible-mode/v1/models` with the key (10 s, ephemeral session, free): only a 200
  stores anything. 401/403 is "金鑰無效", a host outside Beijing is refused without a request, anything else is
  "無法連線到 DashScope". Changing the host later repeats the check with the saved key. A saved key turns Qwen on
  and Dropline off; turning either on turns the other off.
- Settings are `fork.dashscope.*` in the App Group defaults (enabled, host, language, super words, precompiled
  vocabulary ID, disfluency removal, model, last fallback). The key is a Keychain generic password (service
  `anomaly.hex.fork.dashscope`, account `api-key`, access group the App Group, after first unlock), so the keyboard
  reads it with Full Access. Settings never show the key.
- Vocabulary: super words (weight 50, at most 50; separated by commas or any line break), the iPhone's whole list,
  all of the Mac's terms (`fork-mac-vocabulary.json`, beyond the list's 90, with the iPhone list's length and
  size checks), then the caller's recognition hints, whatever the Custom vocabulary switch says; weight 5, at most
  2,000, sent as `parameters.vocabulary`. The keyboard's live task gets the same hints as its final text
  (`ForkDashScopeLiveWords.dictationHints`). No text before the cursor and no sounds-like aliases are sent.
- While recording (keyboard, Show what I say or Type as I speak on), the capture's audio goes out as 16 kHz s16le on
  one WebSocket opened by the first audio (queued until `task-started`, 10 s to start). Ended sentences are settled
  words, the sentence being said is tentative, both converted to Traditional Chinese
  (`ForkDroplineClient.traditionalChinese`). The keyboard doesn't load Parakeet or start Apple's live recogniser.
- When the capture stops the task gets `finish-task` and is parked (`ForkDashScopeHandoff`, one slot, taken within
  5 s, dropped after 15 s) with an ID of the audio it was given (`ForkDashScopeRecordingID`: frame count and the
  first second of samples, the same bytes the keyboard writes to the recording's file). The final text takes the
  parked task only for a recording with the same ID, so a cancelled dictation's text never lands in the next one.
  It waits for that same task, so the recording isn't sent again. If the task didn't hear the whole recording, or
  failed with a timeout, network error, bad response or other HTTP status, the parked task is cancelled and the
  whole recording goes out once on a new task as Ogg Opus (3,200-byte frames). A refused key (401/403), a 429 and a
  task-failed event aren't resent.
- With both switches off nothing connects while recording; the recording goes out in one piece when it stops.
- The app's dictations (Dictate, action button, control center, Siri, keyboard handoffs) send the whole recording
  after it stops (25 s in total; the keyboard has 20 s), through `transcribePreferringDropline`.
- Any failure transcribes the same recording with the local engine and records "上次改用 Apple 辨識：<reason>"
  in Settings. No network is a quick `network` failure. Without Full Access the keyboard sees no key, so it
  behaves as without Qwen and hands the dictation to Hex, whose dictation uses Qwen.
- The batch model sends nothing while recording: `ForkDashScopeLiveWords.source` returns a
  `ForkDashScopeQuietSource` that drops the audio, so the preview stays on Listening…, Apple's live recogniser
  doesn't start and no WebSocket opens. When the recording stops, one
  `POST /api/v1/services/aigc/multimodal-generation/generation` carries it as Base64 Ogg Opus
  (`ForkDashScopeBatch`); the hotwords, vocabulary ID and language hint are the stream's, `keep_dialect` is on, and
  there is no polishing (the 過濾語氣詞並潤色 row is hidden while it is selected). At most 298 s of audio after long
  pauses are cut (`ForkDroplineAudio.encodedRecording(at:maxKeptSeconds:)`; the stream's resend and Dropline stay at
  178 s). The wait is 10 s plus 1 ms per 30 bytes, capped at what is left of the 20 s keyboard or 25 s app budget (the time spent encoding counts); a 502–504 or a network
  error is sent once more when 5 s or more are left. Any failure falls back to the local engine as above; an empty
  `output.text` means no speech. A parked stream answer is dropped.
- `qwen3-asr-flash` behaves like the batch model (quiet source while recording, one request after ✓, local fallback,
  empty text means no speech, 298 s, same timeout and retry rules, no polishing row) with another request
  (`ForkDashScopeQwen3`): `POST /compatible-mode/v1/chat/completions` on the saved host, `stream: false`,
  `asr_options.enable_itn: true` and `asr_options.language` (`zh`, `en`, `yue`; none while the language is
  automatic). The dictionary is a system message whose `content` is `[{type: text, text}]` (a plain string gets a
  400): the words joined by `", "`, super words first, at most 3,000 characters, cut after the last whole word that
  fits; no words, no system message. There are no weights and no `vocabulary_id`. The text is read from
  `choices[0].message.content`; `finish_reason: "length"` or `usage.completion_tokens >= 4095` is
  `invalidResponse`, a reply that only reads the dictionary back (`isEcho`) means no speech, and a Data URI over
  10 MiB is `tooLong` without a request. `ForkDashScopeFailure.isRetryable` (in `ForkDashScopeBatch.swift`) is shared.
- Logs (`fork-dashscope`) hold timings, byte counts, character counts and failure names, never the key, the
  words, the vocabulary or DashScope's error messages.
- Cancelling a run (a dictation that is cancelled) ends it with `CancellationError`: no fallback is recorded and the
  local engine doesn't run.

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
