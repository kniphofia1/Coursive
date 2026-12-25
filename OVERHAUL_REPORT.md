# Coursive 100× Overhaul 工程验收记录

## 1. Executive Summary

隔离分支 `perf/coursive-100x-overhaul` 从 `3ff33713c4ab17331cf8cf7133cfe4ef24141c28` 开始。运行中的同源基线版本为 0.2.1-beta.8.dev.3ff33713。本轮共 63 个本地提交，含本报告。第 3 节列出 51 组已处理的缺陷和失效路径。按根因归组，包含一个新升级工具在开发中发现的双重失败问题。并发症状、失败样例、改动文件数和复现次数不重复计为缺陷。

长会话首个 SSE 事件的本地耗时中位数下降约 90%，高频工具发现下降约 78%，同步差异计算由每轮 1,280 次分配降至 512 次。同步页在不同目录的复测中出现整进程 RSS 中位数增加 6.04%，固定同目录后未复现。第 4 节保留了各次测量。项目代号没有对应整机提速倍数。

**发布结论**　限离线预演。当前应用和正在执行的转写没有强制退出或被覆盖。未打开用户的真实资料库，未读取真实凭据，未推送、创建 PR、部署或调用计费服务。桌面模型凭据还存在 SDK 本地明文存储通道，风险未关闭。安装前还要验证所需设备的真实 UI 流程和可信凭据迁移策略。

本地路径为 `/Users/kniphofia/.codex/worktrees/coursive-100x-overhaul`。基线、命令、采样和恢复台账位于 `/tmp/coursive-100x-ledger`。完整性清单和可迁移的测量摘要随包提供，见 build/offline/evidence。候选源码提交为 `363999a9afbec6093bddd9ff2b078f6e0145d633`，Coursive.zip 的 SHA-256 为 `1acb764f720b5c42b2123c2d9f66be3755faee3ea7125bea1a59ba8b1ceab7f4`。报告提交只增加本文。

## 2. Baseline vs Final

生产范围按 Git 跟踪的 daemon 非测试 Go、agent/src 非测试 MJS、app/lib Dart 与 site/src 中的 TS、Astro、Svelte 等源码统计，包含生成的本地化文件。物理行按 splitlines 计。空 catch 指花括号内只有空白，注释或回退分支单列审阅。dynamic 按单词边界，setState 按调用文本计数。Go 统计显式空白赋值，包含多返回值，剔除 portable.go 正则字符类的一个误命中。它不能代表所有可能的漏检错误。

| 指标 | 基线 | 最终 |
|---|---|---|
| 生产物理行数 | 267422 | 269360 |
| Node 空 catch | 5 | 0 |
| Flutter 空 catch | 37 | 0 |
| Dart dynamic | 858 | 806 |
| Dart setState 调用文本 | 732 | 733 |
| Go 显式丢弃返回值 | 85 | 57 |
| ≥ 1,000 行文件 | 13 | 3 |
| > 1,000 行文件 | 12 | 3 |
| 严格 flutter analyze 的 error / warning / info | 0 / 0 / 0 | 0 / 0 / 0 |
| Go 顶层 Test 声明 | 876 | 944 |
| Agent Node 26 通过 | 325 | 359 |
| Flutter 通过 | 1327 | 1341 |
| 发布规则通过 | 5 | 5 |
| 离线升级独立用例 | 0 | 4 |
| 主矩阵测试规模，Go 声明 + Node + Flutter + 发布 | 2533 | 2649 |

Go 全量竞态测试通过 33 个有测试的包，另有 9 个包无测试文件。测试规模按源码声明计，不包含子测试展开，也不把条件跳过的测试都计作通过。Node 24 是同一套测试的跨版本复查。Flutter 首次严格分析已为零，在副本添加 avoid_print 正对照能检出 INFO。没有 223 条可归类的诊断。Flutter 既有英文缺译 2,711 条属于生成器提示。新增文案已补两种语言并执行 flutter gen-l10n。

基线 ≥ 1,000 行文件如下。最终仍超过阈值的是自动生成的翻译文件。

| 路径 | 原行数 | 现行数 |
|---|---|---|
| `agent/src/host.mjs` | 1135 | 971 |
| `app/lib/features/assistant/tasks_page.dart` | 1218 | 897 |
| `app/lib/features/courses/course_page.dart` | 1000 | 780 |
| `app/lib/features/library/canvas_folder_browser.dart` | 1131 | 991 |
| `app/lib/features/player/player_view.dart` | 1139 | 936 |
| `app/lib/features/settings/library_upgrade.dart` | 1140 | 998 |
| `app/lib/features/settings/models_page.dart` | 1172 | 948 |
| `app/lib/features/settings/provider_setup_page.dart` | 1009 | 946 |
| `app/lib/l10n/app_localizations.dart` | 20035 | 20041 |
| `app/lib/l10n/app_localizations_en.dart` | 11368 | 11372 |
| `app/lib/l10n/app_localizations_zh.dart` | 11172 | 11175 |
| `app/lib/widgets/toast.dart` | 1050 | 724 |
| `daemon/internal/server/server.go` | 1406 | 855 |

| 高频页面 | 原 setState | 现 setState |
|---|---|---|
| `study_drawer.dart` | 49 | 48 |
| `library_sync_page.dart` | 26 | 26 |
| `provider_setup_page.dart` | 24 | 24 |
| `tasks_page.dart` | 18 | 10 |

Node 另计入 agent/scripts 与 agent/ios 时，字面空 catch 由 6 降为 0。只有说明的 catch 由 7 变为 11，空 Promise 拒绝回调由 30 降到 19。保留项包括可选缓存、已交给调用方处理的失败、队列尾部和关闭清理，逐项索引见 node-catches.log。

完整排序见 base/metrics.json 和 final/metrics.json。异常分支也会更新 UI，调用文本数量不等于每次输入的重建次数。状态变化的影响见第 4 节。

## 3. 可复验问题和修复

定位基于候选源码。用最右列的包名和测试名定位相应测试，Go 例如在 daemon 下运行 go test -race -count=30 ./internal/dl -run TestCorruptCheckpointCannotPublishHoles。Agent 文件在 agent/src，Flutter 文件在 app/test。受影响并发路径以屏障、断管、信号、阻塞处理器、临时 DB 故障和跨进程竞争复现。

