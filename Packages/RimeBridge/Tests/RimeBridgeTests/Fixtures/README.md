# `RimePredictDbReader` fixtures

Three prebuilt `predict.db`-format files plus this note. They are small on
purpose (the largest is 5,492 bytes) and byte-for-byte reproducible.

| File | Bytes | SHA-256 | Purpose |
| --- | --- | --- | --- |
| `predict-fixture.db` | 5492 | `a207cb1c1ad829ac13918a83c6c512116a6d61d36b7ff57f23a579209000596d` | Happy path: a real `Rime::Predict/1.0` database with 16 keys / 23 candidates. |
| `corrupt.db` | 4096 | `ad7facb2586fc6e966c004d7d1d16b024f5805ff7cb47c7a85dabd8b48892ca7` | All-zero blob: a file that is not a predict database at all. |
| `wrong-format.db` | 5492 | `87a1ed54b85532efde9133eef159474ff504bd0571d60108d5034a634ad51964` | The happy-path bytes with only the 32-byte `format` field replaced by `Rime::Table/1.0`; every offset, trie and checksum is unchanged, so rejection can only come from the `Rime::Predict/` prefix check. |

## How `predict-fixture.db` was produced

The fixture comes from the upstream builder, never from hand-written bytes:

1. `tools/build_predict.cc` from librime-predict `920bd41`, compiled as a macOS
   host binary inside the pinned librime `1300e568` tree with the retained
   Boost `1.91.0` headers and the in-tree darts-clone `include/darts.h`
   (an external Darts with 8-byte units would load but every lookup would
   silently return empty).
2. A fixed synthetic word list of 13 CJK words with weights `>= 1000` was run
   through the same transform the real `45ec9e2`-style pipeline uses: a word of
   `n` characters emits `prefix -> suffix` for every split `i` in `1..<n`,
   dedupe per key keeping the max weight, sort keys lexicographically and
   entries by weight descending, cap each key at 8 candidates, then emit
   `key<TAB>text<TAB>weight`. That yields 23 pairs.
3. `build_predict predict-fixture.db < pairs.txt`

Two independent builds into clean roots produced identical bytes (`cmp` clean,
equal digests), so the fixture is deterministic.

## What the happy-path fixture contains

Candidates per key, in database (weight-descending) order:

```text
中      -> 文(1400), 文输入(1300)
中文    -> 输入(1300)
中文输  -> 入(1300)
屏      -> 幕(3000), 幕键盘(2500)
屏幕    -> 键盘(2500)
屏幕键  -> 盘(2500)
手      -> 机(2200)
苹      -> 果(5000), 果手机(4000), 果电脑(3800)
苹果    -> 手机(4000), 电脑(3800)
苹果手  -> 机(4000)
苹果电  -> 脑(3800)
输      -> 入法(2600), 入(1500)
输入    -> 法(2600)
键      -> 盘(2000), 盘布局(1800)
键盘    -> 布局(1800)
键盘布  -> 局(1800)
```

`苹果` is the two-character key the reader test looks up: it must come back
non-empty, in exactly the order above.

Note that a marisa-backed predict database cannot hold the same text twice —
`StringTableBuilder::Build()` hands the text keyset to `marisa::Trie::build`,
which rejects duplicate keys. This fixture therefore expresses "duplicate"
semantics through repeated weights and repeated keys in the generator input
rather than through a repeated candidate string.
