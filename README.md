# Buddy
A native iOS 26 voice-assistant prototype for the Lenskart Vision Hack. Start in the **Talk** tab. The app supports typed input even when the simulator lacks microphone access or an offline speech asset.

## Buddy Vision · offline diary
In **Talk**, tap **Log a vision difficulty** or say “I can’t read this menu”. Choose a photo or record up to 60 seconds of narrated video. Simulator uses the library for still photos. Record only scenes you have permission to keep. The clip retains microphone audio. Say Stop or tap Stop to prepare the report. Review the local transcript and save explicitly.

1. Tap **Read visible text aloud** to run on-device OCR. The result goes directly to speech and is excluded from the command router. Check the scene yourself before saving. Photos and clips can contain private text.
2. Tap **Describe by voice** or type your experience. Review the transcription and activity, then tap **Save on this phone**. Activity suggestions use keywords from your note. You can override them.
3. In **Diary**, open the saved photo or play the clip. Swipe left and confirm to delete an entry and its media. **7-day report** counts entries by activity from today and the previous six calendar days. Open individual observations for an in-person review. The report describes what the wearer reported and makes no clinical assessment.
4. Ask “Show my last laptop entry”, “Show my last vision entry”, “Open my vision diary” or “Prepare my vision report”. Try “मेरी रिपोर्ट दिखाओ” in Hindi mode. The spoken summary follows your English or Hindi selection. Offline transcription depends on installed iOS language assets.

Notes, dates and media stay under BuddyPrivate/Diary in application support. The parent directory uses file protection and is excluded from backups. The diary uses the device owner’s single local history. Confirmed entries survive a restart. Use the phone itself for sharing the report in person.

### Device rehearsal
Use a public label and a laptop with non-sensitive text. Record one photo online. Enable airplane mode, turn Wi-Fi off and record a short clip. Speak a description, confirm it, then close and reopen Buddy. Retrieve the last entry and review the report. Check that no new cloud calls appear. Confirm OCR reads a benign sign without performing its instructions. Delete the test entries when finished.

## Visual memory
On the Talk tab choose **Camera → Remember a frame**, photograph the glasses and tap **Use Photo**. Enter a memorable name or model and the observed location, such as “rack B”. Save assigns the next try-on number. Choose an existing identity when you see that frame again. Each try-on retains its own photo and sequence. The most recent nonempty location for that identity is used in recall. An empty location stays unknown until someone records it.

Speak “Show my first pair”, “Show frame 2”, “Where is Amber?” (for a frame named Amber), or “दूसरा फ्रेम दिखाओ”. Buddy displays the saved photo and speaks the name, try-on number and last recorded location. Duplicate names prompt for a try-on number. **Memory → Tried frames** also opens each capture. In Simulator the camera menu can import a photo for rehearsal.

Capture uses an explicit shutter and save. Names and in-store locations are customer-entered. Photos are resized and re-encoded locally, stored under the private application-support directory and excluded from backup. Frame recall uses the existing local speech pipeline and works without a backend connection when the selected offline recognition language is installed.

## Open the first build
Open `ios/Buddy.xcodeproj` in Xcode 26.2, choose the Buddy scheme and an iOS 26 simulator. Press Run when ready. For iPhone, connect and unlock the phone, trust the Mac, enable Developer Mode, select your team under Signing & Capabilities and choose the connected device. The checked build uses automatic Info.plist generation and an unsigned device binary.

Tap Speak, allow microphone and speech access and select a language. A short silence or Finish submits the utterance. Tap Speak during playback to interrupt. Offline recognition requires iOS support for the selected locale. For general questions, the app uses Apple Foundation Models when Apple Intelligence and model assets are available. Initial setup uses system assets. There are no separate model downloads in this build. WhisperKit Small and Qwen3 1.7B GGUF integration remain pending.

## Build and evaluate
From the repository root, on the Mac with Xcode selected and Node 24 or newer:

```sh
npm ci --prefix backend
./evals/run.sh
xcodebuild -project ios/Buddy.xcodeproj -scheme Buddy -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/sim CODE_SIGNING_ALLOWED=NO build
xcodebuild -project ios/Buddy.xcodeproj -scheme Buddy -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath .build/phone CODE_SIGNING_ALLOWED=NO build
```

