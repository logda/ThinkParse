# 部署指南

ThinkParse 支持 CPU 试用、单机多 GPU，以及 API 与引擎分机的分布式部署。先选一种模式再启动；`cpu` 与 `gpu` 不要同时开。产品背景见 [概述](overview.zh.md)；架构见 [架构](architecture.zh.md)。

对外只有 `/api/v1` 与 `/api/v2`。引擎原生 `/v1` 不对外。

## 进程与端口

| 进程              | 启动方式                               | 地址                                                                           | 作用                                                |
| ----------------- | -------------------------------------- | ------------------------------------------------------------------------------ | --------------------------------------------------- |
| ThinkParse 网关   | `docker/docker-compose.yml`            | `0.0.0.0:8000`                                                                 | 客户端入口                                          |
| ThinkParse 协调器 | 同一 compose                           | 不对外                                                                         | 投递、轮询引擎、投影                                |
| PostgreSQL        | 同一 compose                           | 仅 compose 网络                                                                | 任务状态                                            |
| 对象目录          | 同一 compose 的卷 `thinkparse_objects` | 不映射宿主机                                                                   | 原文与结果。多机改为外部 S3，compose 不另起对象服务 |
| MinerU            | `cpu`，或 `gpu` / `gpu,gpu1`           | 一张卡：`mineru-router:8002`。两张卡：`mineru-gpu0:8002` 与 `mineru-gpu1:8002` | 每个容器只看见一张卡。`external` 模式不启动         |

客户端只访问 **8000**。MinerU `8002` 不映射到宿主机。

## 1. 选择模式并启动

在仓库根目录：`cp .env.example .env`，然后只选一种：

| 模式       | `.env`                                                                                                                     | 宿主机要求                                                | 档位                                                                                   |
| ---------- | -------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| `gpu`      | 一张卡：`COMPOSE_PROFILES=gpu`。两张卡：`COMPOSE_PROFILES=gpu,gpu1`，并设置下面的 `MINERU_BASE_URLS` 与 `THINKPARSE_SLOTS` | Docker、CUDA 可用的 NVIDIA 驱动、NVIDIA Container Toolkit | `MINERU_GPU_TIER=standard`：四档；`=basic`：`flash`、`basic`（不下载 VLM，适合小显存） |
| `cpu`      | `COMPOSE_PROFILES=cpu`                                                                                                     | Docker                                                    | `flash`、`basic`                                                                       |
| `external` | 清空 `COMPOSE_PROFILES`，设置 `MINERU_BASE_URL(S)`                                                                         | Docker                                                    | 该 MinerU 报告的档位                                                                   |

`external` 下不要保留 `http://mineru-router:8002`（该名只在 cpu/gpu profile 存在）。同机 MinerU 可用 `http://host.docker.internal:<端口>`。多台用 `MINERU_BASE_URLS`，逗号分隔。

同时写 `cpu,gpu` 时 compose 会因容器名冲突拒绝启动——这是故意的。

启动前修改 `POSTGRES_PASSWORD`。密码拼进连接串时请只用字母数字。

单机不设 `THINKPARSE_S3_ENDPOINT`。网关和协调器共用卷 `thinkparse_objects`。多机时网关与协调器必须设同一个外部 S3 的 endpoint、密钥和桶名；本地卷在设了 endpoint 之后不再被使用。

构建源默认 Docker Hub / PyPI。国内可按 `.env.example` 设置 `MINERU_*_BASE_IMAGE`、`CONTROL_BASE_IMAGE`、`PIP_INDEX_URL`。模型默认 `modelscope`，海外可设 `MINERU_DOWNLOAD_SOURCE=huggingface`。`compose up --build` 和 `make docker-build-*` / `make offline-bundle` 读的是同一份 `.env`，也可在命令行临时覆盖（`make offline-bundle PIP_INDEX_URL=...`）。

```bash
docker compose --env-file .env -f docker/docker-compose.yml config --services
docker compose --env-file .env -f docker/docker-compose.yml up -d --build
```

先用 `config --services` 确认：一张卡有 `mineru-gpu0`，两张卡还有 `mineru-gpu1`，`cpu` 有 `mineru-cpu`，`external` 没有这些引擎。

第一次构建：

