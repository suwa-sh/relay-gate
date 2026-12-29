# nfr digest index

- source: `nfr/latest/nfr-grade.yaml`
- source_sha256: `97627a6f95d212b00d7ef7b8d4d961f32710bcf49ed011e28c394530bbf05106`
- generated_by: `buildDigest.js`（派生物。正本の sha256 と各 file の sha256 が一致するときだけ有効。不一致なら再生成する）

| section | file | name | lines | bytes | status | file_sha256 |
|---|---|---|---:|---:|---|---|
| `model_system` | `_digest/model_system.yaml` | - | 3 | 424 | ok | `2db67cfbf7b1e9b483ca423649e5bd1c1315826330ae0f44b9728bc5c87fcb79` |
| `categories[id=A]` | `_digest/category-A.yaml` | 可用性 | 171 | 9615 | ok | `c9553798aae0bef8b7ae359e3204cac2ab40a20f8ce33a5222a4b18577866f37` |
| `categories[id=B]` | `_digest/category-B.yaml` | 性能・拡張性 | 179 | 18541 | ok | `c2abf633286ac3c79a2c3cdb86c51bcca18f1bf1b7524f6e4ba2673d4a5ca022` |
| `categories[id=C]` | `_digest/category-C.yaml` | 運用・保守性 | 241 | 18496 | ok | `2da74eb5d45b0028cdebb429dca230f44597606b2fc96eecd33c8385e2bb1db7` |
| `categories[id=D]` | `_digest/category-D.yaml` | 移行性 | 118 | 5505 | ok | `fd936aec3612d2681b717da5a28bccacfe9d920e63a79e987c305d670e884194` |
| `categories[id=E]` | `_digest/category-E.yaml` | セキュリティ | 272 | 14369 | ok | `5ccfec2b2bc16ba99f26e27ce6f9bc52d3e0b17b83a74bfe6b76a5860b2a3fda` |
| `categories[id=F]` | `_digest/category-F.yaml` | システム環境・エコロジー | 158 | 8774 | ok | `56960a55fd197d6d194d1f11a82bdbf9ed583fb301850a23d5d25579ad5d5cf1` |

読み方: 必要な section の file だけを読む。`not_applicable` は正本にセクションが無い（元ファイルを読みに行かない）。
nfr の `name` 列はカテゴリ名（id ↔ 名前の対応はここで確認する）。