| 等级 | 候选定位 | 复现条件、根因与处理 | 回归入口 |
|---|---|---|---|
| P0 | `agent/src/models.mjs:377` | 读取模型配置失败可能回退到其他付费方式，修改域名可能沿用旧密钥。失败阻断，密钥绑定来源，发现请求拒绝重定向。 | model-config.test.mjs |
| P0 | `agent/src/plugins/host.mjs:81` | 损坏插件状态被当成空配置写回。未成功初始化时阻断写入。 | plugins.test.mjs |
| P0 | `agent/src/usage.mjs:91` | 断尾记录与新记录粘连，整理时丢失坏行或权限。保留异常输入，修复断尾，写入同步并保留私有模式。 | usage.test.mjs |
| P0 | `app/lib/features/settings/mineru_settings.dart:66` | 新令牌写入失败后仍可能探测旧凭据。写入失败即结束操作，保留重试入口。 | failed_mutations_test.dart 第 55 行 |
| P0 | `daemon/internal/bootstrap/config.go:15` | 启动用默认路径覆盖损坏配置，切库丢掉扩展字段。验证已有对象，原样保留未知字段，私有原子发布。 | `bootstrap · TestStartupPreservesConfiguration` |
| P0 | `daemon/internal/canvas/desk_drafts.go:114` | 有效 JSON 经符号链接进入待批草稿，两个进程可能替换同一任务。核验普通文件与身份，独占创建，冲突返回。 | `canvas · TestDraftRejectsLinkedRecord`、草稿审批与撤销回归 |
| P0 | `daemon/internal/canvas/study_attachments.go:100` | 非有限数导致选择元数据编码失败后仍发布截图。先验证并编码，独占创建，第二步失败撤回图像。 | `library · TestSnapshotRejectsInvalidMetadataBeforePublication` |
| P0 | `daemon/internal/courses/local_courses.go:236` | 本地视频被等长改写后，缓存的摘要仍会使重试假成功。锁外用受限句柄比对内容，锁内再次核对索引、文件身份和修改时间，保留本地修改。 | `library · TestVideoRetryChecksPublishedBytes`、`library · TestVideoRetryDuringConcurrentPublication` |
| P0 | `daemon/internal/courses/readme.go:56` | 启动会覆盖用户修改的资料库说明。缺失时独占创建。 | `courses · TestLibraryGuidePreservesLocalEdits` |
| P0 | `daemon/internal/datasync/folder_records.go:29` | 多条记录粘在一行时尾部丢失，浮点舍入会混同两个题目。只接受完整对象，用原始数字比较定义，冲突版本留存。 | `datasync · TestMergeRejectsTrailingRecordData`、`datasync · TestMergeRequiresConsistentQuizDefinitions` |
| P0 | `daemon/internal/datasync/scope.go:350` | 暂存文件可能被换名或指向别处。检查文件身份，刷盘、关闭成功才替换，失败保留旧字节。 | `datasync · TestSyncPublicationFailureLeavesOnlyPriorBytes` |
| P0 | `daemon/internal/datasync/service.go:363` | 损坏配置被默认值覆盖，读凭据时重入状态查询会阻塞。保留旧文件，凭据读取移出状态锁。 | `datasync · TestMalformedSyncConfigCannotBeReplacedByDefaults`、`datasync · TestCredentialReaderCanInspectStatus` |
| P0 | `daemon/internal/datasync/transport.go:357` | 服务端忽略条件创建，选举时共享映射可能被截断。禁止覆盖地发布，对短读的旧端对象做有界重读，每次仍校验完整摘要。 | `datasync · TestWebDAVMappingCreatePreservesWinner`、`datasync · TestWebDAVUpgradeWaitsForCommittedMapping` |
| P0 | `daemon/internal/dl/checkpoint.go:17` | 无可靠版本标识时，同长度的远端更新会拼接成混合文件，完整旧断点甚至能直接发布。拒绝复用此类断点，中断时从首字节重试并计入传输预算。 | `dl · TestRangeResumeRequiresRevision`、`dl · TestUnvalidatedRangeRestartsAfterTruncation`、`dl · TestLastModifiedAloneCannotResumeSameSecondReplacement`、`dl · TestStrongETagStillPartitionsRanges` |
| P0 | `daemon/internal/dl/checkpoint.go:28` | 断点有间隙、交叠或游标越界时会发布零填充文件，空指针还会崩溃。按起点排序，检查整个区间，不合格则从头获取。 | `dl · TestCorruptCheckpointCannotPublishHoles` |
| P0 | `daemon/internal/dl/checkpoint.go:47` | 固定临时文件名会截断无关文件，先写游标会跳过未刷盘内容。先快照，后同步有效载荷，再私有原子发布。 | `dl · TestCheckpointDoesNotFollowSharedScratchName` |
| P0 | `daemon/internal/dl/engine.go:558` | 只看 206 状态会把错误区间写到目标位置。检查起点、终点、全长、声明长度和完整版本标识。 | `dl · TestRejectMisplacedPartialContent`、`dl · TestPartialResponseMatchesOpaqueValidator` |
| P0 | `daemon/internal/export/obsidian.go:162` | 查询失败被当成无幻灯片，可能发布不完整页面并清理旧附件。传递幻灯片、日程、大纲和课件查询错误。 | `library · TestExportObsidianCannotPruneOnSlideIndexFailure` |
| P0 | `daemon/internal/localasr/location.go:222` | 目标冲突时迁移覆盖文件，外部检查可重入。保留目录句柄并排他发布，检查在状态锁外执行。 | `localasr · TestRelocationScratchAndDestinationAreExclusive`、`localasr · TestRelocationChecksCanInspectManager` |
| P0 | `daemon/internal/mineru/service.go:101` | 配置未解封即回落默认服务，写失败后运行态仍改变。拒绝损坏密文，持久化成功才生效。 | `mineru · TestSettingsPublishBeforeActivation`、`mineru · TestUnreadableSettingsNeverSelectFlashOrOverwrite` |
| P0 | `daemon/internal/notion/persistence.go:91` | 断开后旧同步还能回写凭据或进度。按连接代次校验，串行提交密封快照，写失败保留旧状态。 | `notion · TestDisconnectedSyncCannotResurrectState` |
| P0 | `daemon/internal/server/desk_target.go:22` | 非字符串课程或课次选择器可能退回当前焦点。先拒绝非法输入，保留授权检查。 | `server · TestMalformedDeskTargetDoesNotFallBackToFocus` |
| P0 | `daemon/internal/sources/registry.go:165` | 禁用清单损坏后可能启用插件，包切换失败时可失去旧版。拒绝损坏清单，保留旧包并在中断后恢复。 | `sources · TestRegistryBrokenStateNeverEnablesProviders`、`sources · TestRegistryInterruptedReplacementRecoversPriorTree` |
| P0 | `daemon/internal/store/transcripts.go:119` | 短词中的百分号和下划线被当作通配符，游标错误可能被吞。转义短词并检查游标，注入中断核实正文和 FTS 同事务回退。 | `store · TestInterruptedTranscriptRollsBackFTS` |
| P0 | `scripts/desktop/offline_upgrade.py:170` | 换包后校验与恢复交换连续失败时，自动清理可能删除原包。保留隐藏暂存目录及恢复路径。 | test_offline_upgrade.py |
| P1 | `agent/src/agy-process.mjs:76` | Darwin 子进程退出时清理进程组偶发 EPERM，覆盖已解析的认证结果。等退出事件，检查组是否仍存活再处理。 | antigravity-cli.test.mjs |
| P1 | `agent/src/bot.mjs:437` | 整理历史提交失败仍报告完成。完成事件移至持久化之后，停机停止接纳。 | bot.test.mjs |
| P1 | `agent/src/catalog.mjs:48` | 远端目录格式错误仍替换已有目录。发布前校验，失败保留已验证快照。 | catalog.test.mjs |
| P1 | `agent/src/chat-stream.mjs:8` | 选模型期间断开后仍启动生成。第一个异步操作前注册中止，关闭时解除订阅并移除会话。 | chat-stream.test.mjs |
| P1 | `agent/src/desk-mcp.mjs:8` | 父进程消失且管道被继承，或输出断管，子进程未受控退出。统一取消、关闭和限时排空。 | desk-mcp.test.mjs |
| P1 | `agent/src/http.mjs:41` | 坏 UTF-8 被替换成有效字符串。严格解码，保持字节上限。 | http.test.mjs |
| P1 | `agent/src/transcript-review.mjs:130` | 准备期间取消会错过审核任务。先登记任务，停机等待准备完成，拒绝新增任务。 | transcript-review.test.mjs |
| P1 | `app/lib/core/models.dart:7` | 来源、课程或媒体流含缺失字段或错误类型时强转失败。筛选合法对象和有限数字。 | daemon_payload_test.dart |
| P1 | `app/lib/features/assistant/assistant_controller.dart:874` | 停止回答或退出页面时，取消订阅使 onDone 无法完成发送任务。显式结束当前等待并防止旧响应干扰新一轮。 | failed_mutations_test.dart 第 102 行 |
| P1 | `app/lib/features/notifications/notification_center.dart:145` | 批量标记已读失败后界面仍显示成功。仅在收到确认后更新目标项，失败保留未读状态和重试入口。 | failed_mutations_test.dart 第 124 行 |
| P1 | `app/lib/features/player/lecture_player.dart:852` | 服务拒绝删除时书签曾从界面消失。收到成功响应才移除目标书签，不覆盖同时发生的其他编辑。 | failed_mutations_test.dart 第 79 行 |
| P1 | `app/lib/features/schedule/schedule_store.dart:40` | 并发加载时较慢返回的旧日程覆盖新结果。过期响应按请求代次丢弃。 | stream_boundary_test.dart |
| P1 | `app/lib/features/study_canvas/study_document.dart:235` | 旧画布包含畸形行时可能触发类型错误。逐项检验，转换为明确的本地化格式错误。 | boundary_guard_test.dart |
| P1 | `daemon/internal/agent/web_transport.go:324` | WebKit 断流未停止上游，宿主答案能在限制处截断。传播取消，额外读一个字节分辨超长。 | `agent · TestWebTransportFailedFlushCancelsHost`、`agent · TestHostAnswerCannotHideTrailingDataAtLimit` |
| P1 | `daemon/internal/asr/pool.go:277` | 运行中更换模型让用量归到错误引擎。保留请求取得的引擎身份，复制配置，原子写用量。 | `asr · TestPoolAttributesCompletedWorkToReservedEngine`、`asr · TestPoolSaveDoesNotFollowFixedScratchSymlink` |
| P1 | `daemon/internal/bootstrap/generation.go:71` | 持锁取消上游上下文会让钩子重入死锁。先关接纳，再解锁取消。 | `bootstrap · TestGenerationCancellationCanReenter` |
| P1 | `daemon/internal/courses/courseware_stage.go:97` | 已取消请求仍能取得租约并写日志。取消时提前退出，强杀子进程后回收锁，重启恢复可重复执行。 | `library · TestCancelledStageDoesNotReserveJournal`、`library · TestSlideLeaseAcrossProcessDeath`、`courses · TestLeaseContentionReleasesDescriptors` |
| P1 | `daemon/internal/datasync/service.go:719` | 断开通知重入连接流程会等待自己。释放连接门后再通知。 | `datasync · TestConnectionObserversCanReconnect` |
| P1 | `daemon/internal/jobs/jobs.go:112` | 进度回读损坏还会宣布入队。传播数据库错误并中止通知。 | `jobs · TestEnqueueDoesNotAnnounceAnUnreadableJob` |
| P1 | `daemon/internal/lms/lms.go:217` | 保存失败的快照仍能触发通知。回退内存态，重新拉取并成功保存后再通知。 | `lms · TestFailedRefreshNeverPublishesUncommittedNotifications` |
| P1 | `daemon/internal/pluginfabric/executor.go:218` | 并发准备抢占超额名额，销毁与任务接纳竞争。先预留容量，停止接纳后排空，取消也保留单一清理者。 | `pluginfabric · TestExecutorReservesCapacityDuringPrepare`、`pluginfabric · TestExecutorCancelledDisposalStillCloses` |
| P1 | `daemon/internal/server/event_stream.go:19` | 失效 HTTP 连接持续消耗心跳和订阅。限制写入，失败撤订，保持慢客户端队列上限。 | `server · TestStreamEventsReleasesBrokenSubscribers`、`events · TestBackloggedSubscriberNeverStallsOthers` |
| P1 | `daemon/internal/server/lecture_media.go:231` | 非法上游 URL 触发异常。构造请求失败时返回上游错误。 | `server · TestInvalidSlideURLReturnsUpstreamFailure` |
| P1 | `daemon/internal/server/sources.go:278` | 拉课期间等待者无法取消，取消后还能发布。外部调用离开状态锁，检查取消。 | `server · TestCancelledCourseRefreshDoesNotPublish`、`server · TestWaitingCourseRefreshCancelsDuringActiveRound` |
| P1 | `daemon/internal/sources/market.go:174` | 签名目录刷新阻塞失效操作和等待者取消。共享有界请求并按代次拒绝过期结果，保留签名校验。 | `sources · TestIndexRefreshAllowsInvalidationAndCancellation` |
| P1 | `daemon/internal/sources/rpc.go:117` | 插件管道背压拖住调用，短写会破坏后续帧。排队可取消，中断写后退役连接。 | `sources · TestRPCStalledPipeHonorsQueueAndWriterCancellation`、`sources · TestRPCShortWriteInvalidatesFraming` |