- `gpu` 镜像下载 `MINERU_GPU_TIER` 所需模型；`standard` 含 VLM。
- `cpu` 镜像只下载 ONNX `basic`。

`up` 会等 MinerU 健康后再起网关（`start_period` 约 600 秒）。

### 并发起点

- `gpu`：每个 MinerU 容器只绑定一张卡，容器内 `--local-gpus auto` 只会看到这一张。`MINERU_GPU_CONCURRENCY` 是这一张卡上的在途数，默认 2。两张卡要同时写 `COMPOSE_PROFILES=gpu,gpu1`。
- `cpu`：单 worker；`MINERU_CPU_CONCURRENCY` 默认 1。
- 窗口默认 8；PDF 渲染与数值库线程默认 1。

ThinkParse 按**每个 MinerU 地址**的槽位放行。未写 `THINKPARSE_SLOTS` 时，每个地址用 `THINKPARSE_MAX_INFLIGHT`（默认 4）。两张卡时写成和 `MINERU_BASE_URLS` 等长的列表，每一项等于 `MINERU_GPU_CONCURRENCY`，例如并发 2 则 `THINKPARSE_SLOTS=2,2`。在途原文另有字节闸：`THINKPARSE_INFLIGHT_BYTE_LIMIT`（默认 1 GiB）。占用见 `GET /api/v2/stats`。

两张卡的 `.env`：

```bash
COMPOSE_PROFILES=gpu,gpu1
MINERU_BASE_URLS=http://mineru-gpu0:8002,http://mineru-gpu1:8002
MINERU_GPU_CONCURRENCY=2
THINKPARSE_SLOTS=2,2
```

`MINERU_BASE_URL` 不要写成逗号列表。同一个 Router 看见两张卡时，协调器的上传会固定落在其中一张卡上，另一张卡的利用率会一直是 0。

```bash
docker compose --env-file .env -f docker/docker-compose.yml ps
curl -sS http://127.0.0.1:8000/api/v2/tiers
```

- `discovered: true`：已从上游读到档位。
- `discovered: false`：上游尚未可达，列表只是配置允许值；先排障再压测。

同一台机器上的两张卡用两个 MinerU 地址。多台机器同样用 `MINERU_BASE_URLS`，每台机器上的每张卡各一个地址。

`/api/v1` 默认档始终是 `basic`。GPU 能跑 `standard` 不等于应改兼容客户端的默认档。

### 离线交付

目标机不能访问 Docker Hub、PyPI 或模型源时，在能联网的机器上打离线包，再拷到目标机装载。包里的镜像随 `ENGINE` 变化，和上表三种模式一一对应：

```bash
make offline-bundle                                  # gpu，MINERU_GPU_TIER 默认 standard
make offline-bundle MINERU_GPU_TIER=basic              # gpu，小显存
make offline-bundle ENGINE=cpu                         # cpu
make offline-bundle ENGINE=                            # external，不带 MinerU 镜像
make offline-bundle OFFLINE_FLAGS=--dry-run            # 只看镜像清单
make offline-bundle OFFLINE_FLAGS=--skip-build        # 只打包本机已有镜像
```

每个包都含 `thinkparse-control`、`thinkparse-mcp`、`postgres:16`，以及当前 `ENGINE` 对应的 MinerU 镜像。产物在 `dist/thinkparse-offline-<git describe>-<engine>.tar.gz`；`gpu` 的 `standard` 档含 VLM 权重，包会很大。`make offline-clean` 清理。

**打包机和目标机架构不同时**（例如在 Apple Silicon Mac 上打包、交付到 x86_64 Linux）必须指定目标平台，否则打出来的是打包机架构的镜像，目标机 `docker load` 后跑不起来：

```bash
make offline-bundle DOCKER_PLATFORM=linux/amd64
```

`DOCKER_PLATFORM` 会传给每个 `docker build` 和 `postgres` 的 `docker pull`，构建阶段走 x86 模拟（Docker Desktop / OrbStack 需开启 Rosetta），`mineru` 镜像体积大、耗时会明显长于原生构建。`bundle.sh` 会逐个核对镜像的 `Architecture`，同一 tag 下已有本机架构的旧镜像时直接报错，不会被误打进包；`MANIFEST.txt` 里的 `platform=` 记录了目标平台。打包完成后用 `docker image inspect <镜像> --format '{{.Architecture}}'` 复核为 `amd64` 再交付。`gpu` 档的 `vllm` 基础镜像只有 amd64 版本，在 Mac 上只能以这种方式构建；模拟环境下载模型权重若中断，重跑即可，已缓存的层不会重建。

