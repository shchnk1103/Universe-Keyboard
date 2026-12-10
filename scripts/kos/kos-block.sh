#!/bin/bash
# kos-block.sh —— 生成"参数文件 + 派发块"，哈希一律由本脚本实测，不手抄。
# 派发块固定七行 = 五行正文（对齐 kos_handoff.format_dispatch_block 的正文骨架）
#              + 两行领牌/交牌尾注（badge 页脚，由渲染器自动追加，不可手删）：
#   任务：<task-id>
#   角色：<部门>
#   包路径：<pkg 绝对路径>
#   SHA-256：<对 pkg 实测的 sha256>
#   授权，直接执行
#   领取：本人原子领岗——…（实名领取，禁止代领）
#   终态报告落盘后立即本人交牌：…（先交牌再转 Quality/下一步）
# 任务 ID 来自 --task-id；未传时从包路径推导（形如 .../Universe-Keyboard/<TASK-ID>/...），
# 推导失败即报错退出，绝不写占位符。角色用部门名（--role 传入，或取 who 括号内容去掉实名）。
# 发送请用 --print 打印块文件全文，不要手抄：手抄容易漏掉两行尾注。
# 用法：
#   kos-block.sh <名字（角色）> <步骤说明> <包路径> <参数文件路径> <块文件路径> [--print] [--next "<下一步首行>"] [键=值 ...]
# 键名以 _path 结尾的值按文件路径处理：参数文件里写成  键: 路径（SHA-256 实测）；其余键原样写成  键: 值。
# 例：kos-block.sh "Quinn（Quality·原独立质量会话）" "A3 质量复核 M2" /…/Universe-Keyboard/TASK-X/task-package-quality.md /…/params-q1.txt /…/next-block-q1.txt \
#       --task-id TASK-X --task-dir /…/Universe-Keyboard/TASK-X --next "下一步：贴给 Quinn（Quality·原独立质量会话）" executor_report_path=/…/executor-report-impl.md commit=3513… N=1 K=1
#   （派发形态必须带 --task-dir，否则 fail-closed 退出 2；上面这条是可照抄的合规形态。）
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
who="$1"; step="$2"; pkg="$3"; params="$4"; block="$5"; shift 5
next=""; kv=(); print_only=0
task_dir=""; task_id=""; active_step=""; role=""; auth_path=""; expect_rev="0"; claim_id=""; updated_by=""
queue_id=""; queue_why=""; session=""
resources=()
while [ $# -gt 0 ]; do
  case "$1" in
    --print) print_only=1; shift;;
    --next) next="$2"; shift 2;;
    --queue-id) queue_id="$2"; shift 2;;
    --queue-why) queue_why="$2"; shift 2;;
    --resource) resources+=("$2"); shift 2;;
    --session) session="$2"; shift 2;;
    --task-dir) task_dir="$2"; shift 2;;
    --task-id) task_id="$2"; shift 2;;
    --active-step) active_step="$2"; shift 2;;
    --role) role="$2"; shift 2;;
    --auth-path) auth_path="$2"; shift 2;;
    --expect-rev) expect_rev="$2"; shift 2;;
    --claim-id) claim_id="$2"; shift 2;;
    --updated-by) updated_by="$2"; shift 2;;
    *) kv+=("$1"); shift;;
  esac
done
# KOS-TASK-STATE-VIEW-001：派发形态（传了 --task-id / --active-step / --auth-path 任一）
# 必须显式给 --task-dir，否则下面那段 O41 更新会被静默跳过——这正是 274 份 CURRENT 里
# 192 份停在 READY 的原因之一。fail-closed：宁可不生成块，也不发一个不登记 CURRENT 的派发块。
# 不带任何派发参数的纯块生成（老用法）不受影响。
if [ -z "$task_dir" ] && { [ -n "$task_id" ] || [ -n "$active_step" ] || [ -n "$auth_path" ]; }; then
  echo "STOPPED: dispatch requires --task-dir (<任务目录>)；否则 CURRENT 不会被写" >&2
  exit 2
fi
if [ -z "${KOS_BLOCK_FORCE:-}" ]; then
  for f in "$params" "$block"; do [ ! -e "$f" ] || { echo "输出文件已存在，拒绝覆盖（冻结输入可能同名）：${f}；换名，或明知故犯时设 KOS_BLOCK_FORCE=1" >&2; exit 3; }; done
fi
if [ -n "$task_dir" ] && [ -n "$auth_path" ] && [ ! -f "$auth_path" ]; then
  echo "授权文件不存在，禁止越权生成下一站入口：$auth_path" >&2
  exit 2
fi
if [ -z "$queue_id" ] && [ "${KOS_Q_GATE:-}" = "1" ] && [ -n "$task_id" ]; then
  queue_id="$task_id"
fi
if [ -n "$queue_id" ]; then
  gate_args=(gate "$queue_id")
  [ -n "$queue_why" ] && gate_args+=(--why "$queue_why")
  python3 -I -B "${SCRIPT_DIR}/kos-q.py" "${gate_args[@]}"
fi
if [ "${#resources[@]}" -gt 0 ]; then
  [ -f "$pkg" ] || { echo "包文件不存在：$pkg" >&2; exit 2; }
  for p in "${kv[@]+"${kv[@]}"}"; do
    k="${p%%=*}"; v="${p#*=}"
    case "$k" in
      *_path) [ -z "$v" ] || [ -f "$v" ] || { echo "文件不存在：$k=$v" >&2; exit 2; };;
    esac
  done
  if [ -z "$task_id" ]; then
    echo "传入 --resource 时必须提供 --task-id" >&2
    exit 2
  fi
  if [ -n "$session" ]; then
    session_val="$session"
  elif [ -n "$role" ]; then
    session_val="$role"
  else
    session_val="block"
  fi
  python3 -I -B "${SCRIPT_DIR}/kos-lock.py" acquire --task "$task_id" --session "$session_val" "${resources[@]+"${resources[@]}"}"
