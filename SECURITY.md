# Security policy

## Supported versions

| Version | Supported |
|---|---|
| 2.0.x | Yes |
| 1.x (`v0-legacy`) | No |

## Reporting a vulnerability

Please do not open a public issue for a security problem. Report it privately through GitHub: the repository's **Security** tab > **Report a vulnerability** (https://github.com/jhawk2k26/BenchKit/security/advisories/new).

Include what you found, how to reproduce it, and what it lets someone do. You should get an answer within 7 days. Please give a fix time to ship before you disclose it.

## What counts

- Anything that sends data off the PC without the user pressing Share, or sends more than the JSON shown to them (README, "Sharing and privacy").
- Shared JSON that can carry a serial number, host or user name, MAC or IP address, product key or file path.
- The share server (`server/`) storing IP addresses, accepting data that fails its checks, or exposing pending results or the export route without the token.
- A tool download that is not checked against its pinned hash where one is pinned, or that can be redirected to another host.
- A tweak or background-app action that changes the system without listing it first, or that cannot be undone.
- Running BenchKit elevated letting a non-admin user run code as admin, for example through a file BenchKit runs from a folder they can write to.

## Out of scope

- The third-party tools themselves (Cinebench, y-cruncher, FurMark, OCCT and the rest): report those to their publishers.
- Stress tests crashing or overheating an unstable system. That is what they are for (see the README's safety section).
