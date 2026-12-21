# 给 DeepSeek 的技术求助提示词

---

## 你是谁 / 你的任务

你是一位资深的 Linux / Docker / Python 运维专家。我正在一台很老的机器上部署一个 QQ 机器人（AstrBot v4.28.2），遇到了 9 个具体的技术问题。请你**只给建议和可执行的命令方案，不要假设你能直接改我的文件**。

我的要求：
1. 每个问题都给出**可直接复制执行的命令**，不要只讲原理
2. 如果有多种方案，按推荐程度排序
3. 注意我的硬件和网络限制（见下文），不要给我需要 SSE4.1 或需要访问国外源的方案
4. 如果某个问题你不确定，直接说"不确定"，不要编
5. 输出格式：按问题编号回答，每个问题下面列「推荐方案」「备选方案」「注意事项」

---

## 一、环境背景（硬约束）

- **操作系统**：MX Linux（Debian Trixie 内核），amd64
- **init 系统**：sysVinit（PID 1 是 `init`，没有 `systemctl`，用 `sudo service docker start`）
- **CPU**：Intel Pentium E5500 @ 2.80GHz（2008 年 Wolfdale 双核）
  - 只支持：`sse sse2 ssse3 pni cx16 xsave`
  - **不支持**：`sse4_1`、`sse4_2`、`popcnt`、`avx`、`avx2`、`fma`
- **内存**：3.8 GiB + 4 GiB swap
- **网络**：中国大陆
  - `pypi.org` 不通、`mirrors.aliyun.com` 不通、`mirrors.cloud.tencent.com` 不通
  - 只有 `pypi.tuna.tsinghua.edu.cn`（清华源）通
  - GitHub 从宿主机和容器都通
  - Docker 镜像走 `docker.1ms.run` 代理
- **部署方式**：全部用 Docker，不用裸机安装

---

## 二、部署架构

`~/qqbot/docker-compose.yml` 三个服务：

1. **napcat**（`docker.1ms.run/mlikiowa/napcat-docker:v4.18.28`）—— QQ 协议端，WS 连到 astrbot
2. **astrbot**（自建派生镜像 `qqbot-astrbot:numpy-sse2`）—— 机器人主程序，15 个插件
3. **searxng**（`docker.1ms.run/searxng/searxng:latest`）—— 自建搜索，给联网搜索插件用

AstrBot 版本 **v4.28.2**。数据卷 `./data/astrbot:/AstrBot/data`。

---

## 三、已经解决的历史问题（不用重复建议）

1. **NapCat 崩溃**：QQ 自带 `libvips-cpp.so.42` 用了 SSE4.1 指令 → SIGILL。已换成 Ubuntu 的 8.12.1 版本（同 ABI 42，零 SSE4.1）挂载解决。
2. **AstrBot 崩溃循环（重启 22 次）**：根因是 numpy 2.x 的 x86_64 wheel 编译基线是 x86-64-v2（需要 SSE4.2），本机只有 SSE2 → `import numpy` 直接 SIGILL（退出码 132，无 traceback）。
   - 用 `PYTHONFAULTHANDLER=1` 抓到栈：`numpy/_core/multiarray.py line 11 in <module>`
   - AstrBot 官方 `/AstrBot/requirements.txt` 第 1364 行把 numpy 钉死在 `numpy==2.5.3`，它的「核心依赖版本保护」会读这个文件生成 pip 的 `-c` 约束文件，装插件依赖时把 numpy 强装回 2.5.3
   - 已通过自建 Dockerfile 派生镜像解决：改掉 requirements.txt 那一行 + `pip install numpy==1.26.4`
3. **onnxruntime / transformers / torch 在本机完全不可用**（编译时用了 SSE4.1+，无解），所以依赖它们的插件已永久删除。
4. **联网搜索装错工具**：AstrBot 内置 `provider_settings.web_search` 默认开启且 provider 是 `tavily`（没 key，必然报错），LLM 会优先选它而不选我们装的 14 个 `searxng_*` 工具 → 已通过 `PUT /api/v1/system-config` 把它设为 `false`。
5. **AstrBot 默认 PyPI 镜像 `mirrors.aliyun.com` 在本机不通** → 已改成清华源（改 `data/astrbot/cmd_config.json` 的 `pypi_index_url`）。
6. **`docker cp` 是往 root 所有的 `plugins/` 目录写东西的唯一可行方式**（宿主机 `cp`/`mv` 都「权限不够」）。

