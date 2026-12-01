# Contributing

Thank you for looking. Issues are the best way in: a bug, a selection that reads wrong, a language that sounds off.

## How changes are taken

This repository is published from Glossbeam's own source, and each release replaces it. So a pull request can't be merged here as it is. When one is good, its change is carried into the source by hand and comes back in the next release, with credit to you in the release notes.

If you plan something large, open an issue first so we can agree on the shape before you spend the time.

## Translations

The language files in `Shared/Localization/<language>.lproj/Localizable.strings` are the source in this repository: each line is an English sentence the app shows and its translation. To correct one, change the translation (never the English on the left) and send it as a pull request. It is carried back the same way as any other change.

## Licence of contributions

Glossbeam is licensed under the Apache License, Version 2.0. Unless you say otherwise, anything you submit for inclusion is licensed under those same terms, as section 5 of the licence says.

## A good bug report

- the macOS version, and Debug or Release;
- the provider you answer with (Anthropic key, OpenAI key, or ChatGPT plan);
- whether Accessibility access is granted;
- the app you selected text in, and what you expected.

Never paste an API key, a token or private text into an issue.

## Checks

Before you send a change, build both configurations and run:

```sh
Scripts/qa-openai-engine/run.sh
```