### 竞态和错误处置证据

课件测试用合成目录启动子进程，同一资源串行，不同资源独立，取消后不留预约。强杀仅限测试子进程，之后重新取得同一租约，再并发运行恢复和正常 worker 并重复恢复。检查句柄回落、暂存目录和日志。锁文件保留以维持跨进程同一文件对象。未对实际残留的进程或锁做任何清理。

CLI 鉴权固定 120 次，Node 26.5.0 由 112/120 到 120/120，Node 24.24.0 由 107/120 到 120/120。独立追踪看到 Darwin 进程组清理的 EPERM。未延长 sleep。Desk MCP 测真实子进程遗留打开管道、EOF、EPIPE、父进程消失和进行中的调用。Unix 父进程轮询为 1 秒，退出排空上限 250 毫秒。出现这些路径并不能追认原来每个进程的具体死因。

Content-Length 与 chunked 同时覆盖 1,048,575、1,048,576、1,048,577 字节。前两档通过，超限返回 413，另外验证拆分 UTF-8 和坏编码。直接 Node 读入器原本已有正确大小边界。断流测试验证开始前和流中取消、撤销订阅并清理任务。WebKit 另测超长回答和设置 JSON 尾部。未改变已批准的成功响应或新增对外 API。

分段下载只在有强 ETag 时复用进度。仅有时间戳、弱标识或没有标识时，重试改为单路从头读取，可能增加流量和等待时间，无法从模拟服务推算实际影响。匹配版本仍不等于独立校验本地每个分段。见 download-validator-report.md。

