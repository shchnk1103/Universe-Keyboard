#!/usr/bin/env python3
"""KOS-REVIEW-FOCUS-HEADER-TOLERANCE-001: shared review-focus parser.

 kos_handoff.py（解析侧）和 kos-pkg-lint.py（校验侧）各自手抄了一份只认
中文「**复核重点**」的正则。包标题写成英文或中英混排时，handoff 报
「packet has no 复核重点 section」直通质检被阻断，lint 的 E10 也报错打回。

本模块抽出唯一权威解析函数，两侧共用，消除 drift。

## 标题容错口径

支持的标题写法（粗体包裹 + 冒号结尾 + 换行后紧跟缩进列表）：
  - **复核重点**：/ **复核重点**:       （中文，全/半角冒号）
  - **Review Focus**：/ **Review Focus**: （英文，大小写不敏感）
  - **复核重点 / Review Focus**：        （中英混排）

不支持的写法（fail-closed 边界）：
  - 无粗体标记的裸标题（如 `复核重点：`）—— 粗体是小节标题形态的一部分
  - 不缩进的列表 —— 缩进是格式契约，不放宽
  - 正文里顺带提到「复核重点」的句子 —— 不是小节标题形态
  - 完全没有该小节
  - 空标题后接缩进列表 —— 不得产出空正文
  - 无冒号的标题 —— 冒号是标题→正文的分隔符
"""
from __future__ import annotations

import re

# 标题部分：粗体包裹 + 含「复核重点」或「Review Focus」（大小写不敏感）
# + 可选中英混排 + 全/半角冒号 + 可选空格
# 正文部分：缩进列表（≥2 空格开头，至少一行）
_REVIEW_FOCUS_RE = re.compile(
    r"\*\*"                   # 粗体开始
    r"[^*]*?"                  # 标题内容（非贪婪，允许中英混排）
    r"(?:复核重点|Review Focus)" # 必须含关键词之一（大小写不敏感由 flag 保证）
    r"[^*]*?"                  # 标题后续内容（如 " / Review Focus"）
    r"\*\*"                   # 粗体结束
    r"\s*"                     # 粗体与冒号之间可选空格
    r"[：:]"                   # 全角或半角冒号
    r"\s*\n"                   # 冒号后换行
    # 正文：缩进列表（≥2 空白开头，至少一行）。
    # 用 \s{2,} 而非 [ \t]{2,}：\s 含 \n，列表项之间的空行才算作缩进，
    # 否则重复在空行处提前停止、静默丢掉后续列表项（REV2 B1）。与父提交逐字节一致。
    r"((?:\s{2,}.*\n?)+)",
    re.IGNORECASE,
)

# 关键词检测：包文本里是否提到「复核重点」或「Review Focus」
_KEYWORD_RE = re.compile(r"复核重点|Review Focus", re.IGNORECASE)


def parse_review_focus(packet_text: str) -> str | None:
    """解析包文本中的「复核重点」/「Review Focus」小节。

    匹配成功返回小节正文（已 rstrip 换行），失败返回 None。
    两侧（handoff 解析 / lint 校验）共用此函数，保证口径一致。
    """
    m = _REVIEW_FOCUS_RE.search(packet_text)
    if not m:
        return None
    body = m.group(1).rstrip("\n")
    # 空正文不算（空标题后接缩进空行的边界情况）
    if not body.strip():
        return None
    return body


def _contains_review_focus_keyword(text: str) -> bool:
    """检测文本中是否包含「复核重点」或「Review Focus」关键词。

    供 kos-pkg-lint.py 的 E10 校验使用：只有在关键词存在但解析失败时
    才报 E10，避免对完全没有该小节的包误报。
    """
    return bool(_KEYWORD_RE.search(text))