目标机需要 Docker 与 Compose v2；`gpu` 模式另需自装 NVIDIA 驱动和 Container Toolkit，包里不带。

```bash
tar xzf thinkparse-offline-<ver>-<engine>.tar.gz && cd thinkparse-offline-<ver>-<engine>
./load.sh                        # 校验 sha256，docker load，核对 digest
cp .env.example .env            # COMPOSE_PROFILES / MINERU_GPU_TIER 已按包填好，改 POSTGRES_PASSWORD
make compose-up-offline ENGINE=<COMPOSE_PROFILES 的值>
```

`compose-up-offline` 等价于 `up -d --no-build --pull never`，只用已装载的镜像，不会尝试构建或拉取。Makefile 的 `ENGINE` 会覆盖 `.env` 里的 `COMPOSE_PROFILES`，两处必须一致；两张卡写 `ENGINE=gpu,gpu1` 并按上文设置 `MINERU_BASE_URLS`。后续 `compose-ps` / `compose-logs` / `compose-down` 在包目录里照常可用，验收走下面第 2、3 节。

升级：`compose-down` 后用新包重复上面步骤。新镜像按 tag 覆盖旧镜像，`postgres` 数据卷保留。

**在 GitHub Actions 上打包**：`gpu` 包的 `vllm` 基础镜像压缩后近 9GB，公网带宽差的开发机上拉取动辄数小时，中途断开还得从头拉。`.github/workflows/offline-bundle.yml` 把这一步放到 GitHub 托管的 runner（原生 amd64、机房带宽）上做。推 `v*` tag 即触发，四种类型各用一个 runner 并行构建，产物以不超过 1.9GB 的分片挂到该 tag 的 draft Release，确认无误后再 Publish：

| 类型 | `ENGINE` | `MINERU_GPU_TIER` | 包内的 MinerU 镜像 | 目标机 |
|---|---|---|---|---|
| `gpu-standard` | `gpu` | `standard` | `thinkparse-mineru:<ver>-gpu-standard`，含 VLM 权重 | NVIDIA GPU，全档位 |
| `gpu-basic` | `gpu` | `basic` | `thinkparse-mineru:<ver>-gpu-basic`，不含 VLM 权重 | 小显存 GPU，只跑 `flash` / `basic` |
| `cpu` | `cpu` | – | `thinkparse-mineru:<ver>-cpu` | 无 GPU |
| `external` | 空 | – | 不带 | 已有 MinerU 4.0，用 `MINERU_BASE_URL(S)` 接入 |

四种包目录结构相同，差别只在 `MANIFEST.txt` 的 `compose_profiles` / `mineru_gpu_tier` 和预填的 `.env.example`，装载后按上表选 `ENGINE` 启动即可。只想补一种类型时，在 Actions 页面手动 Run workflow 选 `type`，产物挂到草稿 Release `offline-ci`（每次运行清空重建）。

公开仓库的标准 runner 不限时；不要把 `runs-on` 换成 larger runner，那要计费。runner 是单块约 145GB 的盘，`gpu` 包峰值约占 60–80GB（镜像存储 + `images.tar`，构建缓存和已导出的镜像会及时清掉），每个 job 开始前要求根盘至少 80GB 可用，不满足时直接报错退出，重跑即可。草稿 Release 只有仓库写权限的人能下载，交付前先 Publish。

用 `docker/offline/fetch.sh` 拉包。它可续传、断流自动重试、按 sha256 校验后才算完成；不要用 `gh release download`——它不能续传也不重试，`--skip-existing` 还会把上次留下的截断文件判定为已下完。

```bash
sh docker/offline/fetch.sh <tag> gpu-standard     # 只下一类；类型: gpu-standard gpu-basic cpu external
sh docker/offline/fetch.sh <tag> --dest ~/Downloads/tp
sh docker/offline/fetch.sh <tag> --dry-run        # 只列出资产名与体积，不传输
```