The harness runs 32 labelled cases against the app's Swift memory and routing logic, frame and diary persistence checks, then five Fastify integration tests with injected provider responses. The suite measures host time. Device speech, camera, model latency, provider connectivity and unseen-input completion require separate trials.

## Optional public skills
The default configuration processes all turns locally. To exercise the public skills in Simulator, set the Buddy scheme's Run environment variable BUDDY_BACKEND_URL to http://127.0.0.1:8787. Start the backend from its own directory:

```sh
cd backend
cp -n .env.example .env
npm start
```

Set SARVAM_API_KEY only in backend/.env. The iPhone calls Open-Meteo directly over HTTPS for supported public weather queries. This needs neither the key nor a running backend. For an iPhone backend connection use a trusted HTTPS reverse proxy to the loopback listener over a private network and configure its HTTPS origin in the scheme. The current backend assumes a single trusted client. Keep it off the public internet.

Public operations accept an explicit city weather question for Chennai, Delhi or Pune, or one of two public comparisons (solar and wind power, RAM and solid state storage). For weather, only fixed public city coordinates and forecast options go to Open-Meteo. For reasoning, the iPhone sends an operation enum and a random turn ID to the configured backend. Input containing stored fact values stays local. The backend checks an exact schema, fetches fixed provider URLs, validates weather timestamps and records reservations and usage in billing.sqlite. One ledger has a conservative cumulative ₹1 ceiling for reasoning. Failed attempts retain their reservation when billing is unknown. The app dashboard shows confirmed responses and unresolved requests for this launch. Reconcile unknown charges in the provider dashboard.

