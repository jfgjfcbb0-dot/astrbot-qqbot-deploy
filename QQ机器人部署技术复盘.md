# QQ 机器人部署技术复盘

> 本文档用于发给 DeepSeek 做二次审查/补充建议。
> 包含：项目概况 → 已解决问题的来龙去脉 → 当前卡住的问题与初步方案 → 交付文件的改动说明。
> 请你基于以下上下文，指出我方案中的错误、遗漏或更优解。

---

## 一、项目概况

**目标**：在一台老机器上用 Docker 部署一个 QQ 聊天机器人。

**技术栈**：
- AstrBot v4.28.2（机器人主程序，Python 3.12）
- NapCat v4.18.28（QQ 协议端）
- SearXNG（自建搜索引擎）

**硬件约束（非常关键）**：
- CPU：Intel Pentium E5500（2008 年），**只支持 SSE2/SSSE3，不支持 SSE4.1/4.2/AVX**
- 内存：3.8 GiB + 4 GiB swap
- 系统：MX Linux（Debian Trixie），**sysVinit 不是 systemd**
- 网络：中国大陆，**只有清华 PyPI 源通**，阿里云/腾讯源都不通

**部署方式**：三个服务都在 `~/qqbot/docker-compose.yml` 里，全部 Docker 部署。

---

## 二、已解决的问题（按时间顺序）

### 问题 A：NapCat 启动即崩溃（SIGILL）

**现象**：NapCat 容器启动后立刻退出，退出码 132（非法指令）。

**根因**：QQ 客户端自带的 `libvips-cpp.so.42` 编译时用了 SSE4.1 指令，本机 CPU 不支持，一加载就 SIGILL。

**解决方案**：
- 从 Ubuntu 仓库找了一个同 ABI 版本（8.12.1，SONAME 都是 42）的 libvips
- 挂载进容器覆盖掉 QQ 自带的那个
- 零 SSE4.1，能跑

---

### 问题 B：AstrBot 崩溃循环（重启 22 次）

**现象**：AstrBot 容器启动后不断重启，退出码 132，**没有任何 Python traceback**。

**根因**：
- numpy 2.x 的官方 wheel 编译基线是 x86-64-v2（需要 SSE4.2 + POPCNT）
- 本机只有 SSE2，`import numpy` 直接 SIGILL
- 用 `PYTHONFAULTHANDLER=1` 抓到栈：`numpy/_core/multiarray.py line 11 in <module>`

**为什么会自动装 numpy 2.x**：
- AstrBot 官方镜像的 `/AstrBot/requirements.txt` 第 1364 行把 numpy 钉死在 `numpy==2.5.3`
- AstrBot 有「核心依赖版本保护」机制：装插件依赖时，会读 requirements.txt 生成一个 pip `-c constraints.txt`，把 numpy 强装回 2.5.3

**解决方案**：
- 自建 Dockerfile 派生镜像（`FROM` 官方镜像）
- 改掉 requirements.txt 那一行的 numpy 版本
- 手动 `pip install numpy==1.26.4`（1.26.4 是最后一个支持纯 SSE2 的版本）

---

### 问题 C：联网搜索装了但没用

**现象**：装了 SearXNG 插件，但 LLM 调用工具时报 tavily key 错误。

**根因**：AstrBot 内置的 `provider_settings.web_search` 默认开启，provider 是 tavily（没 key 必然报错）。LLM 会优先选内置工具，而不是我们装的 SearXNG 工具。

**解决方案**：通过 OpenAPI `PUT /api/v1/system-config` 把 `web_search` 设为 `false`。

---

### 问题 D：PyPI 镜像不通

**现象**：AstrBot 自动装插件依赖时失败，连不上默认的阿里云源。

**根因**：本机网络环境下 `mirrors.aliyun.com` 不通。

**解决方案**：改 `data/astrbot/cmd_config.json` 里的 `pypi_index_url` 为清华源。

---

## 三、当前卡住的 9 个问题

### 问题 1：Docker 构建 40 分钟卡死

**现象**：为了让 pip 装的包在 `--force-recreate` 后不丢失，把 30 多个包 + apt-get + playwright install 全塞进 Dockerfile 的一个 RUN 里。上次构建 7 分钟，这次 40 分钟没跑完只能 kill。