---

## 四、现在卡住的 9 个问题

### 问题 1：Docker 镜像构建极慢甚至卡死

我为了让 pip 装的包在 `docker compose up -d --force-recreate` 后不丢失，把所有依赖固化进 `Dockerfile.astrbot`（`FROM` AstrBot 官方镜像 + 一次装 30 多个包 + `playwright install chromium` + `apt-get install libportaudio2`）。

**结果 `docker compose build` 跑了 40 多分钟还没结束，最后只能 `kill`。**（上一次构建花了约 7 分钟，这次因为加了 `apt-get` 和更多包就卡住了。）

**具体问：**
- Dockerfile 里一次性 `pip install` 30 多个包，怎样做才能充分利用**层缓存**、避免每次改动都全量重装？
- `pip install` 和 `apt-get install` 放在同一个 Dockerfile 里，有什么常见陷阱会导致极慢/卡死？
- 有没有办法让 `docker compose build` 显示实时进度而不是卡住不动？
- 是不是应该用 `--mount=type=cache` 做 pip 缓存？在 `docker compose build` 下怎么开（需要 BuildKit？sysVinit 环境下 BuildKit 有坑吗）？

---

### 问题 2：容器可写层丢失 pip 包，如何正确持久化

Docker 容器的 `site-packages` 在**容器可写层**，`docker compose up -d --force-recreate` 或换镜像后就回到镜像初始状态。我已经踩过两次：手动 `pip install` 的 `imageio-ffmpeg`、`pillowmd` 在重建后消失，导致点歌/QQ空间功能静默失败。

**具体问：**
- 除了「固化进镜像」（导致问题 1 的慢），有没有更优雅的方案？比如**把 `/usr/local/lib/python3.12/site-packages` 挂载成宿主机 volume**？这样做有什么坑（权限、跨镜像版本、pip 元数据）？
- 还是说应该**用 `docker commit`** 把运行中的容器保存成新镜像？
- 或者干脆**接受重建后由 AstrBot 自己重新装依赖**（它确实会读插件 requirements.txt 自动装）？这样启动要多花 2-3 分钟，是唯一代价吗？

---

### 问题 3：AstrBot v4.28 的配置持久化机制

我用 `PUT http://localhost:6185/api/v1/system-config`（OpenAPI，Bearer `abk_xxx` 鉴权）把 `provider_settings.web_search` 从 `true` 改成 `false`，**接口返回 `{"status":"ok","message":"保存成功~"}`，回查也确实是 `false`，功能也立刻生效了**。

但 `docker compose stop` 再 `start` 之后，`data/astrbot/cmd_config.json` 的 `web_search` **又变回了 `true`**（文件的 mtime 变成了容器启动时刻，说明 AstrBot 启动时重写了它）。

**具体问：**
- AstrBot v4.28 引入了 **config profile / config-routes** 系统（`/api/v1/config-profiles`、`/api/v1/config-routes`），它的配置**权威来源**到底在哪？`cmd_config.json` 是「全量配置」还是「仅存与默认值的差量」？
- 为什么 API 改完生效了、但重启后被回滚？是不是我 PUT 的 payload 结构不对（我传的是 GET 拿到的 `data.config` **完整对象本身**，因为套一层 `{"config": ...}` 会报 `agent_runner must be an object`）？
- 正确的、能扛住重启的改配置方式是什么？（WebUI 密码由用户自己管，我只有 OpenAPI key）

---

### 问题 4：`astrbot_plugin_livingmemory` 缺 Embedding Provider

这个插件（长期记忆）每 30 秒报一次：

```
[ERRO] [core.plugin_initializer:376]: 等待插件初始化超时（30.0秒）
[INFO] [core.plugin_initializer:216]: 等待 Provider 就绪（未就绪: Embedding Provider）...
```

插件的 `provider_settings.embedding_provider_id` 是空的（留空表示用 AstrBot 默认），而 AstrBot 里**一个 embedding provider 都没有**。

我的 LLM 用的是第三方 OpenAI 兼容中转 `https://your-relay.example.com/v1`（模型 `deepseek-v4.1-flash`），**该中转站 `/v1/models` 只返回 1 个模型，没有任何 embedding 模型**，也没有免费的。

**本机跑不了本地 embedding**（`sentence-transformers`/`onnxruntime` 需要 SSE4.1，本机 CPU 不支持）。

