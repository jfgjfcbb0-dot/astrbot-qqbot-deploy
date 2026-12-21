# AstrBot QQ 机器人部署套件

用 Docker Compose 部署一个 QQ 聊天机器人：**NapCat**（登录 QQ 并把消息转成 OneBot 接口的协议端）+ **AstrBot**（机器人主程序，接大模型和插件）+ **SearXNG**（给机器人联网搜索用的自建搜索引擎）。

## 目录

- `docker-compose.yml`：三个服务的编排
- `Dockerfile.astrbot`：AstrBot 派生镜像（兼容不支持 SSE4.1 的老 CPU，并预装依赖）
- `.env.example`：环境变量模板
- `fix-now.sh`：容器部署后的修复脚本（处理插件停用、配置回滚、mcp 依赖版本等）
- `pip-packages.txt`：Python 依赖清单
- `QQ机器人部署技术复盘.md`：踩坑记录（老 CPU 非法指令、配置回滚、插件依赖冲突等）
- `给DeepSeek的提示词.md`：当时排查问题的提示词记录（保留作参考，不是部署必需）

## 第一步：填环境变量（只填两个）

```bash
cp .env.example .env
# 编辑 .env，把下面两个换成你的
```

| 变量 | 填什么 | 不要填什么 |
|---|---|---|
| `QQ_ACCOUNT` | 机器人用的 QQ 号，纯数字，例如 `123456789` | 不要填 QQ 密码 |
| `WEBUI_TOKEN` | 你自定义的一串随机口令，用来登录 NapCat WebUI | 不要填 QQ 密码；不要用空值 |

> `.env` 已在 `.gitignore` 中，不会被提交；不要把真实值贴到 README 或聊天记录。

## 第二步：启动

```bash
docker compose up -d --build
docker compose ps
docker compose logs -f astrbot
```

- 首次构建 `astrbot` 会比较慢；新机器 CPU 支持 SSE4.1 的话，可以按需把 `Dockerfile.astrbot` 简化成官方镜像，老机器则保留 `qqbot-astrbot:numpy-sse2`。
- 默认端口：NapCat WebUI `6099`、AstrBot WebUI `6185`、SearXNG `8080`；如果 8080 被占用，先改 compose 的端口映射。

## 第三步：登录 QQ 并连接 AstrBot

1. 浏览器打开 `http://<服务器IP>:6099`（部分版本路径是 `/webui`），输入 `.env` 里的 `WEBUI_TOKEN` 登录 NapCat，然后用**手机 QQ 小号**扫码登录。
2. 浏览器打开 `http://<服务器IP>:6185` 进入 AstrBot WebUI，按首次启动提示设置管理员密码。
3. 在 AstrBot 中新增消息平台 `OneBot v11 / aiocqhttp`，启用反向 WebSocket；在 NapCat 的「网络配置」里新增一个反向 WebSocket 客户端：
   - 地址填 `ws://astrbot:6199/ws`（Docker 内部服务名；端口按 AstrBot 面板显示为准）
   - 两边如果都设置了 Token，必须完全一致
4. 确认 AstrBot 面板里 QQ 平台显示在线。

## 第四步：配置 OpenAI 兼容大模型

在 AstrBot WebUI 的「服务提供商 / 模型」中新建提供商，按界面字段填写（不同 AstrBot 版本字段名可能略有不同）：

| 界面字段 | 填什么 | 说明 |
|---|---|---|
| 提供商类型 | OpenAI / OpenAI 兼容 | 选择标准 OpenAI 协议 |
| Base URL / API 地址 | `https://你的站点/v1` | 中转站的 OpenAI 兼容地址；**不要带 `/chat/completions`**。如果界面示例只显示域名，按界面示例填写，通常会自动拼 `/v1` |
| API Key | 站点后台「令牌 / API Keys」生成的 `sk-...` | 不是网站登录密码；不要填到 QQ 账号栏 |
| Model / 模型 | 站点的完整模型 ID | 从站点模型列表或 `/v1/models` 复制，如 `deepseek-chat`、`gpt-4o-mini` |
| Embedding（可选） | 有需要长期记忆插件时再配 | 很多聊天中转站没有 embedding 模型；没有就留空，不要硬填 LLM 模型当 embedding |

- 如果开启 AstrBot 内置 `web_search` 会把请求发给 Tavily（没有 Tavily Key 会报错），确认使用 SearXNG 时可在配置里关闭内置 `web_search`；`fix-now.sh` 也会处理相关配置。
- 如果模型名或 Base URL 填错，AstrBot 日志通常会出现 401/403、model not found 或连接超时，按日志核对。

## 注意

- 凭证（OneBot token、WebUI 密码、API Key、JWT 密钥、QQ 号）一律从环境变量或本机私有配置读取，不入库。
- 镜像源、插件清单、硬件兼容项按自己的环境调整。
- `QQ机器人部署技术复盘.md` 里提到的 `https://your-relay.example.com/v1` 是示例占位，不是实际站点。
- 老 CPU 机器上不要直接升级 numpy 到 2.x（可能需要 SSE4.2）；使用本仓库的派生镜像或按复盘文档固定版本。
