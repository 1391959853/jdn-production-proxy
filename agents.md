# agents.md — `jdn-production-proxy/`

定位：正式生产节点的发布仓库，对接 GitHub（总纲 R6）。

## 红线

- 改前先报基线：`HEAD`、`VERSION`、`bin/` 制品 SHA-256。
- `commit`、`push`、打 tag 一律逐次令我。
- 版本号三处一致：`VERSION`、`compose.yaml` 与 `README.md` 内嵌、`bin/` 制品。
- 改完跑 `sh -n` 三个脚本、`docker compose config`、`bin/SHA256SUMS.txt` 比对。
- 本区改动不等于线上生效；未部署必须写明未部署。
