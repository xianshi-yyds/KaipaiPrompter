#!/bin/zsh
set -e

cd "$(dirname "$0")"

if [ -z "$1" ]; then
  echo "用法: ./push_to_github.sh <你的GitHub空仓库地址>"
  echo "示例: ./push_to_github.sh https://github.com/你的用户名/KaipaiPrompter.git"
  exit 1
fi

REMOTE_URL="$1"

if [ ! -d ".git" ]; then
  git init -b main
fi

git add .
git commit -m "feat: Kaipai-style iOS beauty camera + AI voice-following floating teleprompter" || true
git branch -M main

if git remote | grep -q "^origin$"; then
  git remote set-url origin "$REMOTE_URL"
else
  git remote add origin "$REMOTE_URL"
fi

echo "正在推送到 GitHub 并触发云端自动打包 .ipa ..."
git push -u origin main

echo ""
echo "✅ 推送成功！请打开你的 GitHub 仓库页面："
echo "1. 点击顶部 'Actions' 标签页，等待约 1~2 分钟构建变绿；"
echo "2. 构建完成后，直接进入仓库右侧 'Releases' 下载 KaipaiPrompter-unsigned.ipa 到手机，用【全能签】签名安装即可！"
