# ThinkParse 离线交付包

版本 `@VERSION@`，引擎档位 `@LABEL@`。本包自带全部镜像和启动文件，目标机不需要访问 Docker Hub、PyPI 或模型源。

## 包内容

| 文件 | 用途 |
|---|---|
| `images.tar` | 全部 Docker 镜像（一次 `docker load`） |
| `images.sha256` | `images.tar` 校验值 |
| `MANIFEST.txt` | 版本、构建时间、git commit、引擎参数、镜像 digest |
| `load.sh` | 校验并装载镜像，打印下一步 |
| `README.zh.md` | 本文件 |
| `Makefile` | 只需用 `compose-*` 目标；`install` / `lint` / `test` 在目标机不可用 |
| `.env.example` | 配置模板，`COMPOSE_PROFILES` 和 `MINERU_GPU_TIER` 已按本包填好 |
| `docker/docker-compose.yml` | 与仓库一致，从 `Makefile` 的 compose 目标引用 |

## 前置条件

- Docker Engine 24+ 和 Docker Compose v2（`docker compose` 子命令）
- GNU make（没有 make 也可以直接用 `docker compose`，见下文）
- 磁盘：`images.tar` 解压后约 2 倍大小（镜像层 + 装载后的本地存储）
- `gpu` 档位：主机已安装 NVIDIA 驱动和 NVIDIA Container Toolkit（`nvidia-smi` 和 `docker info | grep -i nvidia` 正常）。本包不包含驱动和 Toolkit，需按主机环境另行安装

## 安装

```sh
tar xzf thinkparse-offline-@VERSION@-@LABEL@.tar.gz
cd thinkparse-offline-@VERSION@-@LABEL@

./load.sh                    # 校验 images.tar，docker load，逐个确认镜像
cp .env.example .env
```

编辑 `.env`：

- `POSTGRES_PASSWORD`：对外暴露主机前必须修改
- `THINKPARSE_PORT`：默认 8000
- `THINKPARSE_API_KEY`：需要保护 `/api/v2` 时设置
- `MCP_STATIC_TOKEN`：需要保护 MCP 时设置

`COMPOSE_PROFILES` 和 `MINERU_GPU_TIER` 已按本包填好，不要改成包里没有的档位，否则 compose 找不到镜像。

启动：

```sh
make compose-up-offline ENGINE=<COMPOSE_PROFILES 的值>
```

`ENGINE` 必须和 `.env` 里的 `COMPOSE_PROFILES` 一致，Makefile 用它覆盖 `.env`。例如单卡 GPU：

```sh
make compose-up-offline ENGINE=gpu
```

没有 make 时直接调用：

```sh
docker compose --env-file .env -f docker/docker-compose.yml up -d --no-build --pull never
```

`--no-build --pull never` 保证 compose 只用已装载的镜像，不会尝试联网。

首次启动时 MinerU 要预加载模型，`start_period` 最长约 600 秒，`make compose-ps` 显示 healthy 后网关才开始接受任务。

## 验证

```sh
make compose-ps
curl -s http://localhost:8000/api/v1/health     # ready 时返回 200
```

## 常用命令

| 命令 | 作用 |
|---|---|
| `make compose-ps` | 查看服务状态 |
| `make compose-logs` | 跟随日志 |
| `make compose-down` | 停止服务，保留数据卷 |

## 升级

1. 在目标机 `make compose-down`
2. 解压新包，执行新包的 `./load.sh`（新镜像按 tag 覆盖旧镜像，`postgres` 数据卷保留）
3. 用新包目录里的文件重新 `cp .env.example .env`，把旧 `.env` 的密码和参数搬过来
4. `make compose-up-offline ENGINE=...`

回退：用旧包重复同样步骤即可，镜像 tag 不同时新旧版本可以共存。

## 两卡 GPU

`@LABEL@` 档位为 `gpu-*` 时，若主机有两张卡，编辑 `.env`：

```
COMPOSE_PROFILES=gpu,gpu1
MINERU_BASE_URLS=http://mineru-gpu0:8002,http://mineru-gpu1:8002
THINKPARSE_SLOTS=2,2
```

启动时 `make compose-up-offline ENGINE=gpu,gpu1`。不要同时启用 `cpu` 和 `gpu`。

## 镜像清单

@IMAGES@

digest 为 `docker image inspect` 的镜像 ID，装载后可用 `docker images --digests` 核对。