fi
h() { shasum -a 256 "$1" | cut -d' ' -f1; }
[ -f "$pkg" ] || { echo "包文件不存在：$pkg" >&2; exit 2; }
# 任务 ID：--task-id 优先；未传则从包路径推导（形如 .../Universe-Keyboard/<TASK-ID>/...），
# 取 Universe-Keyboard 之后的第一个路径段；推导失败即报错退出，绝不写占位符。
# 放在写文件之前，失败时 params 与 block 都不落盘。
if [ -z "$task_id" ]; then
  _derived=""
  IFS='/' read -ra _segs <<< "$pkg"
  _hit=0
  for _seg in "${_segs[@]}"; do
    if [ "$_hit" -eq 1 ] && [ -n "$_seg" ]; then
      _derived="$_seg"; break
    fi
    [ "$_seg" = "Universe-Keyboard" ] && _hit=1
  done
  if [ -z "$_derived" ]; then
    echo "无法从包路径推导任务 ID（未找到 .../Universe-Keyboard/<TASK-ID>/... 段）：${pkg}；请显式传 --task-id" >&2
    exit 2
  fi
  task_id="$_derived"
fi
# 派发块正文固定五行：任务/角色/包路径/SHA-256/授权；共享渲染器随后自动追加
# 两行领牌/交牌尾注（见 kos_handoff.BADGE_FIRST_*_HINT）。--next 仅向后兼容保留，不再改写块首行。
# 角色：--role 优先；否则取 who 括号内容（部门），去掉括号外的实名部分；无括号时用 who 整体。
if [ -n "$role" ]; then
  _role="$role"
else
  _role=""
  case "$who" in
    *（*）*|*\(*\)*)
      # 取第一个左括号到对应右括号之间的内容，兼容全角（）与半角 ()
      _open="${who%%[（(]*}"; _rest="${who#"$_open"}"
      _open_char="${_rest:0:1}"; _rest="${_rest:1}"
      case "$_open_char" in
        （) _inner="${_rest%%）*}";;
        "(") _inner="${_rest%%)*}";;
        *) _inner="";;
      esac
      _role="$(echo "$_inner" | sed 's/[[:space:]]*$//')"
      ;;
  esac
  [ -z "$_role" ] && _role="$who"
fi
# KOS-ROLE-VOCAB-ONE-SOURCE-001 × KOS-DISPATCH-BLOCK-UNIFY-001：角色这一行是两边
# 政策的交点。块的角色行统一由共享渲染器（kos_handoff.format_dispatch_block）按
# ROSTER 部门池归一化；词表闸门（scripts/kos/kos_roles.py，唯一事实源）保证落进块里
# 的角色真的可领岗。所以顺序是「先渲染到变量 → 拿归一化后的角色过闸 → 再落盘」：
# 调用方传部门池全名会被归一到可领岗的角色；归一不了
# （渲染器 ValueError）或归一后仍无可领岗角色（闸门）都 exit 2，且失败时磁盘上
# 不会留下半张块。
block_text="$(python3 -I -B "${SCRIPT_DIR}/kos_dispatch_render.py" "$task_id" "$_role" "$pkg" "$(h "$pkg")")" || exit 2
_role="$(printf '%s\n' "$block_text" | sed -n '2{s/^角色：//;p;}')"
if ! python3 -I -B "${SCRIPT_DIR}/kos_roles.py" validate --allow-member "$_role" >/dev/null; then
  echo "（角色词表唯一源：scripts/kos/kos_roles.py；归一化后仍不可领岗：${_role}）" >&2
  exit 2
fi
printf '%s\n' "$block_text" > "$block"
{
  echo "参数文件（由 kos-block.sh 生成；SHA-256 均为生成时对文件实测）"
  echo "- package_path: ${pkg}（SHA-256 $(h "$pkg")）"
  for p in "${kv[@]+"${kv[@]}"}"; do
    k="${p%%=*}"; v="${p#*=}"
    case "$k" in
      *_path) [ -f "$v" ] || { echo "文件不存在：$k=$v" >&2; exit 2; }; echo "- $k: ${v}（SHA-256 $(h "$v")）";;
      *) echo "- $k: $v";;
    esac
  done
} > "$params"
if [ -n "$task_dir" ]; then
  [ -n "$task_id" ] && [ -n "$active_step" ] && [ -n "$role" ] && [ -n "$auth_path" ] && [ -n "$updated_by" ] || {
    echo "O41 CURRENT.json 更新缺少必要参数（--task-id/--active-step/--role/--auth-path/--updated-by）" >&2
    exit 2
  }
  claim_args=()
  [ -n "$claim_id" ] && claim_args+=(--claim-id "$claim_id")
  python3 -I -B "${SCRIPT_DIR}/kos_current.py" dispatch \
    --task-dir "$task_dir" \
    --task-id "$task_id" \
    --active-step "$active_step" \
    --role "$_role" \
    --package-path "$pkg" \
    --params-path "$params" \
    --authorization-path "$auth_path" \
    --updated-by "$updated_by" \
    --expect-rev "$expect_rev" \
    "${claim_args[@]+"${claim_args[@]}"}" >/dev/null
fi
if [ "$print_only" = "1" ]; then
  # 唯一的"可直接发送"出口：stdout 只有块文件全文（保留换行），
  # 写文件提示走 stderr，避免混进要粘贴的内容。
  cat "$block"
  echo "已写 $params 和 $block" >&2
else
  echo "已写 $params 和 $block"
fi
