# Dotspeak

Hold a key, speak, and the words are typed where the cursor is. Free and open source, for macOS 26 or later.

[dotspeak.app](https://dotspeak.app)

The speech is written down on this Mac: by macOS's own recognition, or by a model you choose. Dotspeak has no account and no dependencies.

![The pill while listening: a dark pill full of dots, lit from the middle outwards as far as the voice is loud](docs/pill.png)

## How to use it

- **Hold fn** and speak. Let go, and the text is typed into whatever app is in front.
- **Tap fn twice** to go on with nothing held. Tap once more to finish.
- **⌃⌥Space** starts and finishes a dictation too, and needs no permission.
- **esc** cancels, and nothing is typed.
- **⌃⌥F** opens the last dictation to put it right.

A small pill at the bottom of the screen shows that Dotspeak is listening, as in the picture at the top, and it is gone the moment your words are typed.

**Words as you speak** in Settings shows a panel with the words as they are heard instead. Either can sit under the menu bar. The held key can be fn, right ⌘, right ⌥ or right ⌃, and the shortcut can be any you like.

![The Dotspeak panel while listening: a meter, the word LISTENING, a clock and the words heard so far](docs/panel.png)

The text goes in by paste. Whatever was on the clipboard is put back a moment later, and clipboard managers are told to leave the dictation out.

**Home** shows the key to hold, the microphone in use and how much you have dictated, then every dictation a day at a time.

![Home: a display of dots that says HOLD FN, the words dictated and the microphone, then each dictation with its time and the app it was typed into](docs/home.png)

## Who writes the words down

| | Languages | Download |
| --- | --- | --- |
| Mac's Own | Those macOS has | None |
| Parakeet | 25 European languages | 632 MB |
| Transcribe 2 Nano | Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish, Vietnamese | 448 MB |
| Transcribe 2 | The same 14 | 2.1 GB |

The first time it opens, Dotspeak shows the three models with a Download button each, and recommends Transcribe 2 Nano: the smallest and the fastest. You can go on without one. The last page is a field to try a dictation in. **Introduction** in Settings shows it all again.

![The introduction's models page: the three models, one in use, one downloading and one not yet downloaded, and under them the model that tidies](docs/models.png)

In Settings, **Models** has a Download button for each too, and **Written down by** picks the one in use. A model is downloaded once and runs on this Mac. A download that is cut off goes on from where it was, by itself or the next time you press Download. Remove puts its files in the Trash.

**Language** can be a language, the Mac's own, or **Automatic**. The list holds only the languages the chosen model knows. With Automatic a model tells which of its languages is spoken, one dictation at a time. macOS's own recognition cannot do that, and listens for the Mac's language.

A model writes while you speak. The words panel shows the model's own words, and when you let go after a sentence the text is already there. A dictation longer than the model takes at once, 35 seconds for the Transcribe models and 15 for Parakeet, is written a part at a time while you go on, so letting go never waits for more than the last part. While a model is still loading, macOS's words are shown. If the model fails, they are typed.

Transcribe 2 is the large model Nano is the small one of: slower, though still about a second for half a minute of speech on a recent Mac, and it wants about 3 GB of memory.

A model stays in memory while this Mac is in use, so a dictation does not wait for it. It is let go when the Mac has been left alone for half an hour, or when macOS runs short of memory, and is back when you are, or when there is room again. Opened at login, it is loaded a few seconds later. **Keep in memory** in Settings can instead let it go one, five or thirty minutes after the last dictation, or never. Let go, it is loaded again when the key goes down. The microphone does not wait for it: what you say meanwhile is kept and written when the model is there, so nothing is lost, and the first words show about half a second later than usual with Nano and about two seconds later with Transcribe 2.

## Things you can say

With **Spoken punctuation** on, these are typed as marks. They are English, and work when the language is English.

| Say | Get |
| --- | --- |
| new line, new paragraph | a line break, or two |
| bullet point | a new line that starts with • |
| full stop, period, comma, question mark | . , ? |
| exclamation mark, exclamation point | ! |
| colon, semicolon, ellipsis, dot dot dot | : ; … |
| open paren, close paren | ( ) |
| open bracket, close bracket | [ ] |
| open quote, close quote, end quote, unquote | “ ” |
| hyphen, dash | - — |
| slash, forward slash, backslash | / \ |
| ampersand, at sign, hashtag, hash sign | & @ # |
| dollar sign, percent sign, asterisk | $ % * |
| underscore, equals sign, plus sign | _ = + |

- **scratch that** takes back the sentence before it.
- **literally comma** types the word "comma" and not the mark.
- "A period of time" and "a dash of salt" stay words.

With **Tidy what was heard** on, "um" and "uh" are left out, and capitals and spaces are put right. This is done by fixed rules, and they never rewrite a sentence.

**Tidy with a model** goes further, and is off until you ask for it. Download Spokenly Cleanup 1 in the introduction or under **Models** in Settings (771 MB), and a small language model on this Mac goes over the text after the rules:

- A word said twice is written once.
- "Send it to John, no wait, to Maria" becomes "Send it to Maria".
- Numbers said as words are written as digits.

The model is told where the text is going:

- **Tone** is By App, Formal, Casual or Very Casual. By App leaves the last full stop out in chat apps such as Messages, Slack and WhatsApp, and in their web pages. Casual does so everywhere, and Very Casual writes small letters too.
- When the cursor sits in the middle of a sentence, the dictation carries that sentence on: it starts with a small letter, and names keep their capital.

It knows English, German, Spanish, French, Chinese, Russian and Japanese. A model can get a sentence wrong, so History keeps what was heard: right-click a dictation and choose Copy What Was Heard. A few words alone, a dictation with a saved text in it, and a text the model is slow over are typed as the rules left them.

## Putting it right, and changing a text

**Fix the last dictation**, ⌃⌥F or in the menu bar, opens the text you just dictated. Change what is wrong and press Done: the text is put right where it was typed, if it still stands right before the cursor, and is copied for you to paste if not. Every word you changed is offered to the Dictionary, so it is written your way from then on. Any dictation in Home can be fixed the same way, from its menu.

![Fixing a dictation: the text, and the changed word offered to the dictionary](docs/fix.png)

**Speak to edit** is off until you switch it on in Settings. With it on, select a text, hold the key and say what to do with it: "make this shorter", "turn this into a list", "fix the grammar". The changed text is typed over the selection, and Home keeps the text as it was: right-click the dictation and choose Copy the Text Before. The language model that comes with macOS does it, on this Mac, so it needs Apple Intelligence switched on. With nothing selected, the key dictates as always. A model can get this wrong too: ⌘Z brings your text back.

## Dictionary and snippets

The **Dictionary** holds names and words to spell your way. Give a word, and the ways it tends to be heard: Kubernetes, also heard as "cooper netties". The words are also given to macOS as hints before it listens.

A **snippet** is a text with a name. Say the name by itself, or "insert" and the name in the middle of a sentence, and the whole text is typed: an address, a sign-off, a link.

![The dictionary: words, and the ways they were heard](docs/dictionary.png)

## Recordings and videos

Drop a sound file or a video anywhere on the Dotspeak window, or choose **Write Down a Recording…** from the menu, and **Recordings** shows what is said in it: a voice memo, a meeting, an interview, the sound of a film. A model you have downloaded writes it down on this Mac, several files one after the other, and the file itself is left as it is.

Click a recording to read it. **Save As** gives the words as plain text or with the time of each sentence, and as subtitles (.srt) or web subtitles (.vtt), a line at a time or a word at a time. A word at a time needs every word's time: Parakeet has them always, and the Transcribe models once **Word times** is downloaded in Settings.

![Recordings: a place to drop a recording or a video, and three that were written down, each with its file, its words and its length](docs/recordings.png)

## For other apps and agents

**Local server** in Settings lets other programs on this Mac hand Dotspeak a recording and get back what was said, written down by a model you have downloaded. It is off until you switch it on.

- It listens to this Mac only, never to the network.
- Every request must carry a token, which Dotspeak makes and keeps in the Keychain. Web pages are turned away, token or not.
- It takes files, not the microphone: m4a, mp3, wav, aiff, caf, flac, mp4 and mov, up to four hours long.
- An upload is deleted as soon as it has been written down, and nothing is added to History.

**Set up a tool** copies the address, the token and ready commands. There are two ways in.

An API in the shape of OpenAI's, so that tools made for that one work with this:

```bash
curl http://127.0.0.1:47824/v1/audio/transcriptions -H "Authorization: Bearer $TOKEN" -F file=@recording.m4a
```

| Field | |
| --- | --- |
| `file` | The recording. Or send JSON with `path`, the full path of a file already on this Mac. |
| `response_format` | `json` (the default), `text`, `verbose_json`, `srt` or `vtt` |
| `timestamp_granularities[]` | `word` adds the start and end of every word to `verbose_json` |
| `model` | An id from `GET /v1/models`. Left out, or not one of Dotspeak's, it is the model chosen in Settings. |
| `language` | Two letters, such as `en`. Left out, the model tells. |
| `verbatim` | `true` keeps hesitations, where the model can |

Parakeet times each word, to 80 ms. The Transcribe models give sentences with their times, and each word as well, to 80 ms, once **Word times** in Settings has downloaded what that takes (160 MB, one download for both).

And MCP at `/mcp`, for agents, with two tools: `transcribe` and `list_models`. `transcribe` takes a file's path, and can write its result to a file so that a long recording does not fill the conversation.

```bash
claude mcp add --transport http dotspeak http://127.0.0.1:47824/mcp --header "Authorization: Bearer $TOKEN"
```

A long recording is written down several stretches at a time, and a dictation goes ahead of it, so the dictation key goes on working meanwhile.

## Permissions

| | Needed for | Without it |
| --- | --- | --- |
| Microphone | Hearing you | Dotspeak cannot work |
| Accessibility | The held key, and typing the text | The shortcut still works, and the text is copied for you to paste |

macOS also does something of its own when 🌐 is pressed: it changes the input source, shows emoji or starts its own dictation. The setup page shows what it is set to and opens the setting, so the key can be left to Dotspeak.

In a password field the text is copied and not typed.

![Settings, in six parts: General, Speech, Models, Text, Privacy and App](docs/settings.png)

## Privacy

- Speech is written down on this Mac. No sound leaves it, and no sound is kept.
- The first time a language is used, macOS downloads what it needs for it from Apple.
- A model is downloaded from Hugging Face or GitHub when you choose it, and only then. Every file is checked against a checksum that is part of Dotspeak.
- History is the words only, in a file only you can read. It can be shorter, off or cleared, in Settings.
- A recording or a video you hand over is read where it lies, and Dotspeak keeps no copy of it. Its words are kept like the history: in a file only you can read, and not at all with the history off.
- Dotspeak watches for its keys. It does not read what you type.
- With Tidy with a model on, Dotspeak reads the name of the app in front, the site when it is a browser, and up to 160 characters before the cursor, to choose the tone and to carry a sentence on. With Speak to edit on, it reads the selected text. Both are used for that one dictation on this Mac and kept nowhere, and a password field is never read.
- The microphone is open only while Dotspeak is listening, and the pill shows when it is.
- A Bluetooth microphone, AirPods for one, takes about half a second to start, and what is said before it has is not heard by any app. The pill is unlit until the microphone is on. **Microphone test** in Settings shows how soon yours starts and what it hears; nothing of a test is kept.
- The local server is off unless you switch it on, and then answers this Mac alone.
- Once a day Dotspeak asks GitHub which version is newest. That can be switched off. Apart from a model you ask for, it uses the network for nothing else.

## Build

```bash
Scripts/build.sh release
```

Needs Xcode's command line tools (Swift 6). The app is put in `build/`.

To check it, run the built app's program with a scratch folder as its home. It then opens no window, asks macOS for nothing and types nowhere:

```bash
DOTSPEAK_HOME="$(mktemp -d)" build/Dotspeak.app/Contents/MacOS/Dotspeak --self-test core
```

`--self-test update` checks the updater the same way. `--self-test speech` has the Mac's own voice speak a few sentences into the recogniser, with no sound played and no microphone used; add `--fetch` to let macOS download a language it does not have yet.

`--self-test engines` does the same with the models. It takes their files from a folder and not from the network, so it needs them in `models/`, which is not part of the repository:

```bash
DOTSPEAK_HOME="$(mktemp -d)" DOTSPEAK_MODEL_SOURCE="file://$PWD/models/" build/Dotspeak.app/Contents/MacOS/Dotspeak --self-test engines
```

`--self-test cleanup` checks the model that tidies the same way, from `models/cleanup-1`. `--self-test edit` checks Speak to edit against the model macOS has.

`Scripts/convert` holds what turned Transcribe 2 and Transcribe 2 Nano into Core ML files, and how to check the result against the original.

## How fast, and how right

Measured with Dotspeak 1.4.0 on an Apple M3 Ultra, macOS 27.2: 15 pieces of English, 266 seconds in all, spoken by the Mac's own voice.

| Model | On disk | Words wrong | A short dictation | Three minutes | Faster than speech |
| --- | --- | --- | --- | --- | --- |
| Parakeet | 632 MB | 0.1 % | 0.06 s | 1.21 s | 124× |
| Transcribe 2 Nano | 448 MB | 0.0 % | 0.09 s | 2.12 s | 71× |
| Transcribe 2 | 2.1 GB | 0.0 % | 0.23 s | 4.39 s | 32× |

How long the first seconds of a recording take to write, which is what writing while you speak costs each time:

| Model | 2 s | 5 s | 10 s | 20 s | 30 s | 60 s |
| --- | --- | --- | --- | --- | --- | --- |
| Parakeet | 0.05 s | 0.06 s | 0.08 s | 0.15 s | 0.23 s | 0.42 s |
| Transcribe 2 Nano | 0.07 s | 0.11 s | 0.16 s | 0.25 s | 0.34 s | 0.73 s |
| Transcribe 2 | 0.21 s | 0.26 s | 0.35 s | 0.52 s | 0.69 s | 1.45 s |

The Mac's voice speaks clearly and in a quiet room, so the words wrong say that the models and their conversion work, and little about your voice in your room. The times are the ones to go by. To measure it yourself, on your Mac:

```bash
DOTSPEAK_HOME="$(mktemp -d)" DOTSPEAK_MODELS="$HOME/Library/Application Support/Dotspeak/Models" build/Dotspeak.app/Contents/MacOS/Dotspeak --bench
```

Nothing is played and no microphone is used. Give it a folder after `--bench` to measure recordings of your own: every sound file in it with a `.txt` of the same name beside it is written down and compared with that text. `--out file.md` keeps the tables.

A dictation spoken at the pace of speech for 21 seconds, with the key let go just after the last word, had its text 0.01 s later with Parakeet and Nano and 0.20 s later with Transcribe 2, where writing it all at the end takes 0.16 s, 0.26 s and 0.53 s. `--self-test engines` measures that.

### Memory

Measured on the same Mac with Tidy with a model on: 25 seconds spoken at the pace of speech, twice, then left alone. The figures are what the models add to the app's own memory, which is what Activity Monitor shows.

| | Loaded, nothing said | While dictating | Let go |
| --- | --- | --- | --- |
| Parakeet | 80 MB | 190 MB | 0 MB |
| Transcribe 2 Nano | 240 MB | 800 MB | 70 MB |
| Transcribe 2 | 280 MB | 1.1 GB | 170 MB |

Activity Monitor does not count what a model keeps on the Neural Engine: 0.7 GB for the model that tidies and 0.6 GB for Parakeet, for as long as they are loaded. Let go, that is given back too. Without the model that tidies, Nano adds 170 MB loaded and 730 MB while dictating.

```bash
DOTSPEAK_HOME="$(mktemp -d)" DOTSPEAK_MODELS="$HOME/Library/Application Support/Dotspeak/Models" build/Dotspeak.app/Contents/MacOS/Dotspeak --bench --memory --model nano --rest
```

`--model` is `parakeet`, `nano` or `transcribe`, and `--no-tidy` leaves the model that tidies out. `--rest` lets the models go and then begins a dictation with nothing in memory, to show how long the first words take and that the text is the same.

## Models

- Parakeet TDT 0.6B v3 is by NVIDIA, under CC BY 4.0. Its Core ML files are by FluidInference.
- Transcribe 2 and Transcribe 2 Nano are by Cohere, under Apache 2.0. Their Core ML files were made for Dotspeak and are kept in [dotspeak-models](https://github.com/ysrdevs/dotspeak-models).
- Spokenly Cleanup 1 is by Spokenly, under Apache 2.0. It is a fine-tune of Qwen3-0.6B-Base by Alibaba Cloud. Its Core ML files are Spokenly's own, fetched from [their repository](https://huggingface.co/spokenly/cleanup-1-coreml).
- Speech recognition without a model, and Speak to edit, are macOS's own.

## Licence

MIT.
