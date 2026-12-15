# Security policy

## Report privately

Use [GitHub private vulnerability reporting](https://github.com/RobinVivant/Voxwing/security/advisories/new) for a possible disclosure of meeting content, unexpected recording, consent bypass, credential exposure or unsafe local agent access. If private reporting is unavailable, open a public issue asking for a private reporting channel. Leave the details out of that issue.

Include the Voxwing version or commit, macOS version, relevant feature and a minimal reproduction using synthetic content. Describe what you expected, what happened and whether the issue also occurs in the demo library. Never attach credentials, actual meeting audio, transcripts, calendar entries, voice profiles, notebook files or unredacted logs.

## Scope

Report against the latest version on `main`. Older snapshots may require a retest. Include issues in the Swift app, packaged helper, provider integrations, dependency handling and distribution scripts.

[Data handling](docs/privacy.md) documents the intended boundaries. Audio and ordinary exports are unencrypted. Protect the Mac account and disk, use trusted providers and agents, and choose a suitable audio retention policy. A speaker suggestion is never proof of identity.
