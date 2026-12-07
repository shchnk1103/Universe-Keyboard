# english_wordlist_v2.json — Sources, Licenses and Generation Recipe

Static English candidate wordlist for English-mode prefix candidates
(PF-047-EN-CANDIDATE-FIX-001, route 2). Runtime never downloads anything; this
file is a pinned build-time artifact verified by
`EnglishCandidateProviderTests.testBundledWordlistResourceIsPinnedAndBounded`.

SHA-256 of `english_wordlist_v2.json`:
`2d46831061dd9abab370b489e49a7106c903ce224814c6c7c4cbc7de5f99b4b6`
Size: 249193 bytes (243.4 KiB) — inside the 256 KiB `maximumBundledResourceBytes`
cap. Entry count: 21358 (Tier A 10870 + Tier B 10488). `version`: 2.
`contentVersion` / `sourceVersion`: `"2.0.0"`.

## What changed from v1

`english_wordlist_v1.json` stored one flat alphabetical list, so every prefix
answer was alphabetical and rare words won: `wo` returned
`wobbly, woden, woke, woken, wolf, wolof, woman, wombat` and `word`, `work`,
`world` never appeared. v2 keeps the same word inventory but adds a real usage
ranking: for every Tier A word it stores the SCOWL band plus the word's rank in
a pinned open-source frequency list. The provider orders prefix matches by
`(band, frequencyRank)` and keeps the word itself as the last-resort tiebreak.

## Resource encoding

```text
{
  "version": 2,
  "contentVersion": "2.0.0",
  "tierABoundary": 10870,
  "tierARankKeys": "<base64>",
  "words": ["<Tier A, alphabetical>", ..., "<Tier B, Moby frequency order>", ...]
}
```

- `words[0..<tierABoundary]` is Tier A, sorted alphabetically.
- `words[tierABoundary...]` is Tier B, in Moby frequency order.
- `tierARankKeys` is base64 of exactly `tierABoundary` little-endian `UInt16`
  values, one per Tier A word in the same order:
  `band * 32768 + min(frequencyRank, 32767)`, where band 10 → `0`, band 20 → `1`
  and `frequencyRank` is the 0-based line index in `en_50k.txt`. `32767` is the
  sentinel for a word the frequency list does not carry.
- Two bytes per Tier A word costs 21740 bytes raw / 28988 bytes base64 and keeps
  the whole resource under the 256 KiB cap while retaining Tier B intact.
- Tier B words carry no stored key: they rank behind every Tier A word and keep
  their relative Moby frequency order.
- The decoder reads the block strictly: a `tierABoundary` outside
  `0...wordCount`, a base64 failure, or a byte count other than
  `tierABoundary * 2` rejects the whole resource (provider falls back to empty).

## Source 1 — SCOWL (band tiers)