仓库按 `origin` 远端推断（`--repo owner/name` 覆盖），需要已登录的 `gh`，因为草稿 Release 匿名取不到。产物除分片外还有 `.SHA256SUMS`（分片）、`.sha256`（整包）、`.MANIFEST.txt`、`.build.log`。

搬到内网目标机后（linux/amd64，≥25GB 空闲）：

```bash
V=<tag>; L=gpu-standard; N=thinkparse-offline-$V-$L.tar.gz
cat $N.part-* > $N                   # 只有一个分片时可直接改名，不必 cat
sha256sum -c $N.sha256               # 过传输有没有坏字节
tar xzf $N && cd thinkparse-offline-$V-$L
sh load.sh                           # 校验 images.tar，然后 docker load
cp .env.example .env                 # 至少填 POSTGRES_PASSWORD
make compose-up-offline ENGINE=gpu   # ENGINE 取 MANIFEST.txt 里的 compose_profiles
```

U 盘是 FAT32 时搬分片（单文件 4GB 上限），到目标机再合并。

## 2. 健康检查

```bash
curl -fsS http://127.0.0.1:8000/api/v1/health/live
curl -sS -D - http://127.0.0.1:8000/api/v1/health/ready -o /tmp/thinkparse-ready.json
cat /tmp/thinkparse-ready.json
```

`live` 应为 200。`ready` 在 MinerU 可达时为 200，否则 503。两种情况下 `components.task_store` 与 `components.object_store` 都应为 `true`。`components.mineru` 为 `false` 时不要提交作业。

负载均衡探活推荐 `GET /api/v2/health`（可不带 API key）。更深信息见 `/api/v1/health/deep`。

## 3. 整篇 PDF 往返

用仓库样例 `tests/files/2604.04771v2.pdf`（43 页）做验收。开发机上不要用「只解析几页」代替整篇 GPU 验收。

```bash
curl -sS \
  -F "file=@tests/files/2604.04771v2.pdf" \
  -F "backend=pipeline" \
  http://127.0.0.1:8000/api/v1/tasks/submit
```

响应应为 `pending` 并返回 `task_id`。不要传 `tier=standard` 或 `backend=vlm` 做第一轮兼容验收。

```bash
TASK_ID=<task_id>
while true; do
  BODY=$(curl -sS "http://127.0.0.1:8000/api/v1/tasks/${TASK_ID}")
  STATUS=$(printf '%s' "$BODY" | python3 -c 'import json,sys; print(json.load(sys.stdin)["task"]["status"])')
  echo "$STATUS"
  case "$STATUS" in
    completed|failed|cancelled) printf '%s\n' "$BODY" > /tmp/thinkparse-task.json; break ;;
  esac
  sleep 5
done
```

默认超时 7200 秒。内部 `projecting` 对外仍是 `processing`。

建议同时记录资源基线（在途为 1 时）：

```bash
nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv
free -h
curl -sS http://127.0.0.1:8000/api/v1/health/deep
```

## 4. 完成响应核对

第 3 步结束时，整份响应在 `/tmp/thinkparse-task.json`。不要直接打开这个文件：`images[].data_url` 是图片字节，样例论文大约几十张图，文件会到数十 MB。用下面的脚本看摘要。

```bash
python3 - <<'PY'
import json
from pathlib import Path

body = json.loads(Path("/tmp/thinkparse-task.json").read_text())
task = body["task"]
middle = body.get("middle_json") or {}
info = middle.get("pdf_info") or []
content = body.get("content_list") or []
images = body.get("images") or []
markdown = body.get("markdown_content") or ""
equations = [item for item in content if item.get("type") == "equation" and item.get("text")]
tables = [item for item in content if item.get("type") == "table" and "<table" in (item.get("table_body") or "")]
header = ""
for page in info:
    for block in page.get("discarded_blocks") or []:
        for line in block.get("lines") or []:
            for span in line.get("spans") or []:
                text = span.get("content") or ""
                if "2604.04771" in text:
                    header = text
print("status", task.get("status"))
print("error_message", task.get("error_message"))
print("pages", len(info), "page_size", info[0].get("page_size") if info else None)
print("schema_key", "schema" in middle)
print("equations", len(equations), "html_tables", len(tables))
print("markdown_chars", len(markdown), "same_as_data.content", markdown == (body.get("data") or {}).get("content"))
print("data_image_in_markdown", markdown.count("data:image"))
print("images", len(images), "first", None if not images else {k: images[0][k] for k in ("filename", "mime_type", "size_bytes")})
print("header", header or "(样例页眉未找到)")
PY
```

