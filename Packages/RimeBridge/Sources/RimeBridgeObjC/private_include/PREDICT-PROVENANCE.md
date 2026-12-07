# PREDICT Phase 1b private header provenance

Baseline librime `1300e568`; librime-predict `920bd41` (`plugins/predict`).
Every file below is a verbatim copy except `rime/common.h`, which is the
modified shim described in the research report (keep `RIME_COMMON_H_`,
include `<rime_api.h>` first, keep the `path` body and aliases, replace the
Boost block with `std::unordered_map/set`, omit `signals2`).

| Copied to include/ | Upstream path | SHA-256 (verbatim copy) |
|---|---|---|
| rime/resource.h | src/rime/resource.h | 9cd9d89c44e751b70c1ae8483ba252c840aac7de78ba54b51eb12f1beb631f48 |
| rime/dict/mapped_file.h | src/rime/dict/mapped_file.h | f313220f2241bcd81220b8e08ba1155438d6d7ae6391edaf48e9fff7b97a520a |
| rime/dict/string_table.h | src/rime/dict/string_table.h | 4593e1284cfcadbaa78f776afc1320a02ebb3b8aad1b518372ee073c8d269710 |
| rime/dict/table.h | src/rime/dict/table.h | 0f667b57fda1d045b6523c03b7d1a9e748dafb4e750b8acc2d38d6cee851714b |
| rime/dict/vocabulary.h | src/rime/dict/vocabulary.h | ba36570e9da4b7fb733e690a632c8dfb5235ed7a49e3a365c593acc6d349ddf4 |
| darts.h | include/darts.h | 09de3a97908f05a4ab40ef3aba50e1686f84cbcb4c82942c02201c6dd9fb0fc2 |
| marisa.h | deps/marisa-trie/include/marisa.h | f7b005214cfff1d2073dfba6be74bd59b7e2861250632239ec26abd41f6d1695 |
| marisa/agent.h | deps/marisa-trie/include/marisa/agent.h | 0a5da09b97a9a67d382113f55a57ce8d98f6137de323521a4798df7f05247b2c |
| marisa/base.h | deps/marisa-trie/include/marisa/base.h | 214d11f660afc8e061995baa825bbd2bead32434fe6edf3ce81c539ac341ebe4 |
| marisa/iostream.h | deps/marisa-trie/include/marisa/iostream.h | 8c9b9ef869a2678d73f006f91383c6fe236be923d4dc80a8b11324159da33e6a |
| marisa/key.h | deps/marisa-trie/include/marisa/key.h | 05c7fb57ca33957afe17bd01c2c0e3a6173e243b275a6a2413f5242a0c292010 |
| marisa/keyset.h | deps/marisa-trie/include/marisa/keyset.h | 79bbae39865308f94422c0cade0cdf45615a5ee65667e6f16c1f14663d0ae4f2 |
| marisa/query.h | deps/marisa-trie/include/marisa/query.h | aab0ad33bbdbb0d18d36ea47a4bf800d04644c44347c546658e9baf8ef5e68c6 |
| marisa/stdio.h | deps/marisa-trie/include/marisa/stdio.h | d884791e3863239bc1250686ad9308fc8f96148506a6b03050275f01af44c92c |
| marisa/trie.h | deps/marisa-trie/include/marisa/trie.h | e71222e2224258f00a2498b041c9f037e3f5d373ff65eb92dad4a2d0c8a5c01b |
| predict_db.h | plugins/predict/src/predict_db.h | 210b07c8b81437921a54d5cd11bf8d1d47044debe000e5497409e18e8e28df0f |

Upstream licences: librime BSD-3-Clause; librime-predict BSD-3-Clause
(bundled verbatim as `LIBRIME-PREDICT-BSD-3-Clause.txt`).
