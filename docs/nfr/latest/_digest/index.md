# nfr digest index

- source: `nfr/latest/nfr-grade.yaml`
- source_sha256: `17a0d26f96fe632a65739add445c2ecd39d4d53bcbd87b34d86f92d1d6f1a507`
- generated_by: `buildDigest.js`（派生物。正本の sha256 と各 file の sha256 が一致するときだけ有効。不一致なら再生成する）

| section | file | name | lines | bytes | status | file_sha256 |
|---|---|---|---:|---:|---|---|
| `model_system` | `_digest/model_system.yaml` | - | 3 | 424 | ok | `946c96ea5956aca33f621c18ed03dbbeb7a1844fa5facb1d580e69e29f596b6e` |
| `categories[id=A]` | `_digest/category-A.yaml` | 可用性 | 171 | 9615 | ok | `db539a4e5ec23cfce7581a50bed36b129ab758bd95fe3dc808f41216c2820cff` |
| `categories[id=B]` | `_digest/category-B.yaml` | 性能・拡張性 | 179 | 18541 | ok | `81a92b2e9cbc4a2fc37969fa62ea201591811eaf8c71b2777898cb61bbeca473` |
| `categories[id=C]` | `_digest/category-C.yaml` | 運用・保守性 | 241 | 18550 | ok | `05176ec7f18d4fdb0aeeb29854f2a91ca6a31936b4dd2d6d191582dc776234a7` |
| `categories[id=D]` | `_digest/category-D.yaml` | 移行性 | 118 | 5505 | ok | `86b6fc5d245d7da05fee7ffa91c9f46779bdc73ee83c87a2ca2fb2282a58b56b` |
| `categories[id=E]` | `_digest/category-E.yaml` | セキュリティ | 272 | 14369 | ok | `569c0ebe38b6443b91b713ca0a28cf8e710ab2b411a13ffc03dea9581701cc9f` |
| `categories[id=F]` | `_digest/category-F.yaml` | システム環境・エコロジー | 158 | 8774 | ok | `323336df7076ff8a73999217e2b6e7cb1991528aae8e586b11e2be4f060aaf6e` |

読み方: 必要な section の file だけを読む。`not_applicable` は正本にセクションが無い（元ファイルを読みに行かない）。
nfr の `name` 列はカテゴリ名（id ↔ 名前の対応はここで確認する）。