**初步分析**：
- 所有东西塞一个 RUN，任何改动都导致全量重装
- 3.8G 内存下 pip 解析依赖可能被 OOM kill
- 没有实时进度输出，看起来像"卡住"

**豆包给的初步方案**（待 DeepSeek 审查）：
- 拆成 4 层：系统依赖 → pip 包清单 → Playwright 浏览器 → 应用补丁
- 用 BuildKit `--mount=type=cache,target=/root/.cache/pip` 做 pip 缓存
- 用 `--progress=plain` 显示实时输出
- 构建前停掉其他容器腾内存

---

### 问题 2：容器重建后手动装的 pip 包丢失

**现象**：`docker compose up -d --force-recreate` 后，手动 `pip install` 的 `imageio-ffmpeg`、`pillowmd` 就没了，导致点歌/QQ空间静默失败。

**初步分析**：site-packages 在容器可写层，重建就丢。

**豆包给的初步方案**（待 DeepSeek 审查）：
- ❌ 不要挂载 `/usr/local/lib/python3.12/site-packages` 为 volume（权限问题、ABI 不匹配、pip 元数据问题）
- ❌ 不推荐 `docker commit`（黑盒不可复现）
- ✅ 推荐：固化进镜像（但要配合问题 1 的分层优化，不能全塞一个 RUN）
- 备选：接受 AstrBot 启动时自动装插件依赖（多花 2-3 分钟启动时间）

---

### 问题 3：AstrBot 配置改完重启回滚

**现象**：用 OpenAPI `PUT /api/v1/system-config` 把 `web_search` 从 true 改成 false，接口返回成功，功能也生效了。但容器重启后 `cmd_config.json` 又变回 true（文件 mtime 变成启动时刻）。

**初步分析**：
- API 改的配置可能只存在内存，没正确持久化
- 或者 AstrBot v4.28 有 config-profile 系统，配置权威来源在数据库而不是 json 文件
- 我 PUT 的 payload 是 GET 拿到的完整 config 对象，但套一层 `{"config": ...}` 会报 `agent_runner must be an object`

**豆包给的初步方案**（待 DeepSeek 审查）：
- 最可靠：停容器后直接改宿主机挂载的 `cmd_config.json`
- 如果还回滚，说明配置在 SQLite 数据库里，直接改数据库的 preferences 表

---

### 问题 4：livingmemory 插件缺 Embedding Provider

**现象**：长期记忆插件每 30 秒报一次超时，日志显示"等待 Provider 就绪（未就绪: Embedding Provider）"。

**根因**：
- 插件的 `embedding_provider_id` 为空，用默认
- AstrBot 里一个 embedding provider 都没有
- 用的第三方 OpenAI 兼容中转站只有 1 个 LLM 模型，没有 embedding
- 本机跑不了本地 embedding（onnxruntime 需要 SSE4.1）

**豆包给的初步方案**（待 DeepSeek 审查）：
- 最省事：直接禁用这个插件（在数据库 inactivated_plugins 里加上）
- 如果想要长期记忆：用硅基流动 SiliconFlow 的免费 embedding 模型（`BAAI/bge-large-zh-v1.5`），配成 openai_embedding 类型
- 或者阿里云百炼 DashScope 的 text-embedding-v3

---

### 问题 5：插件被自动 inactivated

**现象**：disaster_warning 插件本来好好的，突然日志显示"Plugin is disabled"。

**数据库里查到**：`preferences` 表有 `inactivated_plugins = ["data.plugins.astrbot_plugin_disaster_warning.main"]`

**豆包给的初步方案**（待 DeepSeek 审查）：
- 停容器后直接改 SQLite：`UPDATE preferences SET value='{"val":[]}' WHERE key='inactivated_plugins'`
- 必须停容器再改，因为 AstrBot 启动时会把这份列表读进内存，运行时改数据库会被内存缓存覆盖回去

---

### 问题 6：中转站偶发 503

**现象**：日志里 21 次 `No available channel for model deepseek-v4.1-flash under group free`。同一个 key 直连测试 5 次全成功。

**初步分析**：免费分组容量被占满，不是 key 的问题。

