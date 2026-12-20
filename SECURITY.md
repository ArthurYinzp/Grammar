# Security Policy

## Supported versions

Only the latest release of Grammar gets security fixes. Official builds check for updates daily (Sparkle) unless you turn that off, so please update before reporting.

| Version | Supported |
| --- | --- |
| Latest release | Yes |
| Older releases | No |

## Reporting a vulnerability

Please don't open a public issue for a security problem.

Report it privately through the **Report a vulnerability** button on this repository's GitHub Security tab.

Please include the Grammar version, your macOS version, the steps to reproduce, and what you think the impact is.

You'll get a reply within 7 days. Once a fix is ready, it ships in a new release and the report is credited in the release notes, unless you'd rather stay anonymous.

## Scope

Grammar reads text from other apps through the macOS Accessibility API, so these matter most:

- text leaving the Mac when only on-device checking (Apple Intelligence / offline rules) is active
- reading secure (password) fields, Secure Input sessions, or apps configured as Off
- API key handling (DeepSeek keys are stored in the login Keychain only, never in UserDefaults or logs)
- diagnostic logs recording user text while logging or snippet logging is off
- the Sparkle update feed accepting unsigned data

Bugs in third-party projects Grammar bundles (Sparkle) should also go to those projects.
