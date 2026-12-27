# Security

## Report a problem

Please don't open a public issue. Use [**Report a vulnerability**](https://github.com/Shreyvats01/chess/security/advisories/new) on the repository's *Security* tab. Only the maintainers can read it.

Say what an attacker could do, how to reproduce it (a file, a build, the phone's version), and whether it is already known elsewhere. You will get an answer, be kept up to date while it is fixed, and be named in the release notes if you like.

## What gets fixed

The newest release, and `main`. Older versions don't get updates: install the newest one.

## What to look at

Hindsight has no server and no accounts, so what matters is what comes into the phone:

- files the player opens: PGN games, backups, puzzle exports, models;
- answers from Chess.com and Lichess when games are fetched;
- downloads, which are checked against a known SHA-256 where one exists;
- the release pipeline and the APKs it publishes.

A problem in Stockfish itself belongs [upstream](https://github.com/official-stockfish/Stockfish/security); tell us too, so that we take the fix.

## Check a download

Every release has a `SHA256SUMS.txt` and names the fingerprint of the certificate it is signed with.
