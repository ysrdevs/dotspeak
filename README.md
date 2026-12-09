# Dotspeak

Hold a key, speak, and the words are typed where the cursor is. Free and open source, for macOS 26 or later.

[dotspeak.app](https://dotspeak.app)

The speech is written down on this Mac: by macOS's own recognition, or by a model you choose. Dotspeak has no account and no dependencies.

![The Dotspeak panel while listening: a meter, the word LISTENING, a clock and the words heard so far](docs/panel.png)

## How to use it

- **Hold fn** and speak. Let go, and the text is typed into whatever app is in front.
- **Tap fn twice** to go on with nothing held. Tap once more to finish.
- **⌃⌥Space** starts and finishes a dictation too, and needs no permission.
- **esc** cancels, and nothing is typed.

A small pill at the bottom of the screen shows that Dotspeak is listening, and it is gone the moment your words are typed.

![The pill while listening: a dark pill with a small meter of dots](docs/pill.png)

**Words as you speak** in Settings shows a panel with the words as they are heard instead, as in the picture at the top. Either can sit under the menu bar. The held key can be fn, right ⌘, right ⌥ or right ⌃, and the shortcut can be any you like.

The text goes in by paste. Whatever was on the clipboard is put back a moment later, and clipboard managers are told to leave the dictation out.

**Home** shows the key to hold, the microphone in use and how much you have dictated, then every dictation a day at a time.

![Home: the key, the microphone and the words dictated, then each dictation with its time, its length and the app it was typed into](docs/home.png)

## Who writes the words down

| | Languages | Download |
| --- | --- | --- |
| Mac's Own | Those macOS has | None |
| Parakeet | 25 European languages | 632 MB |
| Transcribe 2 Nano | Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish, Vietnamese | 448 MB |
| Transcribe 2 | The same 14 | 2.1 GB |

The first time it opens, Dotspeak shows the three models with a Download button each, and recommends Transcribe 2 Nano: the smallest and the fastest. You can go on without one. The last page is a field to try a dictation in. **Introduction** in Settings shows it all again.

![The introduction's models page: the three models, one in use, one downloading and one not yet downloaded](docs/models.png)

In Settings, **Models** has a Download button for each too, and **Written down by** picks the one in use. A model is downloaded once and runs on this Mac. Remove puts its files in the Trash.

**Language** can be a language, the Mac's own, or **Automatic**. With Automatic a model tells which of its languages is spoken, one dictation at a time. macOS's own recognition cannot do that, and listens for the Mac's language.

With a model chosen, the words panel still shows macOS's words while you speak. When you let go, the model writes the text from the whole recording, which takes well under a second for most dictations. If the model does not know the language chosen, or fails, macOS's words are typed.

Transcribe 2 is the large model Nano is the small one of: slower, though still about a second for half a minute of speech on a recent Mac, and it wants about 3 GB of memory.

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

**Tidy with a model** goes further, and is off until you ask for it. Download Spokenly Cleanup 1 under **Models** in Settings (771 MB), and a small language model on this Mac goes over the text after the rules:

- A word said twice is written once.
- "Send it to John, no wait, to Maria" becomes "Send it to Maria".
- Numbers said as words are written as digits.

It knows English, German, Spanish, French, Chinese, Russian and Japanese. A model can get a sentence wrong, so History keeps what was heard: right-click a dictation and choose Copy What Was Heard. A few words alone, a dictation with a saved text in it, and a text the model is slow over are typed as the rules left them.

## Dictionary and snippets

The **Dictionary** holds names and words to spell your way. Give a word, and the ways it tends to be heard: Kubernetes, also heard as "cooper netties". The words are also given to macOS as hints before it listens.

A **snippet** is a text with a name. Say the name by itself, or "insert" and the name in the middle of a sentence, and the whole text is typed: an address, a sign-off, a link.

![The dictionary: words, and the ways they were heard](docs/dictionary.png)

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

Parakeet times each word, to 80 ms. The Transcribe models give sentences with their times, and no words yet.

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

![Settings](docs/settings.png)

## Privacy

- Speech is written down on this Mac. No sound leaves it, and no sound is kept.
- The first time a language is used, macOS downloads what it needs for it from Apple.
- A model is downloaded from Hugging Face or GitHub when you choose it, and only then. Every file is checked against a checksum that is part of Dotspeak.
- History is the words only, in a file only you can read. It can be shorter, off or cleared, in Settings.
- Dotspeak watches for its one key. It does not read what you type.
- The microphone is open only while Dotspeak is listening, and the pill shows when it is.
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

`--self-test cleanup` checks the model that tidies the same way, from `models/cleanup-1`.

`Scripts/convert` holds what turned Transcribe 2 and Transcribe 2 Nano into Core ML files, and how to check the result against the original.

## Models

- Parakeet TDT 0.6B v3 is by NVIDIA, under CC BY 4.0. Its Core ML files are by FluidInference.
- Transcribe 2 and Transcribe 2 Nano are by Cohere, under Apache 2.0. Their Core ML files were made for Dotspeak and are kept in [dotspeak-models](https://github.com/ysrdevs/dotspeak-models).
- Spokenly Cleanup 1 is by Spokenly, under Apache 2.0. It is a fine-tune of Qwen3-0.6B-Base by Alibaba Cloud. Its Core ML files are Spokenly's own, fetched from [their repository](https://huggingface.co/spokenly/cleanup-1-coreml).

## Licence

MIT.