并发重点用例运行 -race -count=30。覆盖 courses、library 的锁与恢复，pluginfabric、events、sources、datasync、asr、notion、agent、server、localasr、bootstrap、dl、vault/filecommit 的相应回归。全仓另跑一次完整竞态检查。准确筛选和范围见 concurrency-report.md、webdav-upgrade-report.md、slide-race.log、record-green.log 和 dl-final.log。内存中的协作式运行时仍需响应取消，部分配置、授权和提交临界区仍串行处理磁盘状态。没有全局无锁或所有平台断电安全的证明。

逐处复核索引见 review.tsv、node-catches.log、base/errors.tsv 和 final/errors.tsv。可选平台能力、已有快照的刷新、已撤销授权后的清理、已提交响应后的关闭均保留明确回退。其余空白赋值包括可编码字符串和常数、兼容旧字段、丢弃附加状态、工具进程回收等。诊断工具 moejs-bench 的展示逻辑仍假设受控输出符合结构，本报告未使用它的输出。

## 4. 性能和资源

本机 Apple M4，Go 1.27.2、Node 26.5.0 / 24.24.0、Flutter 3.47.7、Dart 3.13.5。下表为同机固定输入、交替顺序的批次均值分布。P95 用最近秩，小样本等于最大一轮，无法代表单请求尾延迟。部分测量时转写、编译与测试共享 CPU，绝对时间有抖动。Go 设置 GOMAXPROCS=2，以 -benchmem 记录每操作中位分配字节和次数。

| Go 工作负载 / 每轮 | 轮数 | 中位 ns/op | P95 ns/op | B/op | 分配次数/op |
|---|---|---|---|---|---|
| 512 项扫描，256 项纳入，50 次 | 12 | 9,174,956 → 6,212,658 | 16,183,092 → 11,147,375 | 433,782.5 → 315,291 | 8,273 → 4,678 |
| 256 组版本向量，600 次 | 12 | 434,176.5 → 116,955 | 646,763 → 255,667 | 126,976 → 65,536 | 1,280 → 512 |
| 1,024 段，前 20 条，120 次 | 12 | 2,423,044.5 → 1,722,659 | 5,760,553 → 3,729,562 | 17,481 → 12,137 | 319 → 314 |
| 150 个干扰课次，24 次 | 12 | 32,180,831.5 → 4,453,452.5 | 63,683,753 → 40,230,184 | 418,613.5 → 53,060 | 6,824.5 → 401 |
| 固定操作草稿，32 次 | 12 | 12,906,944.5 → 11,820,758.5 | 26,289,936 → 27,413,508 | 18,674 → 18,910.5 | 262 → 266 |
| SSE 32 堵塞 + 1 消费者，25 万次 | 9 | 2,308 → 1,670 | 7,416 → 4,157 | 112 → 112 | 5 → 5 |
| SSE 无订阅，25 万次 | 9 | 1,357 → 6.39 | 2,563 → 18.75 | 112 → 0 | 5 → 0 |
| 调用 5 万次后的统计快照，60 次 | 9 | 7,025,015 → 22,584 | 30,357,284 → 33,961 | 401,466 → 8,192 | 3 → 1 |

视频初次优化的 P95 曾从 39.39 升至 48.91 ms。发现重复上传仍落盘和探测，遂把判重提前，并在实际发布前再次检查。随后在相同长度覆盖实验中发现只核对索引和大小仍会误判。最终再加受控文件句柄、内容摘要和锁内身份复查。数字来自相同输入的 12 对新样本。四字节合成负载以固定目录和元数据开销为主，无法外推为大视频的吞吐收益。大文件命中需多读一遍已有文件。草稿 P95 增加约 4.27%，分配次数增加 4，保留普通文件身份检查和排他创建。插件耗时分位数现在只看最近 1,024 次，累计均值和次数仍是全历史。SSE 无订阅时跳过编码，饱和订阅队列上限仍为 256。

| Node 26 工作负载 | 轮数 × 次数 | 中位 μs | P95 μs | V8 累积分配字节/次 |
|---|---|---|---|---|
| 1,000 轮、3,000 条记录到首个 SSE start | 11 × 50 | 10,574.09 → 1,019.00 | 18,721.31 → 3,431.19 | 3,678,024 → 1,930,783 |
| 40 组模拟插件，重复查找工具 | 11 × 1,000 | 554.44 → 120.64 | 759.77 → 393.24 | 66,911 → 9,710 |

Agent 测量为模拟依赖下的进程内分发，分配量覆盖完整分发，排除模型和网络耗时。Node 与 Go 原始样本见 paired.json、retry-paired.json、verified-paired.json、fixed-before.log、fixed-after.log、node-bench-paired-before.log 和 node-bench-paired-after.log。