- Product: SCOWL (Spell Checker Oriented Word Lists), Version 2020.12.07.
- Download: <http://downloads.sourceforge.net/wordlist/scowl-2020.12.07.tar.gz>
  (official release page: <http://wordlist.aspell.net/other/>).
- SHA-256 of `scowl-2020.12.07.tar.gz`:
  `5587667caa20c4891390c2d42dbb4d5c4c3f41bee77af1457ece3ba23fb859cc`.
- License: MIT-class permission (see `SCOWL-2020.12.07-MIT-CLASS` in
  `Universe Keyboard/ThirdPartyLicenses/`, which carries the upstream
  `Copyright` text verbatim).
- Used for: Tier A band membership — the union of
  `final/{english,american,british}-words.10` (band 0) and
  `final/{english,american,british}-words.20` (band 1), filtered to
  `^[a-z]{2,12}$`: 3972 band-10 words, 6898 band-20 words, 10870 total. That
  union is exactly the v1 Tier A prefix, which is why `tierABoundary` is 10870.

## Source 2 — FrequencyWords `en_50k.txt` (frequency ranks)

- Product: FrequencyWords (OpenSubtitles 2018 word frequency lists).
- Upstream repository: <https://github.com/hermitdave/FrequencyWords>
- Pinned commit: `525f9b560de45753a5ea01069454e72e9aa541c6`
- Download:
  <https://raw.githubusercontent.com/hermitdave/FrequencyWords/525f9b560de45753a5ea01069454e72e9aa541c6/content/2018/en/en_50k.txt>
- SHA-256 of `en_50k.txt`:
  `5351ff405b1126ef555791dd4d9798a48e3e9a501a9fc481a9da957752cfb458`
- Shape: 50000 lines, one `word count` pair per line, line order is descending
  frequency (the line index is the rank used here).
- License: MIT. Verbatim upstream text is bundled as `FREQUENCYWORDS-MIT` in
  `Universe Keyboard/ThirdPartyLicenses/` (SHA-256 of that file:
  `e08d916cc953f85f7dfa0df530f6d7931f14ce804d053602662d8649b5fac829`,
  copyright (c) 2016 Hermit Dave, fetched from
  <https://raw.githubusercontent.com/hermitdave/FrequencyWords/525f9b560de45753a5ea01069454e72e9aa541c6/LICENSE>).
- Used for: the `frequencyRank` half of every Tier A key. Only the rank is used;
  no upstream text or counts are redistributed.

## Source 3 — Moby Words II (Tier B inventory)

- Product: Moby Word Lists by Grady Ward, release 1.0 (1996), file
  `74550com.mon` (common words, frequency order).
- Download (as distributed with the SCOWL source tree):
  <https://raw.githubusercontent.com/en-wl/wordlist/v1/other/mwords.tar.gz>
- License: Public domain — see `MOBY-WORDS-II-PUBLIC-DOMAIN` in
  `Universe Keyboard/ThirdPartyLicenses/`.
- Used for: the Tier B tail, inherited unchanged from the v1 generation in Moby
  frequency order (the v1 pipeline had already restricted Tier B to words that
  also appear in the SCOWL sizes 10–95 anchor set or Moby `354984si.ngl`).

## Generation recipe (deterministic)

1. Extract `scowl-2020.12.07.tar.gz` and read
   `final/{english,american,british}-words.10` and `...-words.20`; keep only
   `^[a-z]{2,12}$`. `band10` = union of the `.10` files (3972 words),
   `band20` = union of the `.20` files minus `band10` (6898 words).
2. `tierA` = the first 10870 words of `english_wordlist_v1.json["words"]`,
   read from the pre-PF-047 baseline commit `a73b7c2` because this branch
   deletes that file — verified to equal `band10 ∪ band20` exactly, zero
   missing, zero extra.
3. Read `en_50k.txt`; `rank[word]` = line index of its first occurrence.
4. For each Tier A word in alphabetical order emit one `UInt16` key
   `band * 32768 + min(rank[word] or 32767, 32767)` (little-endian), then base64
   the whole block.
5. `tierB` = `english_wordlist_v1.json["words"][10870...]`, order unchanged.
6. Serialize the JSON above with compact separators and assert the byte length
   stays within 262144. (With the pinned sources the full Tier B fits at
   249193 bytes; the generator truncates the Tier B tail binary-search style if
   a future source pushes past the cap.)

Regeneration requires re-running the offline script against the three pinned
downloads above; the pinned SHA-256 test fails on any content drift. The script
is a task-local build helper and is deliberately not committed.

## Consumer contract

`BundledEnglishCandidateProvider` decodes the resource once in `init` and never
touches the filesystem afterwards. Ranking rule, per prefix:

1. lower band wins (band 10 before band 20 before Tier B),
2. then lower frequency rank,
3. then alphabetical (strict `<`, so equal keys keep the scan order).

`limit` and `EnglishCandidateState.maximumSuggestionCount = 8` are unchanged, as
are `KeyboardController+*.swift` and `CandidateBarDataSource.swift`.

## SCOWL copyright notice (retained per license terms)

```text
Copyright 2000-2018 by Kevin Atkinson

Permission to use, copy, modify, distribute and sell these word
lists, the associated scripts, the output created from the scripts,
and its documentation for any purpose is hereby granted without fee,
provided that the above copyright notice appears in all copies and
that both that copyright notice and this permission notice appear in
supporting documentation. Kevin Atkinson makes no representations
about the suitability of this array for any purpose. It is provided
"as is" without express or implied warranty.
```
