#!/bin/bash
# ============================================================
# QQ 机器人一键修复脚本
# 在 ~/qqbot/ 目录下执行: bash fix-now.sh
# ============================================================
set -e

cd "$(dirname "$0")"

echo "=========================================="
echo "  QQ 机器人修复脚本"
echo "=========================================="

# ---------- 1. 停容器 ----------
echo ""
echo "[1/6] 停止所有容器..."
docker compose stop astrbot napcat searxng 2>/dev/null || true

# ---------- 2. 修复数据库：插件启用 & 配置回滚 ----------
echo ""
echo "[2/6] 修复数据库..."

DB=data/astrbot/data_v4.db

# 2.1 清空 inactivated_plugins（恢复所有被自动禁用的插件）
if [ -f "$DB" ]; then
    echo "  - 恢复被禁用的插件..."
    sqlite3 "$DB" "UPDATE preferences SET value='{\"val\":[]}' WHERE key='inactivated_plugins';" 2>/dev/null || \
    sqlite3 "$DB" "INSERT OR IGNORE INTO preferences (key, value) VALUES ('inactivated_plugins', '{\"val\":[]}');" 2>/dev/null || true

    echo "  - 删除 web_search 相关的覆盖配置（让文件配置生效）..."
    sqlite3 "$DB" "DELETE FROM preferences WHERE key LIKE '%web_search%';" 2>/dev/null || true
else
    echo "  ! 数据库不存在: $DB，跳过"
fi

# ---------- 3. 修复 cmd_config.json ----------
echo ""
echo "[3/6] 修复配置文件..."

CFG=data/astrbot/cmd_config.json
if [ -f "$CFG" ]; then
    # 备份
    cp "$CFG" "${CFG}.bak.$(date +%Y%m%d_%H%M%S)"

    # 关掉 tavily web_search
    sed -i 's/"web_search": true/"web_search": false/g' "$CFG"

    # 确认 PyPI 源是清华
    if grep -q "mirrors.aliyun.com" "$CFG"; then
        sed -i 's|https://mirrors.aliyun.com/pypi/simple/|https://pypi.tuna.tsinghua.edu.cn/simple|g' "$CFG"
    fi

    echo "  - 配置已修复（web_search=false, pypi=tsinghua）"
else
    echo "  ! 配置文件不存在: $CFG，跳过"
fi

# ---------- 4. 修复 mcp 版本（临时启动容器装一下就退出）----------
echo ""
echo "[4/6] 修复 mcp 依赖冲突..."

# 用一次性容器跑 pip 降级
docker compose run --rm --entrypoint pip astrbot \
    install "mcp>=1.8.0,<2" "chardet~=5.1.0" \
    -i https://pypi.tuna.tsinghua.edu.cn/simple 2>/dev/null || \
echo "  ! mcp 修复需要镜像构建完成后再跑，先跳过"

# ---------- 5. 构建新镜像（第一次需要，之后增量构建很快）----------
echo ""
echo "[5/6] 构建派生镜像（第一次可能需要几分钟，之后改包只重建第2层）..."
echo "  提示: 构建前可以先停掉其他容器腾内存"
read -p "  现在开始构建吗? (y/N) " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    export DOCKER_BUILDKIT=1
    docker compose build --progress=plain astrbot
fi

# ---------- 6. 启动 ----------
echo ""
echo "[6/6] 启动所有容器..."
docker compose up -d

echo ""
echo "=========================================="
echo "  完成！查看日志:"
echo "  docker compose logs -f astrbot"
echo "=========================================="