AstrBot 支持的 embedding provider 类型：`openai_embedding`、`dashscope_embedding`、`gemini_embedding`、`nvidia_embedding`、`ollama_embedding`。

**具体问：**
- 这个插件在**完全没有 embedding provider** 的情况下，能不能降级成纯关键词（BM25）模式运行？它的配置里有 `recall_engine`、`fusion_strategy.rrf_k`、`graph_memory` 等，说明是**混合检索**（BM25 + 向量）。有没有办法只保留 BM25、让它不要求 embedding？
- 如果必须要 embedding：**2024-2026 年有哪些国内可访问、有免费额度的 embedding API？**（DashScope 阿里云百炼的 `text-embedding-v3/v4` 免费额度还在吗？怎么申请？）
- 本机 CPU 只有 SSE2，**有没有纯 SSE2 基线编译的轻量中文 embedding 方案**？
- 或者最省事：**直接禁用这个插件**，只保留报错消失？禁用后会不会影响别的插件（`private_companion` 之类）？

---

### 问题 5：AstrBot 插件被自动「inactivated」后如何正确恢复

`astrbot_plugin_disaster_warning`（灾害预警）本来加载正常，某时刻起日志变成：

```
Loading plugin astrbot_plugin_disaster_warning ...
Plugin astrbot_plugin_disaster_warning is disabled.
```

我查到 SQLite 数据库 `data/astrbot/data_v4.db` 的 `preferences` 表里有：

```
key = 'inactivated_plugins'
value = {"val": ["data.plugins.astrbot_plugin_disaster_warning.main"]}
```

**具体问：**
- AstrBot 在什么情况下会把插件加进 `inactivated_plugins`？（我怀疑是它反复报错后被自动禁用，或用户在 WebUI 点了禁用）
- **直接 `DELETE FROM preferences WHERE key='inactivated_plugins'` 是正确做法吗？** 还是说 AstrBot 在内存里也缓存了这份列表、删表会被覆盖回去？
- 有没有官方 API 可以重新启用插件？

---

### 问题 6：中转站偶发 503

日志里 21 次：

```
Error code: 503 - {'error': {'code': 'model_not_found',
  'message': 'No available channel for model deepseek-v4.1-flash under group free (distributor)',
  'type': 'new_api_error'}}
```

同一个 key **直连测试 5 次全部成功**（`{"choices":[{"message":{"content":"三个字"}}]}`），所以 key 没问题。看起来是「免费分组」容量被占满。

**具体问：**
- `No available channel ... under group free` 具体是什么机制？是并发限流、还是该模型在免费分组下线了？
- 我该在 AstrBot 侧加什么**重试/降级**配置来缓解？（AstrBot 日志显示它已经自动重试到 5/5 次）

---

### 问题 7：音乐插件的 QQ 卡片需要付费 key

`astrbot_plugin_music` v2.2.0 的 `ark_key` 是空的，默认 `send_modes` 优先级第一位是 `ark_card(签名卡片)`，它调的第三方接口 `https://apii.xianyuw.cn/api/v1/qq-musicArk` 返回 **HTTP 401**。降级链是：

```
['ark_card(签名卡片)', 'record_local(本地语音)', 'record_link(语音链接)', 'file_local(本地文件)', 'file_link(文件链接)', 'text(文本模式)']
```

**具体问：**
- 这个 `ark_key` 从哪申请？是必须付费吗？
- 有没有免费的替代 `send_modes` 配置能正常发歌（比如 `record_link`）？

---

### 问题 8：⭐ 传递性依赖冲突 —— `mijiaAPI` 把 AstrBot 依赖的 `mcp` 顶掉了

我给 `astrbot_plugin_reality_companion` 装依赖时，`pip` 输出了：

```
ERROR: pip's dependency resolver does not currently take into account all the packages that are installed.
astrbot 4.28.2 requires chardet~=5.1.0, but you have chardet 5.2.0 which is incompatible.
astrbot 4.28.2 requires mcp<2,>=1.8.0, but you have mcp 2.3.0 which is incompatible.
    Uninstalling mcp-1.30.0:
      Successfully uninstalled mcp-1.30.0
Successfully installed ... mijiaAPI-4.1.3 ... mcp-2.3.0 ...
```

**也就是 `mijiaAPI==4.1.3` 拉了一个 `mcp>=2`，把 AstrBot 要求的 `mcp<2` 覆盖了。**

