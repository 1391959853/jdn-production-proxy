# agents.md — `jdn-production-proxy/`

定位：正式生产节点的发布仓库，对接 GitHub（总纲 R6）。

## 红线

- 改前先报基线：`HEAD`、`VERSION`、`bin/` 制品 SHA-256、`install.sh` 与 `manifest.json` 的 SHA-256。
- `commit`、`push`、打 tag 一律逐次令我。
- 版本号一致：`VERSION`、`manifest.json`、`README.md` 内嵌版本与 `bin/` 制品。
- 改完跑 `sh -n install.sh entrypoint.sh arch-exec.sh`、`bin/SHA256SUMS.txt` 比对，并核对
  `manifest.json`（含 `install.sha256` 与 `install.sh` 实际 SHA-256 一致）。
- 改 `install.sh` 必须重算并把新 SHA-256 写回 `manifest.json` 的 `install.sha256`，同步源仓库与
  本发布仓同名文件；只记录新哈希，不擅自打 tag。
- `manifest.json` 的 `install.tag` 必须与 `VERSION` 对应，`install.url` 指向该固定 tag；签名 URL
  仍按 `docs/release-sync.md` 维护。
- 本区改动不等于线上生效；未部署必须写明未部署。