**豆包给的初步方案**（待 DeepSeek 审查）：
- 本地能做的有限，这是中转站侧的负载均衡问题
- 在 AstrBot provider 配置里把重试次数从 5 调到 8-10
- 配一个备用模型，主模型 503 时自动切

---

### 问题 7：音乐卡片需要付费 key

**现象**：音乐插件默认首选 `ark_card` 模式，调 `apii.xianyuw.cn` 返回 401，因为 `ark_key` 是空的。

**豆包给的初步方案**（待 DeepSeek 审查）：
- ark_key 是仙娱音乐的付费接口，需要去他们网站购买
- 免费替代：把 `send_modes` 优先级改成 `['record_link', 'file_link', 'text']`，发语音链接不需要 key

---

### 问题 8：⭐ 传递性依赖冲突 —— mijiaAPI 顶掉了 mcp

**现象**：装 `mijiaAPI==4.1.3` 时，pip 输出：
```
astrbot 4.28.2 requires mcp<2,>=1.8.0, but you have mcp 2.3.0
Uninstalling mcp-1.30.0 → Successfully installed mcp-2.3.0
```

**关键发现**：`pip check` 只能检查"已装包之间"的冲突，**查不出"某个插件依赖会触发升级、从而破坏另一个包"这种传递性冲突**。我是装完才在 pip 输出里看到的。

**豆包给的初步方案**（待 DeepSeek 审查）：
1. **预演式检测**：用 `pip install --dry-run --report /tmp/report.json` 看会动哪些包
2. **只装 mijiaAPI 不动 mcp**：`pip install --no-deps mijiaAPI==4.1.3`，手动补依赖
3. **往约束文件里加 mcp<2**：在派生镜像的 requirements.txt 里追加 `mcp>=1.8.0,<2`，让 AstrBot 自动装插件时也遵守
4. **安全降回 1.x**：`pip install "mcp>=1.8.0,<2" --force-reinstall --no-deps`

---

### 问题 9：Chromium 缺系统库，apt 装依赖被 OOM

**现象**：Playwright Chromium 下载成功，但启动时报缺 8 个共享库。`playwright install --with-deps` 两次都被 OOM kill（退出码 137）。

**缺的库**：
```
libnss3.so  libnspr4.so  libatk-1.0.so.0  libatk-bridge-2.0.so.0
libatspi.so.0  libXcomposite.so.1  libXdamage.so.1  libnssutil3.so
```

**豆包给的初步方案**（待 DeepSeek 审查）：
- 最小 apt 包列表（14 个包），用 `--no-install-recommends`
- 构建前停掉其他容器腾内存
- 如果还 OOM，临时加 2G swap 文件

---

## 四、交付文件改动说明

我（豆包）给了用户 4 个文件，放在 `~/qqbot/` 下。以下是每个文件的具体改动和设计思路。

### 4.1 Dockerfile.astrbot（分层优化版）

**原来的写法**（所有东西塞一个 RUN）：
```dockerfile
FROM astrbot:latest
RUN pip install 30多个包 && apt-get install libportaudio2 && playwright install chromium
```

**现在的写法**（分 4 层，按变化频率从低到高）：

```dockerfile
# syntax=docker/dockerfile:1.4
FROM astrbot:latest

# 第 1 层：系统依赖（几乎不变）
# 包含 Chromium 最小运行库 + 音频库 + 中文字体
# 全部用 --no-install-recommends 避免 OOM
RUN apt-get update && apt-get install -y --no-install-recommends \
    libnss3 libnspr4 libatk1.0-0 libatk-bridge2.0-0 \
    libatspi2.0-0 libxcomposite1 libxdamage1 libxkbcommon0 \
    libglib2.0-0 libpango-1.0-0 libcairo2 libcups2 libdrm2 \
    libasound2 libportaudio2 fonts-noto-cjk fonts-noto-color-emoji \
    && rm -rf /var/lib/apt/lists/*

# 第 2 层：pip 包清单（改包列表才重建这层）
COPY pip-packages.txt /tmp/pip-packages.txt
# 用 BuildKit cache mount，pip 缓存跨构建复用
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install --no-cache-dir -i https://pypi.tuna.tsinghua.edu.cn/simple \
    "numpy==1.26.4" "mcp>=1.8.0,<2" "chardet~=5.1.0" \
    -r /tmp/pip-packages.txt

# 第 3 层：Playwright Chromium（下载一次就缓存）
ENV PLAYWRIGHT_DOWNLOAD_HOST=https://cdn.npmmirror.com/binaries/playwright
RUN --mount=type=cache,target=/root/.cache/ms-playwright \
    playwright install chromium

# 第 4 层：配置补丁（最常变，放最下面）
RUN sed -i 's/"web_search": true/"web_search": false/g' /AstrBot/cmd_config.json || true
```

