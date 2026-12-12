# 可选 Codex 本地事件桥（尚未安装）

这是一条替代接入路径，用于官方支持本地 hooks 的 Codex 会话。它不依赖扫描对话文件、数据库或日志；只接收 Codex 主动发出的事件，记录事件名、会话/回合 ID 和接收时间。不会存储提示词、回答、工具参数、项目路径或 transcript_path，也不发送网络请求。

**构建/运行设计岛不会安装或启用此 hook，现有 Codex 设置没有被修改。**

## 使用前

1. 核对当前会话是否支持本地 hooks。官方文档说明，本地 Codex/本地 Work 支持；云端编排（尤其个人空间）不一定运行本地 hooks。因此不能声称所有桌面聊天都可观察。
2. 阅读 `report_event.py` 源码及生成的配置。
3. 在 Codex 的 Hooks 审查界面确认脚本后再启用。安装时应合并而非覆盖已有配置。本项目不自动执行该步骤。

在源码的 `DesignerWorkbench/Integrations/codex-hooks/` 目录中生成建议配置（只打印，不改设置）：

```sh
/usr/bin/python3 generate_config.py --data-root /path/to/BoringNotch/.local-data
```

事件包括开始、用户提交、模型/工具活动、权限请求、停止和中断。`Stop` 只意味着回合到达停止钩子，**不意味着整个项目完成或其他 Stop hook 不会继续执行**。状态只能作为最后一次已观察事件；长时间没有事件时应显示不可确认。

回报脚本总是返回空 JSON，不阻止任务、不提供审批结果、不注入提示词。异常也不会输出原始输入。单条输入超过1MiB会被忽略。每个会话只保留一个最新事件快照；同一会话的并发回报通过本地文件锁串行写入，不会按每个回合不断生成新文件。锁文件也只保存在本工具的数据目录。接收时间只代表脚本实际收到事件的时间。

官方依据：https://learn.chatgpt.com/docs/hooks

本地测试：

```sh
/usr/bin/python3 -m unittest discover -s tests -v
```

需要恢复时，从你实际安装的位置移除这些 hook 配置即可；不要删除已有其他 hooks。现阶段没有安装，无需执行卸载。