### Flutter 控件负载

同依赖的原始快照与候选快照运行 app/benchmark/ui_rebuilds_test.dart。每批 11 轮舍弃预热轮，A/B/B/A 顺序，每个版本各 20 轮。下列耗时包括测试框架的 pump 和布局。控件数为重建回调，内存是整个 flutter_tester 进程的 RSS。

| 场景 | 中位 / P95 毫秒 | 重建回调 | 无关子树 | RSS 中位 / P95 MiB |
|---|---|---|---|---|
| 20 次同步进度 | 1520.035 / 2334.063 → 280.098 / 529.875 | 5400 → 80 | 账户头 20 → 0 | 144.688 / 246.672 → 259.945 / 270.391 |
| 10 次部分回答 | 1519.718 / 2448.076 → 714.429 / 1162.067 | 6430 → 2440 | 文本框 10 → 0 | 208.414 / 233.859 → 366.711 / 368.969 |

**内存观察仍有分歧。** 普通测试进程的 RSS 中位数分别增加 79.66% 和 75.95%。独立的 VM 探针在回收后采 10 轮，同步场景 Dart 堆中位 / P95 从 132.448 / 132.867 降至 131.538 / 131.744 MiB，抽屉从 172.544 / 172.838 降至 171.899 / 172.627 MiB，外部内存分别为 0.128 和 0.148 MiB，前后相等。同一复核中进程 RSS 中位数从 269.922 → 248.492、312.758 → 255.312 MiB。两类进程测量方向不同。保留所有样本，不对发布版占用做下降承诺。原始证据为 ui-cross.json、ui-vm-stats.json、bench-*-before.log、bench-*-after.log 和 ui-vm-*.log。

### 最终版本交叉复测

在 Flutter 全套回归和 Go 全量竞态测试完成后重新测量。仍用同一个控件脚本、相同的输入、预热和 A/B/B/A 顺序，每个版本各 20 轮，未启用 VM 服务。原始数据见 stable/ui-cross.json 和 stable/bench-*.log。

| 场景 | 耗时中位 / P95 ms | 控件重建回调 | 无关子树 | 进程 RSS 中位 / P95 MiB |
|---|---|---|---|---|
| 20 次同步进度 | 249.269 / 499.792 → 82.79 / 197.181 | 5400 → 80 | 20 → 0 | 305.18 / 323.906 → 321.984 / 332.531 |
| 10 次部分回答 | 395.323 / 582.774 → 236.334 / 456.274 | 6430 → 2440 | 10 → 0 | 416.18 / 440.812 → 395.062 / 440.328 |

首批低负载测试中同步场景的 RSS 中位数增长 5.51%，超过 5% 复查线。为分辨进程之间的波动，将交替顺序的进程对从 2 对扩到 6 对，保留前两对在内的全部 60 个非预热样本。数据见 stable/ui-replicated.json。

| 6 对进程 | 耗时中位 / P95 ms | 重建次数 | 无关子树 | 进程 RSS 中位 / P95 MiB |
|---|---|---|---|---|
| 20 次同步进度 | 263.132 / 499.792 → 94.124 / 168.571 | 5400 → 80 | 20 → 0 | 305.18 / 336.375 → 323.617 / 333.188 |
| 10 次部分回答 | 390.975 / 655.19 → 294.616 / 470.254 | 6430 → 2440 | 10 → 0 | 409.672 / 440.062 → 397.781 / 439.047 |

同步和抽屉的中位耗时分别下降 64.23% 和 24.65%。同步的进程 RSS 中位数上升 6.04%，P95 下降 0.95%。旧版各进程的同步场景中位数分布在 279.12–333.68 MiB，新版为 318.77–324.83 MiB。两次启动之间的差异可能大于版本差异。保留原始数据，并在同一目录单独替换同步页复测。

**同步页的单文件对照**　固定最终版其他源码、测试夹具、依赖和同一个工作目录，只替换 `library_sync_page.dart`，按 A/B、B/A 的次序交替启动 6 对新进程。用相同的 20 事件循环，只运行同步用例。增加两处只读探针，分别记录启动和界面就绪时的 RSS。每进程预热一次再取 10 个样本。增量是每一轮各自减去所在进程的就绪读数，再汇总分位数，并非两个中位数相减。

| 指标 | 旧同步页中位 / P95 | 新同步页中位 / P95 |
|---|---|---|
| 启动 RSS，MiB，6 次 | 257.734 / 258.531 | 257.930 / 258.219 |
| 界面就绪 RSS，MiB，6 次 | 296.930 / 299.531 | 295.766 / 297.219 |
| 同步批次耗时，ms，60 轮 | 320.017 / 525.589 | 120.573 / 181.060 |
| 同步批次后 RSS，MiB，60 轮 | 334.000 / 341.516 | 318.906 / 328.609 |
| 相对就绪时的 RSS 增量，MiB，60 轮 | 36.797 / 43.281 | 26.016 / 34.531 |

在单文件对照中，进度更新后的整进程 RSS 中位数下降 4.52%，相对就绪时的增量中位数下降 29.30%。同一份代码也能在第一条事件前相差约 53 MiB，见 sync-effect 的第 2、4 组候选数据。这说明不能直接把不同进程的原始差额都归因于控件更新。

**完整源码对照**　同一目录、测试夹具和探针再交替换入两版完整 `app/lib`，每轮编译前比对源目录，6 对独立进程。界面就绪 RSS 中位数为 295.648 → 296.656 MiB。60 个非预热样本的批次耗时中位 / P95 从 297.945 / 533.420 降至 131.422 / 240.799 ms。批次后进程 RSS 从 330.812 / 338.656 到 321.312 / 332.172 MiB，增量从 36.289 / 42.844 到 25.492 / 35.406 MiB。增量中位数降低 29.75%，P95 降低 17.36%。

两次同目录对照均未复现进度更新造成的内存退化，保留局部重建。不同目录的整进程 RSS 曾超过阈值，不能从这些结果推出发布版总内存下降。探针、各进程日志、统计脚本和结果见随包的 tree-effect、sync-effect、effect.py。复测将 tree-effect/probe.dart 复制覆盖隔离副本的 app/benchmark/ui_rebuilds_test.dart，在 app 下执行 `flutter test --no-pub --concurrency=1 --plain-name '20 sync progress events' benchmark/ui_rebuilds_test.dart`。