**设计思路**：
- **层缓存原理**：Docker 按层从下往上构建，任何一层变了，它上面的所有层都要重建。所以把"不常变的"放下面，"常变的"放上面。
- **BuildKit cache mount**：`--mount=type=cache` 让 pip 缓存和 Playwright 浏览器二进制存在一个独立的缓存目录里，即使这层失效了，缓存还在，不用重新下载。
- **syntax=docker/dockerfile:1.4**：启用 BuildKit 高级特性（cache mount），sysVinit 不影响，BuildKit 是 dockerd 内置的。

**解决的问题**：问题 1（构建慢）、问题 2（pip 包持久化）、问题 8（mcp 版本钉死）、问题 9（Chromium 依赖）

---

### 4.2 pip-packages.txt

**作用**：把 pip 包列表从 Dockerfile 的 RUN 里抽出来，单独成一个文件。

**为什么这么做**：
- 原来所有包写在 RUN 指令里，改任何一个包都要改 Dockerfile
- 现在改包列表只需要改 `pip-packages.txt` 这个文件，Dockerfile 本身不动
- 配合 `COPY pip-packages.txt /tmp/pip-packages.txt` 这层，只有文件内容变了才重建第 2 层，前面的系统依赖层完全用缓存

**注意**：mijiaAPI 没有直接写在这个文件里，因为它会拉 mcp>=2。装的时候要用 `pip install --no-deps mijiaAPI==4.1.3` 手动装，避免顶掉 mcp。

---

### 4.3 docker-compose.yml

**主要改动**：
- 增加了 `build:` 配置，让 astrbot 服务从 Dockerfile 构建
- 插件目录 `./data/astrbot/plugins` 单独挂载出来（改插件不用重新构建镜像）
- 其他两个服务（napcat、searxng）保持不变

---

### 4.4 fix-now.sh（一键修复脚本）

**做的事情**：
1. 停所有容器
2. 改 SQLite 数据库：清空 `inactivated_plugins`，删掉 `web_search` 相关的覆盖配置
3. 改 `cmd_config.json`：把 web_search 设为 false，把 PyPI 源改成清华
4. 修 mcp 版本（临时启动容器跑 pip 降级）
5. 交互式问你要不要构建新镜像
6. 启动所有容器

**解决的问题**：问题 3（配置回滚）、问题 5（插件被禁用）、问题 8（mcp 降级）

---

## 五、请 DeepSeek 重点审查的点

1. **Dockerfile 分层方案有没有更好的写法？** 比如用多阶段构建、或者干脆不用派生镜像用 volume 挂载 site-packages？
2. **BuildKit cache mount 在 3.8G 内存下会不会有反效果？** cache mount 本身占不占内存？
3. **AstrBot v4.28 的 config-profile 系统**，我搞不清配置权威来源到底在 json 文件还是数据库。直接改数据库的 preferences 表会不会有副作用？
4. **`pip install --no-deps mijiaAPI` 手动补依赖**这条路靠谱吗？mijiaAPI 到底依赖 mcp 的哪些功能？有没有可能它根本不需要 mcp（只是 setup.py 写错了）？
5. **Chromium 最小依赖列表**有没有遗漏？我列了 14 个包，playwright 官方的 `--with-deps` 会装多少个？
6. **livingmemory 插件**有没有办法只开 BM25 检索、不要求 embedding provider？我翻了它的配置有 recall_engine 选项，但不确定怎么设。

---

以上就是完整的技术复盘。请你基于这些上下文，指出我方案中的错误、遗漏，或者给出更优解。
