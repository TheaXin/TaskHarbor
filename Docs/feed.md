# 连接自己的任务系统

桌面应用只读取快照，不调用任务执行器。默认数据文件为 `~/Library/Application Support/TaskHarbor/monitor/feed.json`。如已有采集器，在 `~/Library/Application Support/TaskHarbor/source.txt` 写一行包含 feed.json 的目录绝对路径，重开应用后生效。只连接自己信任的本地目录。每个目录只允许一个写入者。

## 记录格式

每份文件都是完整快照。下面仅展示字段和示例值。接入时请把 updatedAt 换成本次实际采集的 Unix 秒数，把 scheduledAt 换成原任务的计划时间。

```json
{
  "version": 1,
  "updatedAt": 1778234400,
  "monitored": 2,
  "issues": [],
  "events": [
    {
      "id": "example-export-001",
      "source": "Mac",
      "title": "示例导出",
      "scheduledAt": 1778230800,
      "severity": "failure",
      "reason": "文件未生成",
      "action": "检查导出目录和日志"
    }
  ]
}
```

- id 使用稳定且不含私密信息的字符串。同一事件重复出现时保持一致，下一次独立失败用新的 id。避免使用令牌、原始会话标识和完整路径。
- severity 为 failure 或 pending，分别表示确认失败或仍需核对。所有事件文字字段均需非空。待核对项从后续快照中消失时，收件箱会移除它。相同 id 从待核对升级到确认失败时，已处理决定会重置。已确认的失败即使从来源消失也会保留。
- issues 写入简明可展示的来源故障说明。读取受阻时请保留该来源仍待核对的项目。桌面端会展示第一条问题。文件超过 25 分钟没有更新也会显示提醒，请定期更新时间，即使没有事件。
- 每次先在同目录写入权限为 0600 的临时文件，再原子替换 feed.json。保留旧的有效文件直到新文件写完。目录建议为 0700。不要把用户原始回复、错误堆栈、路径或账户凭据放入任何显示字段。

## 即将开始与可选来源

兼容没有 upcoming 数组的旧文件。数组元素包括 source、title 和 scheduledAt（计划时间，Unix 秒），弹性时段可设 approximate 为 true。正常界面按时间显示，已到达的时间从未来安排中移除。随附采集器优先使用 Codex 的名义计划时间，实际派发可能略有偏差。只收录每项任务下一次执行时间，优先取最近十二项，保留边界处的全部同刻任务。用户可滚动查看，同名任务不合并。

启用可选 ChatGPT 同步时，feed.json 的 chatgpt 对象包含 mode、active、checkedAt。mode 为 live 或 offline。checkedAt 是最近成功读取的 Unix 秒数。离线时不沿用云端旧日程推测新的失败，已确认的异常仍保留。本地任务独立显示。计划时间统一转换成本机时间。

可选连接使用 [Codex App Server](https://developers.openai.com/codex/app-server/) 的本机 Unix 套接字和现有授权，通过临时上下文只读查询任务及最近至多 25 条运行状态。依赖当前版本提供的工具和字段。连接中返回的任务提示词、运行正文、链接、用户和对话标识不写入组件文件。任务标题以及散列后的事件标识留在本机。连接超时后显示待同步，下一轮再查，不发起任何任务重试。

输入基于实际可见的排程及有限的回执历史。仅对之前看到的固定时间推断缺少回执，无法保证检测在两次同步间创建又移除的任务。对已结束但回执未到的任务最多继续核对七天，不将它们计为活动任务。官方入口见 [ChatGPT 定时任务](https://help.openai.com/en/articles/10291617-scheduled-tasks-in-chatgpt)。

## 随附采集器

`monitor/watch.py` 使用 Python 标准库，只读打开本机的 Codex SQLite 文件。比对任务 id、定时触发标记和计划时间，避免把同一对话的普通回复认成定时任务结果。心跳的本地记录匹配允许提前 15 分钟。已确认失败会先落入快照，之后才调用 macOS 通知，同一运行的提示会去重。新到的成功回执可以消除待核对记录，已确认失败仍需手动处理。

脚本以自身所在目录为状态目录。请只在独立运行目录内执行实际采集。--refresh 生成一份新快照，不发送通知、不推进采集状态。--tick 会保存状态和发送通知。--audit 按当前规则回看一周并在终端打印任务名，不可用于推断历史排程是否生效。

可选的 settings.json 支持 status_only 字符串数组，按本地任务 id 跳过最终回复正文分类。failure_phrases 为自定义失败短语列表。hints 是任务名称片段到手动处理建议的映射。若同目录有 settings.required 文件，程序会强制验证本地双日检配置和上述两个非空数组，缺失则停止读回执并报告问题。

兼容的双日检来源需要额外设置 daily_dir 绝对路径和 daily_since 起始日期（YYYY-MM-DD）。目录内 desktop.json 对应 08:00，disk.json 对应 14:00，同名 .jsonl 可提供每天的历史记录。每条记录包含 last 日期字符串和 status（ok、partial、error、started 或 cutover）。notice 为 submitted 时，原程序已经提交过提醒，桌面仍会保留失败，采集器不再重复提交。

## 排查

1. 使用组件菜单打开记录目录，检查 feed.json 的更新时间与 issues。时间是本机的 Unix 秒数。
2. 确认采集器所用的 Python 仍然存在，检查启动项和 monitor.stderr。随附安装器使用 local.taskharbor.collector。外部数据源使用自己的管理方式。
3. 若收件箱损坏，退出应用并先保留原文件。修复后重新打开，应用不会自行覆盖损坏的记录。
4. 系统通知受系统设置影响。即使关闭了通知，采集器只要能继续运行，事件仍会进入桌面收件箱。登录启动界面与定时采集彼此独立。