样例 `tests/files/2604.04771v2.pdf` 在 `basic` 档通过时，大致应看到：

- `status` 为 `completed`，`error_message` 为 `None`
- `pages` 为 43，`page_size` 不是 `[0, 0]`，`schema_key` 为 `False`
- `equations`、`html_tables` 都大于 0
- `same_as_data.content` 为 `True`，`data_image_in_markdown` 为 0
- `images` 大于 0；每项在 JSON 里还有 `data_url`，脚本故意不打印它
- `header` 含 `arXiv:2604.04771`

正文在 `markdown_content`。要阅读而不是核对时，另存成 Markdown：

```bash
python3 -c 'import json; from pathlib import Path; body=json.loads(Path("/tmp/thinkparse-task.json").read_text()); Path("/tmp/thinkparse-result.md").write_text(body["markdown_content"])'
```

图片不要从 `data_url` 里肉眼看。`/api/v2` 的完成任务给出 `output_files.images[].file_id`，用 `GET /api/v2/files/{file_id}/content` 下载单张。任务 JSON 本身不含 base64。

投影形状的夹具在 `tests/fixtures/legacy_projection/`。

## 5. 接到业务系统

验收通过、且显存 / 内存未顶满后，再把上游应用的解析 base URL 指到 `http://<host>:8000`。不要为了「填满 GPU」一次性把并发拉到很高：每次只加 1，并重复第 3 节的资源记录；内存先顶满就停。

加大并发时同时关注 `MINERU_GPU_CONCURRENCY`（或 CPU 对应项）与 `THINKPARSE_SLOTS` / `THINKPARSE_MAX_INFLIGHT`。详见 [运维与算力](operations.zh.md)。

## 6. 排障

| 现象                                             | 含义                                                                                                                                                   |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `ready` 503，`mineru` false                      | MinerU 未健康、未启用 profile，或 `external` URL 错误。看 `logs mineru-gpu` / `mineru-cpu`                                                             |
| `tiers.discovered` false                         | 读不到任何上游 `/v1/tiers`                                                                                                                             |
| 提交 400，`not available in this deployment`     | 当前部署无该档                                                                                                                                         |
| `failed`，错误来自上游拒绝                       | MinerU 4xx；不重试                                                                                                                                     |
| `pending` / `processing`，`upstream unavailable` | MinerU 断流或未响应。任务会退避重试，恢复后自动继续，不需要重启 ThinkParse                                                                             |
| 一直 `processing` 且心跳年龄持续变大             | 协调器没在跑：`logs -f reconciler`                                                                                                                     |
| `completed` 但缺 `content_list`                  | 投影异常；应标失败。若仍 completed，保留响应 JSON                                                                                                      |
| 提到 advanced / flash 的 400                     | `/api/v1` 拒 `advanced`；`flash` 需 `LEGACY_ALLOW_FLASH=true`                                                                                          |
| `.xml` / `.tex` / `.eml` 400                     | 未配置 `DOCLING_BASE_URL`                                                                                                                              |
| 离线包启动报 `no such image` / 尝试 pull         | `load.sh` 没跑完，或 `.env` 的 `COMPOSE_PROFILES` / `MINERU_GPU_TIER` 改成了包里没有的档位。看 `MANIFEST.txt` 的 `compose_profiles`、`mineru_gpu_tier` |

```bash
docker compose --env-file .env -f docker/docker-compose.yml logs -f gateway reconciler mineru-gpu
docker compose --env-file .env -f docker/docker-compose.yml down      # 保留卷
# down -v 会删除任务与产物
```

## 7. 第一轮不要做的事

- 不要把 `/api/v1` 默认档改成 `standard` 或 `advanced`
- 不要同时启用 `cpu` 和 `gpu`
- 不要用 `LEGACY_ALLOW_FLASH` 代替 `basic` 做首轮验收（`flash` 公式文本可能为空）
- 不要把每卡在途或全局槽位默认拉到 12；起点是每卡 2
- Docling 不在 PDF 首轮验收路径里