我原本想用 `pip check` 做冲突预检，但**`pip check` 只能检查"已装包之间"的冲突，检查不出"某个插件依赖会触发升级、从而破坏另一个包"这种传递性冲突** —— 我是装完才在 pip 输出里看到的，等于**事后才发现**。

**具体问：**
- **装插件前如何做「预演式」依赖冲突检测？** 我想到的是 `pip install --dry-run --report -` 看会动哪些包，或者 `pip install --dry-run` + 对比 diff。有没有更成熟的工具/命令能在**真正安装前**就列出「这次安装会升级/降级/卸载哪些包」？
- `mijiaAPI==4.1.3` 为什么必须 `mcp>=2`？有没有办法**只装 mijiaAPI 而不动 mcp**？（比如 `pip install --no-deps mijiaAPI`，然后手动补它真正需要的依赖？）
- AstrBot 侧的「核心依赖版本保护」是通过 pip 的 `-c constraints.txt` 实现的。**我能不能自己往这个约束文件里加 `mcp<2`**，让 AstrBot 自动装插件依赖时也遵守？这个约束文件是 AstrBot 从 `/AstrBot/requirements.txt` 动态生成到 `/tmp/tmpXXXX_constraints.txt` 的，有没有办法追加自定义约束？
- 现在 `mcp` 已经是 2.3.0 了，**怎么安全降回 1.x**（`pip install "mcp<2"` 会不会把 mijiaAPI 又搞坏）？

---

### 问题 9：Playwright Chromium 下载成功但缺系统库，跑不起来

我用 `PLAYWRIGHT_DOWNLOAD_HOST=https://cdn.npmmirror.com/binaries/playwright` 成功下载了 Chromium（`~/.cache/ms-playwright/chromium_headless_shell-1243` 存在），但一启动就：

```
<launched> pid=133
[pid=133][err] .../chrome-headless-shell: error while loading shared libraries
[pid=133] <process did exit: exitCode=127, signal=null>
```

`ldd` 查出缺 8 个库：

```
libXcomposite.so.1  libXdamage.so.1  libatk-1.0.so.0  libatk-bridge-2.0.so.0
libatspi.so.0  libnspr4.so  libnss3.so  libnssutil3.so
```

我尝试过 `playwright install --with-deps chromium`（会走 `apt-get`），但**两次都被 OOM/kill（退出码 137）**，因为这台机器只有 3.8 GiB 内存且当时 AstrBot 在崩溃循环抢 CPU。

**具体问：**
- 在**内存只有 3.8 GiB** 的 Debian 容器里，安装 Chromium 的全部系统依赖**最少需要装哪几个 apt 包**？（我想精简，不想让 apt 拉一大堆推荐包）
- `apt-get install` 被 OOM kill 有什么办法规避？（`--no-install-recommends`？分批装？限制并发 `APT::Acquire`？加 swap？）
- 在 **sysVinit 环境**下用 Docker 构建时跑 `apt-get`，有没有已知的坑？

---

## 五、我最想要的答案（按优先级）

1. **怎么让 Docker 镜像构建从 40 分钟降到几分钟**（层缓存 / cache mount / 拆分 Dockerfile / 换 Base）
2. **装插件前怎么做「预演式」依赖冲突检测**（要能提前看到"这次安装会升级/卸载哪些包"，而不是装完才在 pip 输出里发现 `mcp` 被顶掉）
3. **pip 包持久化的最佳实践**（volume 挂 `/usr/local/lib/python3.12/site-packages` 到底行不行 / 还是该 `docker commit`）
4. **AstrBot v4.28 配置的正确持久化方式**（为什么 `PUT /api/v1/system-config` 改完生效了、重启却回滚）
5. **`livingmemory` 无 embedding provider 怎么降级**，或推荐国内有免费额度的 embedding API
6. **怎么把 `inactivated_plugins` 里的插件正确恢复**
7. **`mcp` 被 `mijiaAPI` 顶到 2.x 后怎么安全降回 1.x**，以及能否往 AstrBot 的 pip 约束里追加自定义约束
8. **内存 3.8 GiB 下装 Chromium 系统依赖的最小 apt 包列表**

---

## 输出格式要求

请按以下格式回答每个问题：

```
### 问题 X：[问题标题]

**推荐方案：**
（具体命令，可直接复制执行）

**备选方案：**
（如果推荐方案不行，退而求其次的做法）

**注意事项：**
（坑、风险、需要确认的点）
```

不要写客套话，直接给方案。如果某个问题你不确定，明确说"不确定"并给出你推测的方向。
