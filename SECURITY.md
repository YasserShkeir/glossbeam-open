# Security

Glossbeam reads the text you select and holds API keys and sign-in tokens in your Mac's Keychain. During "Continue with ChatGPT" it listens on a local port (127.0.0.1, one of ports 1455 to 1459) to receive the sign-in, while you sign in, up to five minutes.

## Supported versions

Only the latest release is supported. Please check that a problem is still there in it before you report it.

## Reporting a problem

Please don't open a public issue for a security problem. Write to **support@glossbeam.com** with "Security" in the subject, what you found, and how to reproduce it. You'll get a reply within a few days, and credit when it's fixed, if you'd like it.

## What is in scope

- anything that sends selected text, keys or tokens anywhere other than the provider the person chose;
- the sign-in flow and its local listener;
- reading text from password fields or apps the person excluded.