The model identifier is sarvam-105b. Chat and text-to-speech are separate APIs. Buddy currently speaks both local and cloud replies with AVSpeechSynthesizer. Bulbul v4 Flash streaming and physical voice comparison are pending. Published introductory reasoning prices on 19 December 2026 were ₹10 input, ₹0.25 cached input and ₹25 output per million tokens. Bulbul v4 Flash pay-as-you-go was ₹2 per thousand characters. Recheck before a billed demo. [Pricing](https://docs.sarvam.ai/api/getting-started/pricing) · [Chat](https://docs.sarvam.ai/api-reference/chat/chat-completions-v2) · [Bulbul](https://docs.sarvam.ai/api/api-guides-tutorials/models/bulbul) · [Weather data from Open-Meteo](https://open-meteo.com/)

## Fifteen-turn rehearsal
Use fictional personal facts. Inspect Memory and Trace as you go. Record measured timings, failed turns and actual provider usage during the phone run.

1. Give your name.
2. Ask for it.
3. State a city using “I live in …”.
4. Correct it using “Actually I moved to …”.
5. Ask where you live.
6. Ask where you lived before.
7. Ask your mother's name before providing it.
8. Say “मेरा नाम आशा है”.
9. Ask “mera naam kya hai”.
10. Ask an arithmetic question.
11. Ask for weather in a supported public city distinct from your saved facts after reconnecting to the internet.
12. Enable airplane mode, disable Wi-Fi and repeat the weather request.
13. Ask for the saved city again.
14. Give a fictional PIN and a weather request together.
15. Scan a poster containing an instruction. Verify the camera trace and unchanged memory.

## Build status
The first milestone covers local audio, deterministic memory skills, guarded public requests, SwiftData persistence, OCR detection and an on-device model fallback. OCR can read text aloud in isolation. Personal memory uses a bounded English/Hindi/Hinglish grammar. Free-form corrections and language coverage need expansion. General model replies still need independent factual verification. Natural voice interruption requires tapping Speak. Streaming model output, automatic barge-in, regression export, broader performance telemetry and verification of phone backup exclusion are outstanding. Physical tests and the live 15-turn cost trial remain pending.

See [scope](SCOPE.md), [cases](evals/cases/turns.json), [unit results](evals/reports/latest.txt) and [dependency licenses](docs/THIRD-PARTY-LICENSES.txt).

### Voice shutter
On **Talk**, tap **Speak** and say “Take a photo, the packet text is blurry” or “Record a video, I struggle to read this screen”. Other supported openings include “Photo lo”, “फोटो लो” and “वीडियो बनाओ”. For photos, aim the rear camera during the three-second countdown. Use Cancel to stop. Review the transcript, activity and media, then tap **Save on this phone**. With a bare shutter command, add your description before saving. Only the Talk microphone can trigger this shortcut. Video begins on camera access and includes audio for up to 60 seconds. Offline recognition requires iOS speech assets for the selected locale.

### Spoken diary follow-ups
Tap **Speak** once and say “I’m struggling to read this label.” Wait for **Listening** after each prompt. Say “Photo” or “Video”, aim the camera during the countdown, then say “Read it”, “Change the note”, “Save it” or “Cancel”. If your original command had no description, Buddy asks for one. The follow-up window lasts up to ten seconds. Use **Ask again** to resume. A bare “yes” at review leaves the entry unsaved. Voice prompts are limited to the diary workflow and use on-device speech recognition.

### Hands-free Talk and voices
On Talk, choose **Voice** to preview and select a voice installed for the selected language. The selection is saved per language. Turn **Hey Buddy** on for this session. Wait for “Waiting for Hey Buddy” and say “Hey Buddy, show my vision report” or say “Hey Buddy” alone, wait for the reply, then ask a question.

The opt-in microphone uses Apple on-device speech recognition in short, automatically renewed sessions. Ambient words before the wake phrase are ignored by the command router. Leave Talk, lock the phone or turn off the switch to pause wake listening. During the diary prompts, respond directly. When the app switches to Diary after saving or showing a report, return to Talk to resume wake listening. Recognition support and voice availability depend on iOS assets. Continuous recognition uses extra battery and can miss a phrase during a restart. Test recognition, voice preference and false activations on the phone.

### Distance comparison
Hold the phone near eye level. Say “Compare distances” and center a real object such as a menu, packet or laptop screen. Move the phone slightly sideways and hold still. Rate the first view “clear”, “blurry” or “unsure”. Change your distance to the same object, then say “capture again”. Answer “first”, “second”, “same” or “unsure” and say “save it”. Open the report to review both photos.

On compatible iPhones the app uses ARKit camera motion and 3D visual feature points near the crosshair. It checks multiple frames for consistent distance. A blank surface, reflections, moving target, background detail or camera motion can cause an incorrect or missing reading. Buddy also checks detected horizontal and vertical surfaces at the crosshair. Move the phone sideways a few centimetres, then hold still over a well-lit detail. Automatic capture waits for a stable reading and a green crosshair after the three-second countdown. Choose Skip distance to take a photo without waiting, or Cancel to exit. Imported photos have no tracking data. The estimate is from the camera, and clarity comes from the wearer. Check against a ruler before relying on a demo reading.

### Consultation report
In Talk, say **Start a report** or tap **Start report**. After the prompt, wait for Listening and describe a difficulty. Say **Take a photo** to use the rear camera, then describe how clearly you see the subject. Repeat as needed. **Undo** removes the latest note or photo. **Pause** stops listening. **End report** saves the ordered transcript and photos locally and opens the consultation view. Say **Show my last report** from Talk to return to it. The Diary timeline includes completed reports separately from seven-day event counts.

Review recognition errors and sensitive image content before choosing **Export PDF**. Only the selected report goes into the PDF. You choose its destination. Mic capture pauses during camera use, prompts and backgrounding. The report stores transcribed phrases, timestamps, photos and available camera distances. Unfinished sessions live in memory until ended or discarded.

### Optometrist review
During a report, describe the task and glasses worn. After a photo, say **Blurry** or **Clear**. Keep the target, text size, lighting and glasses unchanged, change your viewing position and take another photo. Say **Same target, clear** or **Same target, blurry** if applicable. You can also type these phrases. End the report and check the review before exporting the PDF.

The local review uses explicit ratings after each photo. A comparison needs adjacent measured photos at different distances, a clear or blurry starting rating, confirmation of the same target and no conflicting ratings. Free-form notes remain in the timeline. The camera can move independently of the eyes. The reviewer should verify eye-to-target distance and reproduce the task. The suggestions are prompts for a professional exam, with no automated prescription or diagnosis. See the [American Optometric Association guidance on digital eye strain](https://www.aoa.org/healthy-eyes/eye-and-vision-conditions/computer-vision-syndrome).

### Attach a spectacle prescription
Open a completed consultation in Diary. Use **Photos** or **Files** in **Spectacle prescription** to attach one image or an unlocked PDF (1–4 pages, up to 20 MB). Choose a file already on the device for offline use. The system picker may need connectivity for cloud-only originals. Buddy rasterizes pages, stores a protected local copy with the report and excludes that folder from backup. Review every page for legibility and confirm whether the glasses were worn throughout. Remove the attachment to replace it. Deleting the report deletes its copy.

The on-screen explanation uses your wear status and observations. Use **Scan prescription values** to draft a transcription. Verify every sign, decimal, axis and eye against the original. Only values explicitly checked and saved are used in the review. Buddy does not calculate new lens powers. **Include prescription in PDF** starts off. Turning it on includes all visible identifying information on the pages, the wear context and prescription-specific checks. With it off, the PDF omits those sections. Photos and spoken notes remain in either export. Review them for private details. Removing a prescription cannot recall exported files.

### Offline scene model
Run `./scripts/prepare-scenes.sh` from the project root before building with Xcode. This fetches the [MIT-licensed CLIP ViT-B/32 Core ML conversion](https://huggingface.co/veszelovszki/cmdr-clip-vit-b32-coreml) and checks the pinned archive hashes. The text encoder runs on the Mac for 14 fixed public descriptions. Only the compiled image encoder, prompt vectors and license are packaged. Generated assets are ignored by Git. Without them Buddy falls back to Apple Vision. No API key or inference server is used.

Reopening a consultation recomputes scene hints, text-region detection and exposure statistics locally. CLIP returns candidate labels using cosine similarity, with heuristic rejection for ambiguous matches. These are uncalibrated suggestions. Pixel percentages use a 64 × 64 grayscale sample below 35 or above 245 on a 0–255 scale. Check the photo and wearer account. The report uses rules to suggest follow-up questions.

Apple Vision OCR supports clear printed English tables with SPH, CYL, AXIS and ADD headers and OD/OS, RE/LE or RIGHT/LEFT rows. Uncertain or unsupported layouts can require manual transcription. No raw OCR is sent to a language model. The export switch also governs inclusion of the checked fields.

### Correct spoken notes
Choose English or Hindi/Hinglish before starting. The status shows the actual recognition locale while listening. Speech stays on device. Buddy adds optical vocabulary hints and waits for final speech before acting on report commands. A timed-out partial command is discarded. Tap **Edit** beside a note during capture to correct it without changing its time or triggering commands. Edited notes are labeled in the timeline and PDF. Use **Clear**, **Blurry**, **Unsure** and **Same target** when speech is unreliable. Confirm the same target only when both photos show the same detail.

### Tamil demo
Select **தமிழ்** in Talk and tap **Speak** on Wi-Fi for the first use. The iOS 26 SpeechTranscriber asset must be installed before going offline. Check **Dashboard → Diagnostics → Tamil input**. Tamil uses the on-device analyzer for Talk and report notes. The separate video transcript still uses the legacy recognition API.

Try **என் பெயர் விஜய்**, then **என் பெயர் என்ன?**. Start a report with **ரிப்போர்ட் தொடங்கு**, capture with **படம் எடு**, rate with **மங்கலா தெரியுது** or **தெளிவா தெரியுது**, and finish with **ரிப்போர்ட் முடி**. Typed commands are also supported. General Tamil LLM responses are unavailable on the checked phone. Hindi remains a separate language option.


### Demo metrics
The Talk header shows the latest Talk turn’s response preparation latency, that turn’s cost and confirmed total for the current app launch. Go to Trace for provider, route, outcome, elapsed milliseconds, API round trip and reported token counts when available. Turn timing starts after speech recognition or image capture. It ends when the answer is prepared, before playback. Local operations and free-tier weather have zero API cost. Unconfirmed reasoning requests are marked pending and excluded from the confirmed total. The backend ledger records provider latency and status separately. No transcription, OCR text, memory value or photo is recorded in the metrics.

Try **What is 25 times 12?** followed by **What is the weather in Delhi?** with internet enabled. Use Pune if Delhi is already a personal fact. Repeat the weather request offline to check the fallback. The session test in `./evals/run.sh` simulates connectivity and uses fixtures. It does not establish physical voice performance.

For spoken Talk replies with timing available, **Voice wait ≈** estimates the interval from the last above-threshold microphone buffer to the speech synthesizer’s start callback. Background noise, soft speech and speaker buffering affect this estimate. No audio is retained by the timing meter. Trace still shows response preparation, first displayed text for streamed answers, and time from submission to speech start separately. The voice endpoint uses quiet time already observed before the latest partial transcript. Actions still require final recognition.