Ink 绘图缓存受 4,096 张和 262,144 点双上限约束，淘汰时释放 picture。笔迹、PDF 位移与标注绘制已有独立通知。离开画布取消订阅和计时器，文档最后一个租约释放后关闭。PDF 列表按视口构建，临时页文件仍随已访问页数增长，关闭后清理。没有给打开中的磁盘缓存追加字节配额，也没有真机帧率、长时间堆留存或触控笔延迟数据。

站点两次构建均为 35 个文件、2,768,937 字节。按文件内容摘要无重复，检查生成的 HTML、CSS、JS 后未发现没有引用的 _astro 资源。两次目录请求都遇到超时，走内置回退。站点未改动，未报告构建提速。

## 5. 拆分与职责归属

| 原文件 | 物理行数 | 职责归属 |
|---|---|---|
| `app/lib/features/assistant/tasks_page.dart` | 1218 → 897 | task_editor.dart，编辑器、模板、排程和输入焦点 |
| `app/lib/features/settings/models_page.dart` | 1172 → 948 | model_picker.dart，搜索、选择与滚动 |
| `app/lib/features/settings/library_upgrade.dart` | 1140 → 998 | upgrade_progress_ring.dart，进度画笔与动画释放 |
| `app/lib/features/player/player_view.dart` | 1139 → 936 | recording_controls.dart，播放条、音量和倍速交互 |
| `app/lib/features/library/canvas_folder_browser.dart` | 1131 → 991 | canvas_folder_watch.dart 管理订阅，material_folder_panel.dart 管理检索和目录面板 |
| `app/lib/widgets/toast.dart` | 1050 → 724 | toast_badge.dart，提示类型与徽章动画 |
| `app/lib/features/settings/provider_setup_page.dart` | 1009 → 946 | provider_test_result.dart，连接结果和重试入口 |
| `app/lib/features/courses/course_page.dart` | 1000 → 780 | course_header.dart，头部布局和动画 |
| `daemon/internal/server/server.go` | 1406 → 855 | course_handlers.go、lecture_media.go、event_stream.go、knowledge_export.go，分别持有课程、媒体、事件连接和知识导出逻辑 |
| `daemon/internal/datasync/folder.go` | 798 → 693 | device_manifests.go，设备清单读取与校验。frontier.go，版本向量和因果胜出判断 |
| `daemon/internal/store/store.go` | 938 → 773 | transcripts.go，转录替换、游标与检索。course_files.go，课程视频候选查询 |
| `agent/src/host.mjs` | 1135 → 971 | session-view.mjs，分支投影视图。chat-stream.mjs，流式会话接纳与释放 |
| `agent/src/tools.mjs` | 946 → 851 | tool-discovery.mjs，按会话建立查询索引。执行、审批、预算和写保护保留在原路径 |

## 6. 验收矩阵

表中每格为退出码 / 墙钟秒。输入使用临时 HOME、XDG、课程、模拟凭据、临时 SQLite 和回环服务。Flutter 基线归档并发 2，最终隔离工作树并发 3。基线与修复前的候选快照通过目录比对核验。Go、站点和 Node 运行在同一台机器，这些墙钟值用于复核命令，不能从中推断应用性能。

| 命令 | 基线 | 最终 | 范围 |
|---|---|---|---|
| node scripts/run-gates.mjs | 0 / 246.73 | 0 / 15.57 | 8 项治理检查 |
| daemon 下 gofmt -l . 为空，go vet ./...，go test -count=1 -race ./... | 1 / 996.59 | 0 / 617.49 | 竞态检测，未修改默认超时 |
| agent 下 npm run check && npm test | 0 / 91.03 | 0 / 61.6 | Node 26，另测 Node 24 |
| app 下 flutter analyze | 0 / 455.87 | 0 / 26 | 直接严格分析 |
| app 下 flutter test，基线并发 2，最终并发 3 | 0 / 2568.37 | 0 / 1441 | 相同的依赖版本 |
| site 下 npm ci && npm run check && npm run build | 0 / 197.99 | 0 / 151.97 | 站点目录超时使用回退 |
| node --test scripts/release.test.mjs | 0 / 5.41 | 0 / 1.07 | 5 项发布规则 |

基线 Go 总退出 1。ASR 用固定三秒计时，繁忙时第三次尝试尚未开始。改为观察到失败冷却后取消，保留三次和断点续作断言并增加错误类型验证。library 整包达到十分钟超时。归档缺少 typebox 使跨运行时同步测试读到 EOF，恢复同版本依赖后单测通过。基线归档原始输出在 original/go.log 和 original/flutter.log，较早中止的工作树试跑不计入统计。

候选首次 Go 跑分支中间版本退出 1，耗时 787 秒。会话写入一次 212.61 ms 超过 200 ms 上限，未改阈值，独立三次为 91.08、103.00、29.25 ms。WebDAV 选举偶发摘要失败，故障注入复现同类路径并修复。拆分设备清单时我遗漏返回追加后的设备列表，导致只同步状态时播放进度和主页通知丢失。已恢复所有设备参与学习状态和确认合并，并用原有两条集成用例复验。记录见 final/go-first.log、peer-green.log、slow-transfer.log。

Flutter 首次候选复测退出 1，耗时 2,500 秒，1,338 项通过、1 项失败。在 diagnostics_test.dart 第 101 行发现健康检查误丢弃自定义客户端的结果。对公开 getter 与内部字段的身份比较不一致。6d870609 修复后用原诊断用例以及新加的切换、断连用例复核，三项通过。最终一轮另见 accept/flutter.log 和 accept/analyze.log。

候选第二次完整 Go 命令退出 1，耗时 927.09 秒。datasync 与 server 分别在 377.342 和 296.873 秒通过，前述迁移、同步状态和观察者失败未再出现。library 包在多项测试及编译同时运行时达到默认十分钟上限，当时 TestRemoveOnlyCanonicalRecording 仅开始一秒。超时适用于整个包，单个测试的调用栈无法证明其死锁。本轮完整日志保留在 final/go.log，最终版本的验收日志为 accept/go.log。

Node 24.24.0 顺序运行 359/359，无跳过。脚本 verify-postmortems.mjs 校验 20 条复盘记录，离线升级脚本独立测试 4 项通过。静态检查、iOS 适配器和共享运行时构建另见 node-report.md、node24-final.log。未增设 ignore、关闭 lint 或延长原测试等待上限。新增的进程、权限与描述符用例在能力缺失的平台会条件跳过。

