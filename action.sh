#!/system/bin/sh
MODDIR="${0%/*}"
TOOLBOX="$MODDIR/scripts/toolbox.sh"
CONF_FILE="/data/adb/universal_toolbox/config.conf"
ACTION_MODE="lock"
[ -f "$CONF_FILE" ] && . "$CONF_FILE"
: "${ACTION_MODE:=lock}"

echo "============================================"
echo "  ⚡ 全机型通用极客工具箱 v2.0.0 · 快捷操作"
echo "============================================"
case "$ACTION_MODE" in
  ram_boost)
    echo "🚀 模式：一键整理物理运存"
    sh "$TOOLBOX" ram_boost ;;
  toggle_override)
    echo "🔋 模式：切换临时充满（物理拔线自动复位）"
    sh "$TOOLBOX" toggle_override ;;
  *)
    echo "🔒 快捷按钮已锁定（防误触关闭充电上限）"
    echo "💡 可在 WebUI 中改为「一键清运存」或「临时充满」。" ;;
esac
echo "--------------------------------------------"
sh "$TOOLBOX" summary
echo "============================================"
