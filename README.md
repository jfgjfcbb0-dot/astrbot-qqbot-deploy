# AstrBot QQ 机器人部署套件

用 Docker 部署一个 AstrBot + NapCat + SearXNG 的 QQ 聊天机器人的模板配置与复盘文档。

## 目录

- `docker-compose.yml`：三服务编排（napcat 协议端、astrbot 主程序、searxng 联网搜索）
- `Dockerfile.astrbot`：自建派生镜像（兼容老旧 CPU、预装依赖）
- `fix-now.sh`：部署后修复脚本
- `pip-packages.txt`：Python 依赖清单
- `QQ机器人部署技术复盘.md`：踩坑记录（SSE4.1 SIGILL、容器可写层依赖丢失、插件停用表、音乐插件降级等）
- `给DeepSeek的提示词.md`：部署时的问题梳理记录

## 部署

```bash
# 先设置环境变量，不要写进 compose
export WEBUI_TOKEN=你的webui口令
docker compose up -d --force-recreate
```

## 注意

- 凭证（OneBot token、WebUI 密码、API Key、JWT 密钥、QQ 号）一律从环境变量或本机私有配置读取，**不入库**。
- 镜像源、插件清单、硬件兼容项按自己的环境调整。
- `qqbot-astrbot:numpy-sse2` 是为老旧 CPU 构建的派生镜像，新机器可直接用官方镜像。