**画布专项**　`bash scripts/test-canvas-interaction.sh` 的 5 项 Flutter 生成测试通过，Go 端在竞态检测下验证 384 份可独立恢复的快照。另在 app 下执行 `flutter test --no-pub --concurrency=1 benchmark/canvas_find_test.dart benchmark/card_geometry_test.dart benchmark/canvas_lod_test.dart benchmark/dense_canvas_test.dart`，7 项全部通过。以下是最终版的控件驱动预算检查，包含泵送和布局耗时，不用于推断屏幕实际帧率或改造收益。

| 混合媒体画布 | 样本数 | 中位 ms | P95 ms | 仓库 P95 上限 ms |
|---|---|---|---|---|
| 橡皮擦未命中 | 50 | 0.004 | 0.005 | 2 |
| 橡皮擦命中 | 50 | 0.245 | 0.530 | 6 |
| 缩小至 25% 后平移 | 32 | 5.592 | 26.161 | 45 |
| 触笔书写 | 32 | 10.851 | 14.698 | 45 |
| 选中卡片时平移 | 27 | 7.989 | 17.437 | 45 |
| 双指缩放 | 27 | 8.111 | 24.989 | 35 |

Markdown 细节切换的按下阶段 P95 为 72.607 ms，中间与松开分别为 11.601、7.151 ms，各 10 轮。该脚本没有为按下阶段设硬性预算。停顿仍值得真机追踪。原始记录见 accept/canvas-interaction.log 和 accept/canvas-measures.log。

| 目标 | 本机验证 | 未覆盖 |
|---|---|---|
| macOS arm64 | 原生 Swift 主程序、插件注册、PDF 辅助程序、Flutter Release AOT、Go daemon 与锁定依赖 Agent。离线 zip 解包、深签名、临时进程健康与安装回滚演练。 | 无完整 Xcode，未用标准 archive。仅 ad hoc 签名，未公证。没有 GUI、真课件、麦克风和真实设备验收。 |
| Android | Flutter arm64 AOT Release 实际编译成功，产物核对为 ELF 64-bit ARM aarch64。 | 无 Java 运行时，Gradle assembleRelease 退出 1。没有 APK、签名和真机验证。 |
| iOS / iPad | Agent 共享运行时打包 1,851 个模块，Go WebKit 桥和宿主适配测试。 | flutter build ios --no-pub --no-codesign --release 退出 1，CLI 提示未配置，当前环境无 Xcode。未执行真机启动。 |
| Web | Astro 站点三语言入口完成静态构建。 | 应用没有 Flutter Web 项目入口，flutter build web --no-pub --release 退出 1。没有生成或宣称 Web 应用。 |
| Windows / Linux | Go 守护进程按 CGO_ENABLED=0 GOARCH=amd64 分别交叉编译，Windows 退出 0，417 秒，核对为 PE32+。Linux 退出 0，254 秒，核对为静态链接 ELF。二者内嵌提交一致。 | 未跑 Windows / Linux 的原生 GUI 和锁、文件系统、签名或运行时验收。 |

标准 flutter build macos --release --no-pub 因缺少 Xcode 退出。替代构建使用 flutter assemble 的 release_macos_bundle_flutter_assets、Command Line Tools 的 swiftc -O、clang 和 CGO_ENABLED=0 go build -trimpath。替换了 App、FlutterMacOS、objective_c 框架、主程序、daemon、两个 Swift 辅助工具和整套 Agent。复用同源已安装包的编译界面资源、Info.plist 模板、媒体库框架与 Python PDF 辅助包。构建脚本及日志位于台账，详见 mac-assemble、native.py、go-build-mac、stage-agent、package、build-go-final.log 和 packaging.log。编译器的第三方 OpenGL 弃用等警告保留。离线包共 8,453 个 ZIP 条目，CRC 和路径检查通过。包内 117 个 Agent 源文件与最终工作树逐字节吻合。构建输入和重签名后的主要文件分别列于 accept/native-manifest.txt 和 accept/zip-manifest.txt。用临时合成资料库启动打包后的 daemon，健康请求返回 200，版本后缀与候选源码吻合。使用本机 Node 启动包内 Desk MCP，握手后关闭 stdin，进程退出码为 0。

## 7. 需要决策的边界

1. [课件锁迁移提案](docs/decisions/0133-coordinate-slide-lease-migration.md) 保持旧客户端和新客户端锁定同一 inode。未来若迁往专用目录需跨版本协调。当前按哈希命名的空文件仍可能增长。
2. [桌面模型凭据草案](docs/specs/draft-desktop-provider-vault.md) 需要决定守护进程代理、旧 SDK 迁移、轮换、撤销与降级方案。[现行模型访问约定](docs/specs/0044-provider-access.md) 仍依赖本地 SDK 读取。桌面 keys.json、models.json、auth.json 可能含明文密钥、头或 OAuth 数据。修复来源绑定、权限和错误回退并不能替代迁移。此次未修改风险契约，未创建能取回密钥的 API。
3. [Desk 进程复盘](docs/postmortems/0019-desk-transport-lifetime.md) 说明管道和父进程边界。平台插件仍通过已签名清单验证。外部插件和课程导师仓库没有被修改或发布，只对本仓契约和模拟数据做验证。

## 8. 预演和回滚

1. 本地交付在 build/offline。先执行 shasum -a 256 -c SHA256SUMS，再双击“预演.command”。脚本只在临时目录校验包和签名，既不安装也不启动 GUI。要求 macOS arm64、系统 Python 3 与 Command Line Tools。
2. 完成人工发布审查并等待所有转写自然结束后，完全退出应用，再使用“升级.command”。需要对 /Applications 目录有写入权限。脚本两次检查在运行的程序，拒绝强制结束进程。
3. 脚本只备份将被替换的旧文件及全部摘要、符号链接和模式，保存在 ~/Library/Application Support/Coursive Offline Rollback/rollback.zip。先重构并校验旧包，再同卷交换。退出后运行“回滚.command”恢复上一个通过校验的包。回滚只覆盖一版应用，不回滚用户数据。
4. 如果候选被外部修改，摘要不匹配会停止增量回滚。保留安装文件和回滚档案，勿删除暂存目录。若交换后校验与恢复均失败，脚本打印隐藏目录下 recovery.bundle 的确切位置。不要启动损坏的应用。
5. 沙箱演练在同源包的临时副本执行，仅将进程检查换成只允许临时副本的断言。整套回滚后比对 8,444 项文件内容、链接和模式。正常运行、复启、反向交换失败由独立的合成测试覆盖。真实安装保持原样。源码回退可从基线另建全新工作树，或按依赖逆序 revert 局部提交，不需要重置其他分支。

