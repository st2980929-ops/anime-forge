#!/bin/bash
set -e
cd "$(dirname "$0")"

G='\033[0;32m'; B='\033[0;34m'; N='\033[0m'

if [[ ! -d backend/venv ]] || [[ ! -d frontend/node_modules ]]; then
    echo "❌ 尚未安装，请先运行: bash install.sh"
    exit 1
fi

# 杀旧进程
lsof -ti:8765 2>/dev/null | xargs kill -9 2>/dev/null || true
lsof -ti:3000 2>/dev/null | xargs kill -9 2>/dev/null || true

printf "${B}▶ 启动后端...${N}\n"
cd backend && source venv/bin/activate
nohup python main.py > ../backend.log 2>&1 &
BACKEND_PID=$!
cd ..

sleep 3

printf "${B}▶ 启动前端...${N}\n"
cd frontend
nohup pnpm dev > ../frontend.log 2>&1 &
FRONTEND_PID=$!
cd ..

printf "${B}▶ 等待服务就绪...${N}\n"
for i in {1..30}; do
    if curl -s http://localhost:3000 > /dev/null 2>&1; then break; fi
    sleep 1
done

printf "${G}\n✅ 启动成功！\n${N}"
echo "  前端: http://localhost:3000"
echo "  后端: http://127.0.0.1:8765"
echo ""
echo "  ⚠️  请勿关闭此窗口 (Ctrl+C 停止)"
echo ""
open http://localhost:3000

trap 'echo ""; echo "正在停止服务..."; kill $BACKEND_PID $FRONTEND_PID 2>/dev/null; lsof -ti:8765,3000 | xargs kill -9 2>/dev/null; echo "已停止 ✓"; sleep 1; exit 0' INT
wait
