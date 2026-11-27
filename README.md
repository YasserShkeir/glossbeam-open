# Glossbeam

A Mac app that explains whatever you are reading. Select text in any app and the explanation opens right beside it. No copying, no pasting, no second tab.

This is the open edition: the whole Mac app, with nothing locked. You bring your own model.

## What it answers with

| Choice | What you need |
|---|---|
| Your own Anthropic API key | A key from platform.claude.com |
| Your own OpenAI API key | A key from platform.openai.com |
| Your ChatGPT plan | A ChatGPT Plus or Pro plan. Choose **Continue with ChatGPT**; usage counts against your plan |

Animated explanations are drawn by Claude only. With an OpenAI choice the animation controls step aside and say so.

Your text goes straight from your Mac to the provider you chose. There is no Glossbeam server in between, and no account to make.

## Build it

You need a Mac on macOS 14 or later, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
open Glossbeam.xcodeproj
```

Build and run the **Glossbeam** scheme. It appears in the menu bar.

The first time, macOS asks for **Accessibility** permission: that is how Glossbeam reads the text you select. A build signed "to run locally" gets a new identity each time it is built, so macOS asks again after every build. To avoid that, sign with your own Apple Development identity: in `project.yml`, set `CODE_SIGN_STYLE: Automatic` and `DEVELOPMENT_TEAM` to your team, then run `xcodegen generate` again.

## Use it

1. Open Settings from the menu bar icon, go to **Answers**, and choose what to answer with.
2. Select text anywhere. The answer opens beside it.
3. Click elsewhere and the answer fades out of the way; rest the pointer on it, or press `⌃⌥B`, to bring it back.

`⌃⌥G` answers the current selection (or what you copied). `⌃⌥⇧G` switches capturing on and off.

## What is here, and what is not

Here: the Mac app, in Swift and SwiftUI, in five languages (English, Arabic, French, Spanish, German).

Not here: the hosted Glossbeam plan (answers with no key of your own) and the iPhone and iPad companion. Those are the official apps, at [glossbeam.com](https://www.glossbeam.com).

## Checks

```sh
Scripts/qa-openai-engine/run.sh
```

runs the checks for the OpenAI engine and the ChatGPT sign-in. They need no key, no network and no browser.

## Privacy

- Selected text is sent only to the provider you chose, and only when you select something (or press the send key, in the modes that wait for it).
- Keys and sign-in tokens are kept in your Mac's Keychain.
- History stays on your Mac.

## The name

"Glossbeam" and its icon belong to the Glossbeam project. If you publish a changed version, give it another name and icon, and change `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml` so it doesn't collide with this one.

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md) for how changes are taken, and [SECURITY.md](SECURITY.md) to report a problem privately.

## Licence

See [LICENSE](LICENSE).