全局自审按 39 个 manifest 路径交叉比对。未修改托管文件或 scripts/verify-*，未发现新增敏感文件、常见凭据形态、用户资料或弱化既有测试。核对原测试名、断言差异和逐提交 gate 日志。扫描只能证明所用检查的范围，不是密钥不存在的形式化证明。

### 本地提交索引

| 序号 | 提交 | 内容 |
|---|---|---|
| 1 | `6d036968` | Preserve damaged usage records and block writes from uninitialized plugin state |
| 2 | `55d16259` | Abort detached desk MCP sessions when their client or pipes disappear |
| 3 | `cac7e2fd` | Persist sealed parser settings before activation and block corrupt configuration |
| 4 | `e18eea90` | Fence runtime admission and drain plugins once even if disposal is cancelled |
| 5 | `cee9cbe2` | Keep ledger appends on the iPad storage bridge |
| 6 | `a7ce2be1` | Wait for CLI exit and verify the process group before retrying Darwin signals |
| 7 | `354bd14a` | Flush sync stages before replacement and reject redirected staging paths |
| 8 | `d95b2cf5` | Allow cancellation and route invalidation during shared signed index refresh |
| 9 | `00eddf18` | Release connection gates before notifying observers and preserve unreadable sync credentials |
| 10 | `60427e98` | Keep ASR engine identity stable across model swaps and serialize usage snapshots |
| 11 | `b90725ee` | Keep short searches literal and check both transcript and note cursors |
| 12 | `863cceed` | Reject malformed UTF-8 at the host boundary and propagate cancellation to daemon reads |
| 13 | `d3239646` | Index find_tools terms and descriptions per conversation without sharing grants |
| 14 | `033310f6` | Prune nonportable scan branches and merge single-writer clocks without sorting |
| 15 | `ebc36821` | Publish sealed Notion state atomically and fence stale sync checkpoints on disconnect |
| 16 | `e7e3b49a` | Cancel the ASR retry fixture on observed cooldown after the third attempt |
| 17 | `a19eac55` | Bind chat teardown before preparation and avoid projecting every branch before streaming |
| 18 | `9a9e6120` | Reject oversized host replies and stop iPad streaming work when the client disappears |
| 19 | `149b5bda` | Isolate course, media, export and event handlers and stop broken HTTP streams |
| 20 | `d1060046` | Decode optional source and lecture metadata without unchecked casts |
| 21 | `cb41757e` | Keep credentials bound to their provider origin and block fallback on unreadable state |
| 22 | `295839f8` | Flush imported video bytes and find duplicate uploads with a course-scoped query |
| 23 | `31bfae12` | Drain pending review setup before cancellation or assistant shutdown |
| 24 | `514540d0` | Report failed LMS persistence and retry notifications only after durable refresh |
| 25 | `5a01112b` | Reserve model relocation before callbacks and keep both files on publication conflicts |
| 26 | `b59dcca4` | Wait for acknowledged bookmark, notification and token writes and settle aborted chats |
| 27 | `aa5eda0d` | Propose daemon-owned desktop credentials and a recoverable SDK migration |
| 28 | `21cc0c16` | Close generation admission before detaching parent context hooks outside the mutex |
| 29 | `5e022df4` | Verify rollback bytes before swapping an offline macOS candidate |
| 30 | `e3d7c1b6` | Reject cancelled reservations and exercise lease recovery after worker death |
| 31 | `39333f41` | Validate refreshed catalogs and isolate the provider route fixture |
| 32 | `13c539d2` | Confine draft reads and preserve the winner of competing approval requests |
| 33 | `f2a25171` | Fence course refresh without locking across source calls and cancel queued readers |
| 34 | `0ab4513e` | Skip detached SSE encoding and compact active subscribers without changing the drop policy |
| 35 | `7781ade8` | Require readable memory indexes and surface failures to make assistant data private |
| 36 | `89f32725` | Recover torn usage import markers and retain private modes through compaction |
| 37 | `c5cbb8c0` | Preserve user-edited library guides and publish missing indexes exclusively |
| 38 | `d655b4d7` | Cancel blocked provider writes and retire truncated RPC streams |
| 39 | `a9305760` | Stop enqueuing when stored job progress cannot be read |
| 40 | `19db6a08` | Publish memory completion after the history commit and drop queued work on shutdown |
| 41 | `9e1ffccd` | Check agent and plugin event shapes and discard superseded schedule and inbox reads |
| 42 | `f66a4e3b` | Explain error ownership for transient events, disposable caches and queue recovery |
| 43 | `de3c8008` | Document why normal transport tests missed lingering Desk children |
| 44 | `f903dcf7` | Preserve native source disablement and roll back interrupted package replacements |
| 45 | `b2fef3e6` | Preserve the previous export when dependent lecture indexes cannot be read |
| 46 | `ef718c16` | Keep the library selection and unknown configuration fields safe during startup |
| 47 | `24d06038` | Reject malformed desk targets before fallback and report failed background cleanup |
| 48 | `cb5b3dbd` | Separate task editor, model picker, provider result and upgrade animation lifetimes |
| 49 | `1a66e209` | Reject partial JSON lines and preserve exact quiz identities during sync |
| 50 | `d953361e` | Retire stale folder watches and release keys when material tiles leave the browser |
| 51 | `7174f2ff` | Move course header, playback controls and animated toast badge into their own views |
| 52 | `99d3bef1` | Preserve the previous macOS bundle if post-install recovery cannot swap it back |
| 53 | `75bf9616` | Validate canvas snapshot metadata before publishing an attachment |
| 54 | `6498cdcf` | Validate range identity and persist only flushed, complete download checkpoints |
| 55 | `e37340b6` | Require media deletion settings before download and preserve usable state on background errors |
| 56 | `e5aeae6c` | Detect a repeated video upload before probing and syncing disposable bytes |
| 57 | `3e969384` | Elect immutable DAV upgrade records without truncating a concurrent reader |
| 58 | `da03276e` | Validate persisted canvas rows and confine streaming and sync rebuilds to live views |
| 59 | `990025fb` | Retain every device manifest for state-only playback and profile merges |
| 60 | `6d870609` | Honor embedded daemon clients and ignore late health probes after a switch |
| 61 | `9aa88bc3` | Require a strong entity tag before resuming or combining download ranges |
| 62 | `363999a9` | Verify the actual video bytes before accepting a repeated import |
| 63 | 本报告所在提交 | 工程验收记录与回滚指南 |
